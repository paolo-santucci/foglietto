import UIKit
import SwiftUI
import shared

// MARK: - Editor font

// The editor renders the SYSTEM DEFAULT font family and size (user direction —
// always the system default): `UIFont.preferredFont(forTextStyle: .body)` —
// the system family (San Francisco) at the user's Dynamic Type body size.
// Line height 1.4 via `NSMutableParagraphStyle.lineHeightMultiple`.
private let editorLineHeightMultiple: CGFloat = 1.4

/// The attributes every piece of editor text must carry.
///
/// One definition, used for three things: the view's `font`, the `typingAttributes`
/// new characters inherit, and the ATTRIBUTES OF TEXT ALREADY IN THE STORAGE. The
/// third is what the previous version missed: `typingAttributes` only affects
/// characters typed afterwards, so a restored note or any wholesale text write
/// rendered at the flat default leading for the rest of the session.
private func editorTextAttributes() -> [NSAttributedString.Key: Any] {
    let style = NSMutableParagraphStyle()
    style.lineHeightMultiple = editorLineHeightMultiple
    return [
        .font: UIFont.preferredFont(forTextStyle: .body),
        .paragraphStyle: style,
        // Without it, assigning `typingAttributes` drops the view's `textColor` and new
        // text is black, which is invisible in dark mode.
        .foregroundColor: UIColor.label
    ]
}

private func applyFont(to textView: UITextView) {
    let attributes = editorTextAttributes()
    textView.font = attributes[.font] as? UIFont
    textView.typingAttributes = attributes
    applyEditorTextAttributes(to: textView)
}

/// Re-applies the editor attributes to the text already in the storage.
///
/// Safe on an empty buffer and cheap for the note sizes this app handles; it changes
/// attributes only, never characters or the selection.
private func applyEditorTextAttributes(to textView: UITextView) {
    let length = (textView.textStorage.string as NSString).length
    guard length > 0 else { return }
    textView.textStorage.addAttributes(
        editorTextAttributes(),
        range: NSRange(location: 0, length: length)
    )
}

/// True when the view no longer carries the desired font or line height.
///
/// Both halves matter: Dynamic Type can change the font mid-session, and the
/// paragraph style can be lost (a wholesale text write replaces attributes) without
/// the font changing at all — which the previous font-only comparison could not see.
private func needsFontReconcile(_ textView: UITextView) -> Bool {
    let desired = UIFont.preferredFont(forTextStyle: .body)
    guard let current = textView.font,
          current.pointSize == desired.pointSize,
          current.familyName == desired.familyName else { return true }

    let typingStyle = textView.typingAttributes[.paragraphStyle] as? NSParagraphStyle
    return abs((typingStyle?.lineHeightMultiple ?? 0) - editorLineHeightMultiple) > 0.001
}

/// `UIViewRepresentable` wrapping a `NoteTextView` — the editor content surface.
///
/// UIKit adjusts the scroll view for native navigation and safe areas. The text container
/// adds only content padding. Reconciliation writes nothing but the inset, so text, selection, typing
/// attributes, and scroll offset survive every tick (EC-12).
/// Explicit population resets selection and reveals the beginning after an attached layout.
///
/// `makeUIView` publishes the coordinator into `coordinatorBox.coordinator` (weak) so the
/// toolbar closures can dispatch actions to it without UIKit coupling. `updateUIView` wires
/// the undo/redo-ability mirror onto `CoordinatorBox.canUndo`/`canRedo`. Both are additive and
/// idempotent; font and text are reconciled on divergence only, so an update tick never
/// clobbers in-session content when only the safe area changes (EC-12).
///
/// CANON GAP: `UIColor.systemBackground` is the iOS semantic stand-in for the
/// `--view-bg-color` token; swap it for a named asset color once the catalog holds one.
struct NoteEditor: UIViewRepresentable {

    // MARK: Properties

    /// The presentation-state model, bound at the call site by the composition root.
    let viewModel: NoteViewModel

    /// Reference-type bridge that receives the live coordinator once it is created, so the
    /// toolbar closures can reach it without UIKit coupling.
    let coordinatorBox: CoordinatorBox?

    /// Height the floating bottom toolbar covers above the bottom safe area. UIKit does
    /// not see that SwiftUI chrome, so it is reserved as a content inset; otherwise
    /// caret scrolling treats the space under the toolbar as visible.
    let bottomChrome: CGFloat

    // MARK: Init

    init(
        viewModel: NoteViewModel,
        coordinatorBox: CoordinatorBox? = nil,
        bottomChrome: CGFloat = 0
    ) {
        self.viewModel = viewModel
        self.coordinatorBox = coordinatorBox
        self.bottomChrome = bottomChrome
    }

    // MARK: Editor text view

    /// `UITextView` whose content padding is independent of UIKit's adjusted scroll insets.
    ///
    /// Reconciliation is window-guarded and divergence-only: only `textContainerInset` is
    /// ever written, so in-session text, selection, and typing attributes survive every tick
    /// (EC-12). A detached view keeps the last applied inset rather than falling back to a
    /// constant (EC-24).
    final class NoteTextView: UITextView {
        private var needsRestoredNoteScrollReset = false
        /// Tracks the inset the restore anchored to; non-nil means the viewport is still the
        /// restore's to correct (cleared on drag, typing, or a focus that lands already-correct).
        private var restoredAnchorInset: UIEdgeInsets?

        /// Top of the resting viewport: the content offset that puts the first line under the
        /// adjusted (safe-area + navigation) inset rather than at the raw view top.
        private var restingTopAnchor: CGPoint {
            CGPoint(x: -adjustedContentInset.left, y: -adjustedContentInset.top)
        }

        func revealRestoredNote() {
            selectedRange = NSRange(location: 0, length: 0)
            needsRestoredNoteScrollReset = true
            restoredAnchorInset = nil
            setNeedsLayout()
            // One more layout on the next runloop turn: the menu dismissal can re-park the
            // offset after this transaction has already laid out (reproduces on device).
            DispatchQueue.main.async { [weak self] in
                guard let self, self.restoredAnchorInset != nil else { return }
                self.setNeedsLayout()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil, bounds.width > 0, bounds.height > 0 else { return }

            if needsRestoredNoteScrollReset {
                needsRestoredNoteScrollReset = false
                restoredAnchorInset = adjustedContentInset
                setContentOffset(restingTopAnchor, animated: false)
                return
            }

            settleRestoredAnchor()
            // TextKit can correct its estimated content height without any offset write,
            // so `scrollViewDidScroll` alone misses an offset this leaves out of range.
            clampIdleOffset()
        }

        /// Keeps a freshly restored, untouched viewport on the top anchor.
        ///
        /// The restore lands while the menu is dismissing, so the viewport can be parked at the
        /// raw view top (`contentOffset.y == 0`) instead of `-adjustedContentInset.top` — the
        /// first lines then sit clipped above the screen until the keyboard rebuilds the
        /// viewport by scrolling the caret. Every layout and every offset write therefore
        /// re-asserts the anchor while the restore is still untouched; a drag or typing ends the
        /// tracking. Focus deliberately does NOT end it: the menu dismissal can hand the text
        /// view focus before UIKit re-parks the offset, and clearing on focus there would let the
        /// broken offset survive. Any focused position other than the raw view top is left alone,
        /// so caret scrolling is never fought.
        func settleRestoredAnchor() {
            guard restoredAnchorInset != nil, !isTracking, !isDecelerating,
                  window != nil, bounds.width > 0, bounds.height > 0 else { return }
            let anchor = restingTopAnchor
            // While editing, only the known-broken state is corrected: an offset parked at the
            // raw view top when the anchor sits below it. Any other focused position is UIKit's
            // caret scrolling and must not be fought.
            let parkedAtRawTop = abs(contentOffset.y) <= 0.5
            if abs(contentOffset.y - anchor.y) > 0.5, !isFirstResponder || parkedAtRawTop {
                setContentOffset(anchor, animated: false)
            }
            restoredAnchorInset = adjustedContentInset
        }

        /// Stops tracking the restore anchor — the viewport is the user's from here on.
        func endRestoredAnchorTracking() {
            restoredAnchorInset = nil
        }

        /// Any inset change re-runs the layout, so a parked viewport follows the anchor.
        override var contentInset: UIEdgeInsets {
            didSet {
                if restoredAnchorInset != nil { setNeedsLayout() }
            }
        }

        /// A new content height must reach the idle clamp even when nothing scrolls. It is
        /// deferred to layout so a transient height during a text mutation is not acted on.
        override var contentSize: CGSize {
            didSet {
                if contentSize != oldValue, !isFirstResponder { setNeedsLayout() }
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reconcileTopInset()
            if needsRestoredNoteScrollReset { setNeedsLayout() }
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            reconcileTopInset()
            if needsRestoredNoteScrollReset || restoredAnchorInset != nil { setNeedsLayout() }
        }

        /// Applies content padding without adding the safe area a second time.
        func reconcileTopInset() {
            guard window != nil else { return }
            let desired = ChromeMetrics.contentTopGap
            guard textContainerInset.top != desired else { return }
            textContainerInset = UIEdgeInsets(
                top: desired,
                left: ChromeMetrics.chromeHorizontalInset,
                bottom: 0,
                right: ChromeMetrics.chromeHorizontalInset
            )
        }

        // MARK: Idle resting-offset invariant

        /// Resting content-offset range for the given geometry: idle content may only sit
        /// between the adjusted top anchor and the scrolled bottom anchor. Content that
        /// fits the viewport collapses the range onto the top anchor alone.
        static func restingRange(
            contentSize: CGSize,
            boundsHeight: CGFloat,
            adjustedInset: UIEdgeInsets
        ) -> ClosedRange<CGFloat> {
            let top = -adjustedInset.top
            let bottom = max(top, contentSize.height - boundsHeight + adjustedInset.bottom)
            return top...bottom
        }

        /// Clamps a parked content offset back into the resting range so an idle editor
        /// never hangs content above the top inset (paste overshoot, post-restore
        /// relayout, keyboard dismissal). Guarded against attached layout only —
        /// UIKit's caret scrolling while first responder and the user's own scrolling
        /// (tracking/decelerating) are never touched, and valid offsets are not rewritten.
        func clampIdleOffset() {
            guard window != nil, bounds.width > 0, bounds.height > 0,
                  !isTracking, !isDecelerating, !isFirstResponder else { return }
            let range = Self.restingRange(
                contentSize: contentSize,
                boundsHeight: bounds.height,
                adjustedInset: adjustedContentInset
            )
            guard !range.contains(contentOffset.y) else { return }
            setContentOffset(
                CGPoint(
                    x: -adjustedContentInset.left,
                    y: min(max(contentOffset.y, range.lowerBound), range.upperBound)
                ),
                animated: false
            )
        }
    }

    // MARK: UIViewRepresentable

    /// Builds the editor with system-managed scroll insets and content-only text padding.
    func makeUIView(context: Context) -> UITextView {
        let textView = NoteTextView()

        textView.backgroundColor = .systemBackground
        textView.textColor = .label
        // `.automatic` leaves the safe area out until the text is long enough to scroll or
        // the editor has been focused, so a first paste scrolls against the wrong insets.
        textView.contentInsetAdjustmentBehavior = .always

        textView.textContainerInset = UIEdgeInsets(
            top: ChromeMetrics.contentTopGap,
            left: ChromeMetrics.chromeHorizontalInset,
            bottom: 0,
            right: ChromeMetrics.chromeHorizontalInset
        )
        textView.textContainer.lineFragmentPadding = 0

        applyFont(to: textView)

        textView.delegate = context.coordinator
        context.coordinator.textView = textView
        coordinatorBox?.coordinator = context.coordinator

        return textView
    }

    /// Reconcile font, text, and inset on divergence; explicit population also resets the viewport.
    /// The font divergence check covers a live Dynamic Type change mid-session.
    func updateUIView(_ uiView: UITextView, context: Context) {
        if needsFontReconcile(uiView) {
            applyFont(to: uiView)
        }

        NoteEditor.reserveBottomChrome(bottomChrome, in: uiView)

        context.coordinator.reconcileText(in: uiView)

        NoteEditor.reconcileInset(of: uiView)

        context.coordinator.onUndoStateChange = { [weak coordinatorBox] canUndo in
            // Value-guarded: updateUIView runs on every editor tick, and an
            // unconditional @Observable write during the update phase
            // self-invalidates the reading view — a self-sustaining loop.
            guard (coordinatorBox?.canUndo ?? false) != canUndo else { return }
            // Deferred out of the update phase: writing an @Observable value while
            // SwiftUI is updating its view graph invalidates during the same pass
            // ("Modifying state during view update"). The guard above keeps the
            // write idempotent; the hop keeps it out of the unsafe window.
            DispatchQueue.main.async {
                guard (coordinatorBox?.canUndo ?? false) != canUndo else { return }
                coordinatorBox?.canUndo = canUndo
            }
        }
        context.coordinator.onRedoStateChange = { [weak coordinatorBox] canRedo in
            // Same value guard and update-phase hop as the undo mirror above.
            guard (coordinatorBox?.canRedo ?? false) != canRedo else { return }
            DispatchQueue.main.async {
                guard (coordinatorBox?.canRedo ?? false) != canRedo else { return }
                coordinatorBox?.canRedo = canRedo
            }
        }
        context.coordinator.mirrorUndoState()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    // MARK: - Update-leg seam

    /// The additive `updateUIView` reconciliation leg: window-guarded and divergence-only, so
    /// an update tick writes nothing but the inset when the safe area has moved
    /// (EC-12 / EC-24). A view that is not a `NoteTextView` is left untouched.
    ///
    /// Factored out as a context-free seam because `UIViewRepresentableContext` has no public
    /// initializer, so the update leg cannot be driven directly from the test target.
    static func reconcileInset(of uiView: UITextView) {
        (uiView as? NoteTextView)?.reconcileTopInset()
    }

    /// Divergence-only, like the other update-leg writes. A focused editor re-reveals
    /// the caret, which a taller toolbar would otherwise cover.
    static func reserveBottomChrome(_ height: CGFloat, in uiView: UITextView) {
        guard uiView.contentInset.bottom != height else { return }
        uiView.contentInset.bottom = height
        uiView.verticalScrollIndicatorInsets.bottom = height
        if uiView.isFirstResponder {
            uiView.scrollRangeToVisible(uiView.selectedRange)
        }
    }

    // MARK: - Private helpers

    // MARK: - Coordinator

    /// `UITextViewDelegate` implementing the single pre-edit hook and the toolbar action
    /// hooks, plus the undo/redo-ability mirror that drives the Undo and Redo circles' visibility.
    ///
    /// Decision table (top-down; first matching row wins):
    ///
    /// | Condition | Action | Return |
    /// |-----------|--------|--------|
    /// | text=="\n" AND range.length==0 AND process!=nil | undo-grouped minimal replace, reseat caret | false |
    /// | text=="\n" AND range.length==0 AND process==nil | passthrough | true |
    /// | any other edit (non-newline, paste, "\n" with selection) | passthrough | true |
    ///
    /// Hard rules (FR-02 / EC-03): no post-edit diff predicate, and no boolean latch or
    /// re-entrancy flag — a direct `.text =` assignment in UIKit does not re-enter
    /// `shouldChangeTextIn`. `process` is computed from the pre-edit text and `range.location`.
    ///
    /// Action hooks dispatched by the bottom toolbar: `copyToPasteboard()`, `pasteAtCaret()`,
    /// `closeKeyboard()`, `applyIndentResult(text:range:)`, `undo()`, `redo()`. The optional
    /// `onUndoStateChange`/`onRedoStateChange` callbacks are nil-safe when `textView` is nil.
    final class Coordinator: NSObject, UITextViewDelegate {

        // MARK: Properties

        private let viewModel: NoteViewModel
        private var populationRevision = 0

        /// Weak handle to the live text view, set by `makeUIView` right after construction.
        /// `nil`-safe after the view deallocates — no retain cycle (EC-13).
        weak var textView: UITextView?

        /// Called whenever the mirrored undo-ability state is re-derived; wired
        /// to `CoordinatorBox.canUndo` in `updateUIView` so the Undo circle
        /// renders only when there is something to undo.
        var onUndoStateChange: ((Bool) -> Void)?

        /// Redo counterpart of `onUndoStateChange`, wired to `CoordinatorBox.canRedo`.
        var onRedoStateChange: ((Bool) -> Void)?

        // MARK: Init

        init(viewModel: NoteViewModel) {
            self.viewModel = viewModel
        }

        func reconcileText(in textView: UITextView) {
            if textView.text != viewModel.text {
                textView.text = viewModel.text
                // A wholesale write drops the paragraph attributes the text had, so a
                // restored or seeded note would render at the flat default leading for
                // the rest of the session. Re-apply them to the new content.
                applyEditorTextAttributes(to: textView)
                // Recorded ranges point into the replaced text; undoing or redoing one
                // would edit the wrong characters or raise NSRangeException.
                textView.undoManager?.removeAllActions()
                mirrorUndoState()
            }
            guard populationRevision != viewModel.populationRevision else { return }
            populationRevision = viewModel.populationRevision
            (textView as? NoteTextView)?.revealRestoredNote()
        }

        // MARK: Programmatic edits

        /// Applies a programmatic edit as the smallest replacement it really is, in
        /// one undo group, and re-anchors the selection.
        ///
        /// Why not `textView.text = newText`: a wholesale write is invisible to the
        /// undo manager. Every undo record registered by earlier typing keeps the
        /// range it was made against, so after a wholesale write those ranges point
        /// into a text that no longer has them — undoing them reverts the wrong
        /// characters or raises `NSRangeException`. Replacing only the span that
        /// differs keeps the stack coherent and makes a continuation or an indent a
        /// single undoable step, which is also what the user expects Undo to reverse.
        ///
        /// The edit is expressed as `old[prefix, oldEnd)` → `new[prefix, newEnd)`,
        /// where `prefix`/`suffix` are the code units the two texts share. Both
        /// continuation shapes reduce to one such replacement: the marker insertion
        /// and the "empty marker ends the list" deletion.
        ///
        /// `replace(_:withText:)` is programmatic, so UIKit does not call back into
        /// `shouldChangeTextIn` — the same property the previous `text =` write relied
        /// on. If the document positions cannot be resolved (a text view without a
        /// valid beginning/end), the fallback write drops the undo stack instead of
        /// leaving it pointing at the old text.
        private func replaceMinimalChange(
            in textView: UITextView,
            to newText: String,
            selection: NSRange
        ) {
            let old = (textView.text ?? "") as NSString
            let new = newText as NSString
            let oldLength = old.length
            let newLength = new.length

            var prefix = 0
            while prefix < oldLength, prefix < newLength,
                  old.character(at: prefix) == new.character(at: prefix) {
                prefix += 1
            }
            var suffix = 0
            while suffix < oldLength - prefix, suffix < newLength - prefix,
                  old.character(at: oldLength - 1 - suffix) == new.character(at: newLength - 1 - suffix) {
                suffix += 1
            }

            let changedRange = NSRange(location: prefix, length: oldLength - prefix - suffix)
            let replacement = new.substring(
                with: NSRange(location: prefix, length: newLength - prefix - suffix)
            )

            let start = textView.position(from: textView.beginningOfDocument, offset: changedRange.location)
            let end = start.flatMap {
                textView.position(from: $0, offset: changedRange.length)
            }
            if let start, let end, let textRange = textView.textRange(from: start, to: end) {
                let undo = textView.undoManager
                undo?.beginUndoGrouping()
                textView.replace(textRange, withText: replacement)
                undo?.endUndoGrouping()
            } else {
                textView.text = newText
                textView.undoManager?.removeAllActions()
            }

            let location = TextOffsetBridge.clamp(selection.location, length: newLength)
            textView.selectedRange = NSRange(
                location: location,
                length: TextOffsetBridge.clamp(selection.length, length: newLength - location)
            )
        }

        // MARK: Action hooks (dispatched by BottomToolbar)

        /// Copy the selected text to the system pasteboard — or the whole buffer when nothing
        /// is selected (a collapsed caret, or no live text view) (FR-16).
        ///
        /// Copies even when the buffer is empty — the share surface, not copy, is gated on
        /// non-empty (FR-08 vs FR-16).
        func copyToPasteboard() {
            let text = viewModel.text
            let ns = text as NSString
            if let range = textView?.selectedRange, range.length > 0 {
                let location = TextOffsetBridge.clamp(range.location, length: ns.length)
                let length = TextOffsetBridge.clamp(range.length, length: ns.length - location)
                if length > 0 {
                    UIPasteboard.general.string = ns.substring(with: NSRange(location: location, length: length))
                    return
                }
            }
            UIPasteboard.general.string = text
        }

        /// Insert the current pasteboard string at the caret position (FR-16 / EC-03).
        ///
        /// No-op when the pasteboard string is `nil` or empty (EC-03), and no-op after
        /// teardown (EC-13).
        func pasteAtCaret() {
            guard let tv = textView else { return }
            guard let raw = UIPasteboard.general.string, !raw.isEmpty else { return }
            // The buffer's contract is LF-only: the continuation and indent rules
            // only understand "\n", so a pasted CRLF note would produce empty
            // numbered items and outdent round-trip drift. Same rule as an inbound
            // share, minus the blank rejection (pasting spaces pastes spaces).
            let paste = IncomingTextKt.normalizeLineEndings(raw: raw)
            let range = tv.selectedRange
            if let textRange = tv.selectedTextRange {
                tv.replace(textRange, withText: paste)
            } else {
                // No live selection range: resolve a CLAMPED range through document
                // positions and replace through UIKit, which keeps undo coherent. The
                // previous NSMutableString + `text =` path could raise NSRangeException
                // on a stale range and left the undo stack pointing at the old text.
                let length = (tv.text as NSString).length
                let location = TextOffsetBridge.clamp(range.location, length: length)
                let replaceLength = TextOffsetBridge.clamp(range.length, length: length - location)
                if let start = tv.position(from: tv.beginningOfDocument, offset: location),
                   let end = tv.position(from: start, offset: replaceLength),
                   let textRange = tv.textRange(from: start, to: end) {
                    tv.replace(textRange, withText: paste)
                }
            }
            viewModel.updateText(tv.text ?? "")
            mirrorUndoState()
            // Programmatic replacement bypasses UIKit's own caret scrolling, so a paste
            // while the keyboard is up can leave the caret (and the pasted tail) outside
            // the visible area. Lay the whole text out first so the target is not computed
            // from an estimated height, then bring the caret into view; the idle clamp
            // after it is a no-op while first responder by design.
            if let layoutManager = tv.textLayoutManager {
                layoutManager.ensureLayout(for: layoutManager.documentRange)
            }
            tv.layoutIfNeeded()
            UIView.performWithoutAnimation {
                tv.scrollRangeToVisible(tv.selectedRange)
            }
            (tv as? NoteTextView)?.clampIdleOffset()
        }

        /// Resign first responder on the live text view, dismissing the keyboard (FR-16).
        ///
        /// No-op after teardown (EC-13).
        func closeKeyboard() {
            textView?.resignFirstResponder()
        }

        func clearEditor(savingTo recovery: RecoveryRepository) {
            guard let tv = textView, !tv.text.isEmpty,
                  let range = tv.textRange(from: tv.beginningOfDocument, to: tv.endOfDocument) else { return }
            tv.unmarkText()
            // Keep the note when the store cannot take it: clearing a buffer whose
            // save was refused would destroy the only copy (FR-07 applies here too).
            let attempt = SaveNoteToRecovery(repository: recovery).attemptSave(text: tv.text)
            guard !attempt.failed else { return }
            tv.undoManager?.beginUndoGrouping()
            tv.replace(range, withText: "")
            tv.undoManager?.endUndoGrouping()
            viewModel.updateText(tv.text ?? "")
            mirrorUndoState()
            (tv as? NoteTextView)?.clampIdleOffset()
        }

        /// Assign the indent/outdent result back to the live text view (FR-17).
        ///
        /// Sets the selection and applies only the span that actually changed, inside
        /// one undo group — the same reason `replaceMinimalChange` exists: a
        /// wholesale `text =` write leaves older undo records pointing at ranges of a
        /// text that no longer exists. No-op after teardown (EC-13).
        ///
        /// - Parameters:
        ///   - text:  The new full buffer text returned by `viewModel.indent`/`outdent`.
        ///   - range: The new selection returned by the same call (UTF-16 NSRange).
        func applyIndentResult(text: String, range: NSRange) {
            guard let tv = textView else { return }
            replaceMinimalChange(in: tv, to: text, selection: range)
            mirrorUndoState()
            (tv as? NoteTextView)?.clampIdleOffset()
        }

        /// Invoke the text view's native undo manager and mirror the reverted
        /// buffer text back into the view model (DD-10).
        ///
        /// Undo goes through `UITextView.undoManager` — the same mechanism the
        /// keyboard's built-in undo uses — so reversed edits arrive as ordinary
        /// UIKit commits (including the `textViewDidChange` mirror when the edit
        /// registers as one). The explicit re-mirror is the safety net for
        /// programmatic reversals that do not surface as delegate events.
        /// No-op after teardown (EC-13).
        func undo() {
            guard let tv = textView else { return }
            tv.undoManager?.undo()
            viewModel.updateText(tv.text ?? "")
            mirrorUndoState()
            (tv as? NoteTextView)?.clampIdleOffset()
        }

        /// Re-apply the last undone edit and mirror the resulting buffer back into the
        /// view model; the counterpart of `undo()`. No-op after teardown (EC-13).
        func redo() {
            guard let tv = textView else { return }
            tv.undoManager?.redo()
            viewModel.updateText(tv.text ?? "")
            mirrorUndoState()
            (tv as? NoteTextView)?.clampIdleOffset()
        }

        /// Re-derive the undo/redo state off the live text view and report it through
        /// `onUndoStateChange` and `onRedoStateChange` (the circles' visibility mirror).
        /// A detached view reports `false` — there is nothing to undo or redo once the
        /// surface is gone (EC-13). Internal (not private): `updateUIView` of the
        /// enclosing representable drives the initial sync through this method,
        /// and nested-type privacy would make it inaccessible there.
        func mirrorUndoState() {
            let undoManager = textView?.undoManager
            onUndoStateChange?(undoManager?.canUndo ?? false)
            onRedoStateChange?(undoManager?.canRedo ?? false)
        }

        // MARK: UITextViewDelegate — the single pre-edit hook (FR-02)

        /// The only `UITextViewDelegate` text-gating method (FR-02), implementing the
        /// decision table above.
        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {

            if text == "\n", range.length == 0 {
                let caret = TextOffsetBridge.caretOffset(
                    from: range,
                    in: textView.text as NSString
                )

                if let result = ListContinuation.shared.process(
                    fullText: textView.text,
                    caretOffset: Int32(caret)
                ) {
                    // One minimal, undo-grouped replacement instead of a wholesale
                    // write, so Undo reverses exactly this continuation and earlier
                    // undo records keep pointing at ranges that still exist.
                    replaceMinimalChange(
                        in: textView,
                        to: result.text,
                        selection: TextOffsetBridge.collapsedRange(
                            at: Int(result.caret),
                            in: result.text as NSString
                        )
                    )

                    // Mirror unless the editor already did: `replace` drives the text
                    // input system, so `textViewDidChange` normally mirrors for us. The
                    // guard keeps the mirror exactly-once (EC-03) either way.
                    if viewModel.text != textView.text {
                        viewModel.updateText(textView.text ?? "")
                    }
                    // Read after the undo group closed: a new edit discards the redo stack.
                    mirrorUndoState()

                    return false
                }

                return true
            }

            return true
        }

        // MARK: UITextViewDelegate — committed-text mirror

        /// Mirror committed text into the `NoteViewModel` after every UIKit-applied edit
        /// (FR-13), and re-mirror the undo-ability state for the Undo circle's visibility.
        ///
        /// The continuation branch returns `false` and applies its edit through
        /// `replace(_:withText:)`, which runs through the text input system: this
        /// callback therefore fires for a continuation too, and the hook's own mirror
        /// is guarded so the model is written exactly once (EC-03).
        func textViewDidChange(_ textView: UITextView) {
            viewModel.updateText(textView.text)
            mirrorUndoState()
            // Typing ends the restore state: the viewport is the editor's from here on.
            (textView as? NoteTextView)?.endRestoredAnchorTracking()
        }

        // MARK: UIScrollViewDelegate — idle viewport settle

        /// Watches every offset write UIKit performs while no editing session is active,
        /// so the invariant in `NoteTextView.clampIdleOffset` also runs for adjustments
        /// the coordinator's own mutation sites never cause — the late TextKit relayout
        /// after a restore and UIKit's stale caret-scrolling on programmatic edits.
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let editor = scrollView as? NoteTextView else { return }
            editor.clampIdleOffset()
            editor.settleRestoredAnchor()
        }

        /// A user drag owns the viewport from then on — the restore anchor stops tracking.
        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            (scrollView as? NoteTextView)?.endRestoredAnchorTracking()
        }
    }
}
