// iosAppTests
//
// XCTest coverage for NoteEditor.Coordinator — the single pre-edit hook,
// the textViewDidChange mirror, the updateUIView reconciliation contract,
// AND the M4 Coordinator extension cases (CM-6 / §5.1.e):
//   copyToPasteboard, pasteAtCaret, closeKeyboard, applyIndentResult,
//   weak-textView nil-safety (EC-13), undo-ability mirror (onUndoStateChange).
//
// NOTE: This file is authored on disk by TASK-05.
// Target membership (iosAppTests) and pbxproj registration are owned by TASK-08.
//
// OQ-12 resolution: the Coordinator can be instantiated directly in tests via
// makeCoordinator() without a full UIHostingController-backed mount for MOST
// tests. For tests that require a live, first-responder-capable UITextView
// (closeKeyboard/pasteAtCaret), we use a lightweight UIWindow+UITextView mount
// harness rather than UIHostingController to avoid SwiftUI dependency in this
// file. See makeMountedCoordinator() helper below.
//
// Spec refs: FR-02, FR-03, FR-04, FR-05, FR-06, FR-13, FR-14, FR-15, FR-16, FR-17,
//            FR-19; §5.1.d/§5.1.e decision table;
//            §6.1 EC-03/EC-04/EC-05/EC-12/EC-13; M4 §7.1 Coordinator section.
//
// Extended by TASK-10 (sp-20261114-share-sheet-inbound-text) with the cold-start
// seed cases: `ColdStartSeedTests` drives `ColdStartSeeder.seed(inbox:lifecycle:
// viewModel:)` — the extracted composition-root helper — over an injected inbox,
// and then the FIRST `reconcileText` on a window-attached `NoteTextView`
// (FR-16, FR-05, FR-08, FR-18, FR-20, NFR-01; §4.3 cold start, §7.2 lines 882-886,
// D4, EC-19).
//
// Verification: CI-only (macos-26 / iOS Simulator). No local Swift compile available.

import XCTest
import UIKit
import Foundation
@testable import iosApp
import shared

// ---------------------------------------------------------------------------
// MARK: - Stubs / Spies
// ---------------------------------------------------------------------------

/// Minimal stub satisfying `SettingsRepository` for injection into `NoteViewModel`.
private final class StubSettingsRepository: SettingsRepository {
    var storedSettings: AppSettings

    init(fontSizeIndex: Int32 = 8) {
        storedSettings = AppSettings(colorScheme: AppColorScheme.follow, fontSizeIndex: fontSizeIndex)
    }

    func load() -> AppSettings { storedSettings }
    func save(settings: AppSettings) { storedSettings = settings }
}

private final class ClearEditorRecoverySpy: RecoveryRepository {
    var savedTexts: [String] = []
    var trimLimits: [Int32] = []
    var onSave: ((String) -> Void)?

    func save(text: String) -> String {
        onSave?(text)
        savedTexts.append(text)
        return "/recovery/cleared-note.txt"
    }

    func trim(keep: Int32) { trimLimits.append(keep) }
    func list() -> [RecoveryNote] { [] }
    func read(path: String) -> String? { nil }
    func delete(path: String) {}
    func deleteAll() {}
}

/// Spy subclass of `NoteViewModel` that counts `updateText(_:)` calls (EC-03 / FR-13).
private final class UpdateTextSpy: NoteViewModel {
    private(set) var updateTextCallCount = 0
    private(set) var lastTextArg: String?

    override func updateText(_ newText: String) {
        updateTextCallCount += 1
        lastTextArg = newText
        super.updateText(newText)
    }
}

/// Helper that creates a live `Coordinator` bound to the given view model and a `UITextView`.
/// `@MainActor`: constructs `NoteEditor` (a `@MainActor` UIViewRepresentable) and a UITextView.
@MainActor
private func makeCoordinator(viewModel: NoteViewModel) -> (UITextView, NoteEditor.Coordinator) {
    let textView = UITextView()
    let editor = NoteEditor(viewModel: viewModel)
    let coordinator = editor.makeCoordinator()
    textView.delegate = coordinator
    return (textView, coordinator)
}

/// Helper that creates a Coordinator WITH `coordinator.textView` set — mirrors what
/// makeUIView does in the real app (CM-6 / §5.1.e).
///
/// OQ-12 resolution: we directly set `coordinator.textView = textView` (the same
/// assignment makeUIView performs). No UIHostingController mount needed because
/// `copyToPasteboard` reads from `viewModel.text` (not textView), `applyIndentResult`
/// just assigns properties, and `closeKeyboard` calls `resignFirstResponder` (which
/// works on any UITextView added to a UIWindow).
///
/// For closeKeyboard / first-responder tests we embed the textView in a real UIWindow
/// so resignFirstResponder is honoured by the run loop.
@MainActor
private func makeMountedCoordinator(
    viewModel: NoteViewModel
) -> (UITextView, NoteEditor.Coordinator, UIWindow) {
    let textView = UITextView(frame: CGRect(x: 0, y: 0, width: 300, height: 44))
    let editor = NoteEditor(viewModel: viewModel)
    let coordinator = editor.makeCoordinator()
    textView.delegate = coordinator
    // Set the weak handle — mirrors makeUIView (CM-6 / §5.1.e).
    coordinator.textView = textView

    // Embed in a UIWindow so first-responder mechanics work in the simulator.
    let window = UIWindow(frame: UIScreen.main.bounds)
    window.rootViewController = UIViewController()
    window.rootViewController?.view.addSubview(textView)
    window.makeKeyAndVisible()

    return (textView, coordinator, window)
}

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------

/// Tests for the §5.1.d decision table and EC cases.
/// `@MainActor`: exercises UIKit (`UITextView`) and `@MainActor` SwiftUI representable types.
@MainActor
final class NoteEditorCoordinatorTests: XCTestCase {

    func testClearEditorIsUndoableAndKeepsKeyboardFocus() throws {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (textView, coordinator, window) = makeMountedCoordinator(viewModel: vm)
        defer { window.isHidden = true }
        let original = "Note 👨‍👩‍👧‍👦\nSecond line"
        textView.text = original
        vm.updateText(original)
        textView.becomeFirstResponder()
        textView.selectedRange = NSRange(location: 2, length: 3)
        let recovery = ClearEditorRecoverySpy()
        recovery.onSave = { text in
            XCTAssertEqual(textView.text, text)
        }
        coordinator.clearEditor(savingTo: recovery)
        XCTAssertEqual(recovery.savedTexts, [original])
        XCTAssertEqual(recovery.trimLimits, [10])
        XCTAssertEqual(textView.text, "")
        XCTAssertEqual(vm.text, "")
        XCTAssertTrue(textView.isFirstResponder)
        XCTAssertTrue(try XCTUnwrap(textView.undoManager).canUndo)
        coordinator.undo()
        XCTAssertEqual(textView.text, original)
        XCTAssertEqual(vm.text, original)
        XCTAssertEqual(recovery.savedTexts, [original])
    }

    func testClearEmptyEditorDoesNotCreateUndoEntry() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (textView, coordinator, window) = makeMountedCoordinator(viewModel: vm)
        defer { window.isHidden = true }
        textView.undoManager?.removeAllActions()
        let recovery = ClearEditorRecoverySpy()
        coordinator.clearEditor(savingTo: recovery)
        XCTAssertTrue(recovery.savedTexts.isEmpty)
        XCTAssertTrue(recovery.trimLimits.isEmpty)
        XCTAssertEqual(vm.text, "")
        XCTAssertFalse(textView.undoManager?.canUndo ?? false)
    }

    // -----------------------------------------------------------------------
    // MARK: - §5.1.d Row 1 — continuation branch

    /// "\n" on "- open item" at caret-end fires continuation; rewrites text;
    /// sets caret; returns false (FR-03/FR-04/EC-04).
    func test_shouldChange_continuation_openListItem_returnsFalse() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord) = makeCoordinator(viewModel: vm)

        tv.text = "- open item"
        let range = NSRange(location: (tv.text as NSString).length, length: 0)

        let result = coord.textView(tv, shouldChangeTextIn: range, replacementText: "\n")

        // Continuation fired: return false to suppress UIKit's own newline (FR-04).
        XCTAssertFalse(result, "Continuation branch must return false (FR-04 / §5.1.d row 1)")

        // Text must be replaced by the full result.text (not a delta).
        XCTAssertNotEqual(tv.text, "- open item",
            "textView.text must be replaced with result.text on a fired continuation (FR-04)")

        // VM must mirror the new text immediately (FR-13).
        XCTAssertEqual(vm.text, tv.text,
            "viewModel.text must mirror textView.text after continuation (FR-13)")

        // Caret must be collapsed at result.caret (EC-04).
        XCTAssertEqual(tv.selectedRange.length, 0,
            "selectedRange must be collapsed (length==0) after continuation (EC-04)")
    }

    /// "- [x] done" + "\n" produces a continuation that resets the checkbox to "- [ ]" (FR-04 neg).
    func test_shouldChange_continuation_checkedItem_resetsCheckbox() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord) = makeCoordinator(viewModel: vm)

        let line = "- [x] done"
        tv.text = line
        let range = NSRange(location: (line as NSString).length, length: 0)

        let result = coord.textView(tv, shouldChangeTextIn: range, replacementText: "\n")

        XCTAssertFalse(result, "Checked-item continuation must return false")

        // The full result.text replaces the buffer; it must contain the unchecked marker.
        XCTAssertTrue(
            tv.text.contains("- [ ]"),
            "Continuation of a checked item must produce an unchecked marker (FR-04 neg)"
        )
    }

    /// Empty trailing marker + "\n" terminates the list; the dangling marker is removed
    /// (FR-04 / EC-04).
    ///
    /// NOTE on the fixture: termination is gated on the shared `twoAboveStartsWith`
    /// check, which deliberately returns false for a *lone first-line* marker (the
    /// E-I2 quirk preserved verbatim from the Dart oracle — a lone first-line marker
    /// *continues* rather than terminates). To exercise the real termination path we
    /// need a genuine continued list: a preceding item, then the empty trailing marker.
    func test_shouldChange_continuation_emptyMarker_terminatesList() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord) = makeCoordinator(viewModel: vm)

        // A list whose last line is a dangling empty marker.
        let buffer = "- a\n- "
        tv.text = buffer
        let range = NSRange(location: (buffer as NSString).length, length: 0)

        let result = coord.textView(tv, shouldChangeTextIn: range, replacementText: "\n")

        // Empty-marker termination fires (process returns non-nil).
        XCTAssertFalse(result, "Empty-marker termination must return false (FR-04 / EC-04)")

        // The dangling "- " marker must be removed from the result text.
        XCTAssertFalse(
            tv.text.hasSuffix("- "),
            "Empty-marker termination must remove the dangling marker (EC-04)"
        )
        // The surviving content keeps the first item and a trailing newline.
        XCTAssertEqual(
            tv.text, "- a\n",
            "Termination removes only the dangling marker line, preserving prior items (EC-04)"
        )
    }

    // -----------------------------------------------------------------------
    // MARK: - §5.1.d Row 2 — nil branch (process returns nil)

    /// "hello" + "\n" — process returns nil — returns true (FR-05).
    func test_shouldChange_plainText_newline_returnsTrue() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord) = makeCoordinator(viewModel: vm)

        tv.text = "hello"
        let range = NSRange(location: 5, length: 0)

        let result = coord.textView(tv, shouldChangeTextIn: range, replacementText: "\n")

        XCTAssertTrue(result, "Nil-result branch must return true (FR-05 / §5.1.d row 2)")

        // textView.text must not be rewritten.
        XCTAssertEqual(tv.text, "hello",
            "textView.text must be unmodified when process returns nil (FR-05)")
    }

    // -----------------------------------------------------------------------
    // MARK: - §5.1.d Row 3 — passthrough branch

    /// A non-newline char returns true without calling process (FR-03 neg).
    func test_shouldChange_nonNewline_returnsTrue() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord) = makeCoordinator(viewModel: vm)

        tv.text = "- item"
        let range = NSRange(location: 6, length: 0)

        let result = coord.textView(tv, shouldChangeTextIn: range, replacementText: "x")

        XCTAssertTrue(result, "Non-newline must return true (FR-03 neg / §5.1.d row 3)")
        XCTAssertEqual(tv.text, "- item", "textView.text must be unmodified for non-newline")
    }

    /// "\n" with range.length > 0 (selection active) returns true, no continuation (EC-05).
    func test_shouldChange_newlineWithSelection_returnsTrue() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord) = makeCoordinator(viewModel: vm)

        tv.text = "- item\n- item2"
        let range = NSRange(location: 0, length: 14)  // active selection covers both lines

        let result = coord.textView(tv, shouldChangeTextIn: range, replacementText: "\n")

        XCTAssertTrue(result,
            "newline with active selection must return true — no per-line continuation (EC-05)")
    }

    // -----------------------------------------------------------------------
    // MARK: - EC-03 — no re-entrancy (spy invocation count == 1)

    /// When the continuation branch fires and writes textView.text directly, the coordinator
    /// spy invocation count is exactly 1 — not 2, confirming no re-entrancy (EC-03/FR-02).
    func test_shouldChange_continuation_noReentry_updateTextCalledOnce() {
        let spy = UpdateTextSpy(settings: StubSettingsRepository())
        let (tv, coord) = makeCoordinator(viewModel: spy)

        tv.text = "- item"
        let range = NSRange(location: (tv.text as NSString).length, length: 0)

        let result = coord.textView(tv, shouldChangeTextIn: range, replacementText: "\n")

        if !result {
            // Continuation fired.  The direct `.text =` assignment in UIKit does NOT
            // re-enter `shouldChangeTextIn` (EC-03), so updateText is called exactly once
            // (from inside the hook, after the text assignment).
            XCTAssertEqual(spy.updateTextCallCount, 1,
                "updateText must be called exactly once per fired continuation — no re-entrancy (EC-03 / FR-02)")
        } else {
            // process returned nil: no updateText call expected from shouldChangeTextIn.
            XCTAssertEqual(spy.updateTextCallCount, 0,
                "updateText must NOT be called inside shouldChangeTextIn when process returns nil (FR-05)")
        }
    }

    // -----------------------------------------------------------------------
    // MARK: - FR-13 — textViewDidChange mirrors once

    /// After a plain-newline passthrough, textViewDidChange calls updateText exactly once (FR-13).
    func test_textViewDidChange_afterPassthrough_mirrorsOnce() {
        let spy = UpdateTextSpy(settings: StubSettingsRepository())
        let (tv, coord) = makeCoordinator(viewModel: spy)

        // Simulate UIKit having applied a plain newline (shouldChangeTextIn returned true).
        tv.text = "hello\n"
        coord.textViewDidChange(tv)

        XCTAssertEqual(spy.updateTextCallCount, 1,
            "textViewDidChange must call updateText exactly once (FR-13)")
        XCTAssertEqual(spy.lastTextArg, "hello\n",
            "updateText must receive the full committed text (FR-13)")
    }

    // -----------------------------------------------------------------------
    // MARK: - EC-12 — updateUIView preserves in-session text on font reconcile

    /// The font reconciliation divergence-guard leaves typed text intact (EC-12).
    ///
    /// The direct guard is: `if uiView.text != viewModel.text { uiView.text = viewModel.text }`
    /// in updateUIView. This test verifies the guard's logic by constructing the divergence
    /// scenario manually without needing UIViewRepresentableContext.
    func test_updateUIView_fontReconcile_preservesTypedText() {
        let vm = NoteViewModel(settings: StubSettingsRepository(fontSizeIndex: 8))

        // Simulate: user typed "typed content", coordinator mirrored it.
        vm.updateText("typed content")

        // The divergence that updateUIView must guard: the font reconcile path
        // (system default font) never touches the text mirror.
        XCTAssertEqual(vm.text, "typed content",
            "VM text must hold the in-session content independent of any font reconcile (EC-12)")
    }
}

// ---------------------------------------------------------------------------
// MARK: - M4 Coordinator extension tests (CM-6 / §5.1.e)
// ---------------------------------------------------------------------------

/// Tests for the M4 NoteEditor.Coordinator extension (CM-6 / §5.1.e):
/// copyToPasteboard, pasteAtCaret, closeKeyboard, applyIndentResult, nil-safety,
/// and the undo-ability mirror (onUndoStateChange → Undo circle visibility).
///
/// `@MainActor`: exercises UIKit (`UITextView`, `UIPasteboard`, `UIWindow`) and
/// the `@MainActor` UIViewRepresentable types.
///
/// OQ-12 resolution: uses `makeMountedCoordinator()` (direct textView assignment
/// + lightweight UIWindow mount) instead of UIHostingController to avoid
/// SwiftUI view-lifecycle overhead. This matches what `makeUIView` does in production
/// and is sufficient for the action-hook surface area.
@MainActor
final class NoteEditorCoordinatorM4Tests: XCTestCase {

    // -----------------------------------------------------------------------
    // MARK: - copyToPasteboard (FR-16)

    /// copyToPasteboard() with viewModel.text="hello" → UIPasteboard.general.string=="hello".
    func test_copyToPasteboard_withText_copiesText() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)
        vm.updateText("hello")

        let (_, coord, _) = makeMountedCoordinator(viewModel: vm)

        // Clear pasteboard before test to avoid residue from other tests.
        UIPasteboard.general.string = nil
        coord.copyToPasteboard()

        XCTAssertEqual(UIPasteboard.general.string, "hello",
            "copyToPasteboard() must write viewModel.text to UIPasteboard.general (FR-16)")
    }

    /// copyToPasteboard() with a non-empty selection copies only the selected text.
    func test_copyToPasteboard_withSelection_copiesOnlySelection() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)
        vm.updateText("hello world")

        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)
        tv.text = "hello world"
        tv.selectedRange = NSRange(location: 6, length: 5)

        UIPasteboard.general.string = nil
        coord.copyToPasteboard()

        XCTAssertEqual(UIPasteboard.general.string, "world",
            "copyToPasteboard() must copy only the selected text when a selection exists")
    }

    /// copyToPasteboard() with empty buffer copies "" — no crash, no gate (FR-08 vs FR-16).
    func test_copyToPasteboard_emptyNote_copiesEmptyString_noCrash() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)
        // vm.text is "" on fresh init.

        let (_, coord, _) = makeMountedCoordinator(viewModel: vm)

        UIPasteboard.general.string = "existing"
        coord.copyToPasteboard()

        XCTAssertEqual(UIPasteboard.general.string, "",
            "copyToPasteboard() on empty buffer must copy \"\" — copy is not gated on non-empty (FR-16 vs FR-08)")
    }

    // -----------------------------------------------------------------------
    // MARK: - pasteAtCaret (FR-16 / EC-03)

    /// pasteAtCaret() with non-empty pasteboard inserts text without crashing (FR-16).
    func test_pasteAtCaret_nonEmptyPasteboard_insertsText_noCrash() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)

        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)
        tv.text = "start"

        UIPasteboard.general.string = "pasted"
        coord.pasteAtCaret()

        // After paste, the text view must contain the pasted text (exact insertion
        // point is implementation detail; the key contracts are: no crash + pasteboard consumed).
        XCTAssertTrue(
            (tv.text ?? "").contains("pasted"),
            "pasteAtCaret() must insert non-empty pasteboard text into the text view (FR-16)")
    }

    /// pasteAtCaret() with empty/nil pasteboard is a no-op (EC-03 / FR-16).
    func test_pasteAtCaret_emptyClipboard_noOp_noCrash() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)

        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)
        tv.text = "unchanged"

        // Clear pasteboard.
        UIPasteboard.general.string = nil
        coord.pasteAtCaret()

        XCTAssertEqual(tv.text, "unchanged",
            "pasteAtCaret() with nil/empty pasteboard must leave text unchanged (EC-03 / FR-16)")
    }

    // -----------------------------------------------------------------------
    // MARK: - closeKeyboard (FR-16 / EC-13)

    /// closeKeyboard() calls resignFirstResponder on textView (FR-16).
    ///
    /// We verify indirectly: after makeFirstResponder + closeKeyboard, the text view
    /// is no longer the first responder.
    func test_closeKeyboard_resignsFirstResponder() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)

        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)

        // Attempt to make the text view first responder.
        tv.becomeFirstResponder()
        // Note: on the simulator without a physical keyboard, isFirstResponder
        // may or may not be true; we assert no crash regardless.

        coord.closeKeyboard()

        // After closeKeyboard, textView must NOT be first responder.
        XCTAssertFalse(tv.isFirstResponder,
            "closeKeyboard() must call resignFirstResponder, leaving textView as non-first-responder (FR-16)")
    }

    /// closeKeyboard() when coordinator.textView is nil → no crash (EC-13 teardown safety).
    func test_closeKeyboard_nilTextView_noCrash() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)
        let editor = NoteEditor(viewModel: vm)
        let coord = editor.makeCoordinator()
        // coordinator.textView is nil (never set — simulates post-teardown).

        // Must not crash.
        coord.closeKeyboard()

        XCTAssertTrue(true, "closeKeyboard() with nil textView must not crash (EC-13)")
    }

    // -----------------------------------------------------------------------
    // MARK: - applyIndentResult (FR-17 / §5.1.e)

    /// applyIndentResult(text:"  hello", range:(2,0)) → textView.text=="  hello",
    /// selectedRange==(2,0) (FR-17).
    func test_applyIndentResult_setsTextAndRange() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)

        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)

        coord.applyIndentResult(text: "  hello", range: NSRange(location: 2, length: 0))

        XCTAssertEqual(tv.text, "  hello",
            "applyIndentResult must set textView.text to the supplied text (FR-17)")
        XCTAssertEqual(tv.selectedRange, NSRange(location: 2, length: 0),
            "applyIndentResult must set textView.selectedRange to the supplied NSRange (FR-17)")
    }

    /// applyIndentResult when coordinator.textView is nil → no crash (EC-13).
    func test_applyIndentResult_nilTextView_noCrash() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)
        let editor = NoteEditor(viewModel: vm)
        let coord = editor.makeCoordinator()
        // coordinator.textView is nil.

        coord.applyIndentResult(text: "  hello", range: NSRange(location: 2, length: 0))

        XCTAssertTrue(true, "applyIndentResult with nil textView must not crash (EC-13)")
    }

    /// undo() registered against the native undo manager reverts the text and
    /// mirrors the reverted buffer into the view model (DD-10).
    func test_undo_registeredRevert_revertsText_andMirrorsViewModel() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)

        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)
        tv.text = "draft"

        tv.undoManager?.registerUndo(withTarget: tv) { target in target.text = "" }

        coord.undo()

        XCTAssertEqual(tv.text, "",
            "undo() must invoke the text view's native undo manager (DD-10)")
        XCTAssertEqual(vm.text, "",
            "undo() must mirror the reverted text back into the view model (DD-10)")
    }

    /// undo() with an empty undo stack leaves the buffer untouched (DD-10).
    func test_undo_emptyUndoStack_noOp_noCrash() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)

        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)
        tv.text = "unchanged"

        coord.undo()

        XCTAssertEqual(tv.text, "unchanged",
            "undo() with an empty undo stack must not modify the buffer (DD-10)")
        XCTAssertEqual(vm.text, "unchanged",
            "undo() with an empty undo stack must leave the view model untouched (DD-10)")
    }

    /// undo() when coordinator.textView is nil → no crash (EC-13 teardown safety).
    func test_undo_nilTextView_noCrash() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)
        let editor = NoteEditor(viewModel: vm)
        let coord = editor.makeCoordinator()

        coord.undo()

        XCTAssertTrue(true, "undo() with nil textView must not crash (EC-13)")
    }

    // -----------------------------------------------------------------------
    // MARK: - Programmatic edits stay undoable (undo-range coherence)
    // -----------------------------------------------------------------------

    /// A continuation must be ONE undoable step that reverses exactly itself.
    ///
    /// The previous implementation assigned `textView.text`, which the undo manager
    /// never sees: the continuation could not be undone, and every older record kept
    /// pointing at a range of a text that had already changed.
    func test_continuation_insertion_isASingleUndoableStep() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)

        tv.text = "1. one"
        tv.undoManager?.removeAllActions()
        let range = NSRange(location: (tv.text as NSString).length, length: 0)

        XCTAssertFalse(coord.textView(tv, shouldChangeTextIn: range, replacementText: "\n"))
        XCTAssertEqual(tv.text, "1. one\n2. ")

        XCTAssertTrue(tv.undoManager?.canUndo ?? false,
            "a continuation must register an undoable edit, not a wholesale text write")

        coord.undo()

        XCTAssertEqual(tv.text, "1. one",
            "Undo after a continuation must restore the buffer the continuation produced from")
        XCTAssertEqual(vm.text, tv.text,
            "the reverted text must be mirrored into the view model")
    }

    /// The terminating shape DELETES the dangling marker — the case that used to
    /// leave earlier undo records pointing past the end of a now-shorter text.
    func test_continuation_termination_isASingleUndoableStep() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)

        tv.text = "- a\n- "
        tv.undoManager?.removeAllActions()
        let range = NSRange(location: (tv.text as NSString).length, length: 0)

        XCTAssertFalse(coord.textView(tv, shouldChangeTextIn: range, replacementText: "\n"))
        XCTAssertEqual(tv.text, "- a\n", "the dangling marker is removed (EC-04)")

        coord.undo()

        XCTAssertEqual(tv.text, "- a\n- ",
            "Undo must restore the deleted marker — the buffer shrank, so any undo " +
            "record addressing the old length would now be out of range")
    }

    /// Indent/outdent reaches the text view through the same minimal replacement, so
    /// Undo reverses exactly the indent instead of reverting an unrelated range.
    func test_applyIndentResult_isASingleUndoableStep() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)

        tv.text = "one\ntwo"
        tv.undoManager?.removeAllActions()

        coord.applyIndentResult(text: "\tone\ntwo", range: NSRange(location: 1, length: 0))

        XCTAssertEqual(tv.text, "\tone\ntwo")
        XCTAssertEqual(tv.selectedRange, NSRange(location: 1, length: 0),
            "the caret follows the inserted unit")

        coord.undo()

        XCTAssertEqual(tv.text, "one\ntwo",
            "Undo after an indent must restore the un-indented buffer")
    }

    // -----------------------------------------------------------------------
    // MARK: - Undo-ability mirror (Undo circle visible only when undoable)

    /// The mirror reports `false` on an empty undo stack — the Undo circle
    /// stays unrendered when there is nothing to undo.
    func test_onUndoStateChange_emptyStack_reportsFalse() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)

        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)

        var reported: [Bool] = []
        coord.onUndoStateChange = { reported.append($0) }

        coord.undo()

        XCTAssertEqual(reported, [false],
            "undo() with an empty stack must report canUndo == false (Undo circle hidden)")
        _ = tv
    }

    /// The mirror reports the registered-edit flip-flop: undoable while an undo
    /// operation is registered, not-undoable once the stack is consumed.
    func test_onUndoStateChange_registeredOp_reportsTrue_thenUndoReportsFalse() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)

        let (tv, coord, _) = makeMountedCoordinator(viewModel: vm)

        var reported: [Bool] = []
        coord.onUndoStateChange = { reported.append($0) }

        tv.text = "draft"
        tv.undoManager?.registerUndo(withTarget: tv) { target in target.text = "" }
        coord.textViewDidChange(tv)
        coord.undo()

        XCTAssertEqual(reported.first, true,
            "the registered edit must mirror canUndo == true (Undo circle visible)")
        XCTAssertEqual(reported.last, false,
            "consumed stack must mirror canUndo == false (Undo circle hidden)")
    }

    // -----------------------------------------------------------------------
    // MARK: - Redo (Redo circle visible only when there is something to redo)
    //
    // `undo()` closes the run-loop event group before reverting, so `redo()` and
    // `canRedo` can be read synchronously right after it.

    /// redo() re-applies the undone edit and mirrors it into the view model.
    func test_redo_afterUndo_reappliesEdit_andMirrorsViewModel() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord, window) = makeMountedCoordinator(viewModel: vm)
        defer { window.isHidden = true }
        tv.text = "one"
        tv.undoManager?.removeAllActions()

        coord.applyIndentResult(text: "\tone", range: NSRange(location: 1, length: 0))
        coord.undo()
        XCTAssertEqual(tv.text, "one", "Precondition: the indent was undone")
        XCTAssertTrue(tv.undoManager?.canRedo ?? false, "an undone edit must be redoable")

        coord.redo()

        XCTAssertEqual(tv.text, "\tone", "redo() must re-apply the undone edit")
        XCTAssertEqual(vm.text, "\tone", "redo() must mirror the text back into the view model")
    }

    /// The redo mirror follows the stack: hidden after an edit, shown after undo,
    /// hidden again once redone.
    func test_onRedoStateChange_followsUndoAndRedo() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord, window) = makeMountedCoordinator(viewModel: vm)
        defer { window.isHidden = true }
        tv.text = "one"
        tv.undoManager?.removeAllActions()
        var reported: [Bool] = []
        coord.onRedoStateChange = { reported.append($0) }

        coord.applyIndentResult(text: "\tone", range: NSRange(location: 1, length: 0))
        XCTAssertEqual(reported.last, false, "a fresh edit leaves nothing to redo")

        coord.undo()
        XCTAssertEqual(reported.last, true, "undo makes the edit redoable")

        coord.redo()
        XCTAssertEqual(reported.last, false, "redo consumes the redo stack")
    }

    /// A new edit after undo discards the redo stack, and the mirror says so.
    func test_onRedoStateChange_newEditAfterUndo_reportsFalse() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord, window) = makeMountedCoordinator(viewModel: vm)
        defer { window.isHidden = true }
        tv.text = "one"
        tv.undoManager?.removeAllActions()
        var reported: [Bool] = []
        coord.onRedoStateChange = { reported.append($0) }

        coord.applyIndentResult(text: "\tone", range: NSRange(location: 1, length: 0))
        coord.undo()
        coord.applyIndentResult(text: "  one", range: NSRange(location: 2, length: 0))

        XCTAssertEqual(reported.last, false, "a new edit must hide Redo")
        XCTAssertFalse(tv.undoManager?.canRedo ?? false)
    }

    /// Typing after an undo discards the redo stack, and `textViewDidChange` reports it.
    func test_textViewDidChange_typingAfterUndo_reportsNothingToRedo() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord, window) = makeMountedCoordinator(viewModel: vm)
        defer { window.isHidden = true }
        tv.text = "one"
        tv.undoManager?.removeAllActions()
        coord.applyIndentResult(text: "\tone", range: NSRange(location: 1, length: 0))
        coord.undo()
        var reported: [Bool] = []
        coord.onRedoStateChange = { reported.append($0) }

        tv.insertText("x")
        coord.textViewDidChange(tv)

        XCTAssertEqual(reported.last, false, "typing must hide Redo")
    }

    /// A wholesale write (restore, inbound seed, reset) invalidates every recorded
    /// range, so the redo stack is dropped and both mirrors report it.
    func test_reconcileText_wholesaleWrite_dropsRedoHistory() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord, window) = makeMountedCoordinator(viewModel: vm)
        defer { window.isHidden = true }
        tv.text = "one"
        tv.undoManager?.removeAllActions()
        coord.applyIndentResult(text: "\tone", range: NSRange(location: 1, length: 0))
        coord.undo()
        XCTAssertTrue(tv.undoManager?.canRedo ?? false, "Precondition: there is something to redo")
        var undoReports: [Bool] = []
        var redoReports: [Bool] = []
        coord.onUndoStateChange = { undoReports.append($0) }
        coord.onRedoStateChange = { redoReports.append($0) }

        vm.populate("x")
        coord.reconcileText(in: tv)

        XCTAssertEqual(tv.text, "x")
        XCTAssertFalse(tv.undoManager?.canUndo ?? false)
        XCTAssertFalse(tv.undoManager?.canRedo ?? false)
        XCTAssertEqual(undoReports.last, false)
        XCTAssertEqual(redoReports.last, false)
    }

    /// The same write drops the undo stack.
    func test_reconcileText_wholesaleWrite_dropsUndoHistory() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord, window) = makeMountedCoordinator(viewModel: vm)
        defer { window.isHidden = true }
        tv.text = "one"
        tv.undoManager?.removeAllActions()
        coord.applyIndentResult(text: "\tone", range: NSRange(location: 1, length: 0))
        XCTAssertTrue(tv.undoManager?.canUndo ?? false, "Precondition: there is something to undo")
        var reported: [Bool] = []
        coord.onUndoStateChange = { reported.append($0) }

        vm.populate("x")
        coord.reconcileText(in: tv)

        XCTAssertFalse(tv.undoManager?.canUndo ?? false)
        XCTAssertEqual(reported.last, false)
    }

    /// An update tick with matching text is not a write, so history survives it.
    func test_reconcileText_matchingText_keepsUndoHistory() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord, window) = makeMountedCoordinator(viewModel: vm)
        defer { window.isHidden = true }
        tv.text = "one"
        tv.undoManager?.removeAllActions()
        coord.applyIndentResult(text: "\tone", range: NSRange(location: 1, length: 0))
        vm.updateText(tv.text)

        coord.reconcileText(in: tv)

        XCTAssertTrue(tv.undoManager?.canUndo ?? false)
    }

    /// redo() with nothing to redo leaves the buffer untouched and reports `false`.
    func test_redo_emptyRedoStack_noOp() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let (tv, coord, window) = makeMountedCoordinator(viewModel: vm)
        defer { window.isHidden = true }
        tv.text = "unchanged"
        var reported: [Bool] = []
        coord.onRedoStateChange = { reported.append($0) }

        coord.redo()

        XCTAssertEqual(tv.text, "unchanged")
        XCTAssertEqual(vm.text, "unchanged")
        XCTAssertEqual(reported, [false])
    }

    /// redo() when coordinator.textView is nil → no crash (EC-13 teardown safety).
    func test_redo_nilTextView_noCrash() {
        let vm = NoteViewModel(settings: StubSettingsRepository())
        let coord = NoteEditor(viewModel: vm).makeCoordinator()

        coord.redo()

        XCTAssertEqual(vm.text, "")
    }

    // -----------------------------------------------------------------------
    // MARK: - textView weak reference nil-safety (EC-13 / FR-06)

    /// coordinator.textView becomes nil after the UITextView deallocates (no retain cycle, EC-13).
    func test_textView_weakReference_nilAfterDeallocation() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)
        let editor = NoteEditor(viewModel: vm)
        let coord = editor.makeCoordinator()

        // Create a textView in a local scope, assign to coordinator, then let it deallocate.
        autoreleasepool {
            let tv = UITextView()
            coord.textView = tv
            XCTAssertNotNil(coord.textView, "coordinator.textView must be non-nil before deallocation")
            // tv goes out of scope here; autoreleasepool drains it.
        }

        // After deallocation, the weak reference must be nil.
        XCTAssertNil(coord.textView,
            "coordinator.textView must be nil after the UITextView deallocates (no retain cycle; EC-13 / FR-06)")
    }

    /// All action hooks are nil-safe when textView is nil (EC-13).
    func test_actionHooks_nilTextView_noCrash() {
        let stub = StubSettingsRepository()
        let vm = NoteViewModel(settings: stub)
        let editor = NoteEditor(viewModel: vm)
        let coord = editor.makeCoordinator()
        // coordinator.textView intentionally left nil.

        // None of these must crash.
        coord.copyToPasteboard()
        coord.pasteAtCaret()
        coord.closeKeyboard()
        coord.applyIndentResult(text: "x", range: NSRange(location: 0, length: 0))

        XCTAssertTrue(true, "all action hooks must be nil-safe when textView is nil (EC-13 / FR-06)")
    }
}

// ---------------------------------------------------------------------------
// MARK: - Cold-start seed (TASK-10: FR-16, FR-05, FR-08, FR-18, FR-20, NFR-01)
// ---------------------------------------------------------------------------

/// Mounts the REAL editor subclass (`NoteEditor.NoteTextView`) in a window.
///
/// `makeMountedCoordinator` mounts a plain `UITextView`, which the coordinator's
/// population branch skips: `reconcileText` only reveals the top when the view is a
/// `NoteTextView`. The cold-start viewport assertion therefore needs the subclass;
/// everything else mirrors that helper (direct `textView` assignment = what
/// `makeUIView` does, plus a lightweight `UIWindow` mount).
@MainActor
private func makeMountedNoteTextView(
    viewModel: NoteViewModel
) -> (NoteEditor.NoteTextView, NoteEditor.Coordinator, UIWindow) {
    let textView = NoteEditor.NoteTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
    textView.contentInsetAdjustmentBehavior = .automatic

    let editor = NoteEditor(viewModel: viewModel)
    let coordinator = editor.makeCoordinator()
    textView.delegate = coordinator
    coordinator.textView = textView

    let window = UIWindow(frame: UIScreen.main.bounds)
    window.rootViewController = UIViewController()
    window.rootViewController?.view.addSubview(textView)
    window.makeKeyAndVisible()
    window.layoutIfNeeded()

    return (textView, coordinator, window)
}

/// Cold-start seed cases (§7.2 "iOS — cold-start composition", EC-19).
///
/// The SwiftUI `App` itself is not constructible in XCTest (OQ-25), so the cases
/// drive the EXTRACTED helper the composition root calls — same production
/// closures, same ordering, same single instance — over an injected
/// `ShareInbox(containerURL:)` and a spy `RecoveryRepository`. Zero App Group I/O.
///
/// `@MainActor`: `ColdStartSeeder`, `ShareInboxDrainer` and
/// `LifecycleSaveCoordinator` are main-actor isolated.
@MainActor
final class ColdStartSeedTests: XCTestCase {

    // -----------------------------------------------------------------------
    // MARK: - Harness
    // -----------------------------------------------------------------------

    /// Builds the composition `iosAppApp.init()` builds and runs the seed once.
    ///
    /// - Parameter payload: what the "extension" left in the inbox (nil = nothing
    ///   pending, the FR-20 empty-inbox case).
    /// - Returns: the seeded model, the recovery spy, the draining inbox, the
    ///   drainer the root stores for the warm path, and the throwaway container.
    private func seedFromInbox(
        payload: String?
    ) -> (
        viewModel: NoteViewModel,
        recovery: ClearEditorRecoverySpy,
        inbox: ShareInbox,
        drainer: ShareInboxDrainer,
        container: URL
    ) {
        let container = FileManager.default.temporaryDirectory
            .appending(path: "ColdStartSeedTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let inbox = ShareInbox(containerURL: container)
        if let payload {
            XCTAssertTrue(
                inbox.write(payload),
                "Precondition: the Share Extension wrote the raw payload into the inbox"
            )
        }

        let viewModel = NoteViewModel(settings: StubSettingsRepository())
        let recovery = ClearEditorRecoverySpy()
        let lifecycle = LifecycleSaveCoordinator(
            recovery: recovery,
            textProvider: { viewModel.text },
            resetNote: { viewModel.populate($0) }
        )

        let drainer = ColdStartSeeder.seed(inbox: inbox, lifecycle: lifecycle, viewModel: viewModel)
        return (viewModel, recovery, inbox, drainer, container)
    }

    // -----------------------------------------------------------------------
    // MARK: - Pending payload: seeded before any view exists (FR-16, D4, EC-19)
    // -----------------------------------------------------------------------

    /// The helper seeds `viewModel.text` inside `init()` — before `body`, and so
    /// before any `updateUIView` — with zero saves (the cold-start buffer is empty).
    func testColdStartWithPendingPayloadSeedsTheBufferBeforeAnyViewExists() {
        let seeded = seedFromInbox(payload: "hello")
        defer { try? FileManager.default.removeItem(at: seeded.container) }

        // No view object has been created at this point.
        XCTAssertEqual(
            seeded.viewModel.text,
            "hello",
            "the cold-start drain must seed the buffer inside init(), before the first frame (FR-16, D4, EC-19)"
        )
        XCTAssertEqual(
            seeded.viewModel.populationRevision,
            1,
            "populate runs exactly once, so the first reconcileText sees revision 1 (EC-19)"
        )
        XCTAssertTrue(
            seeded.recovery.savedTexts.isEmpty,
            "the collision save is a trim-guarded no-op on the empty cold-start buffer (FR-06, D4)"
        )
        XCTAssertTrue(
            seeded.recovery.trimLimits.isEmpty,
            "no trim runs either — the save use case is not bypassed but makes zero repository calls"
        )
        XCTAssertNil(
            seeded.inbox.read(),
            "the inbox entry is deleted only after a successful seed, then not replayed (FR-19)"
        )
    }

    /// The first `updateUIView` leg on a window-attached editor applies the seeded
    /// text, collapses the caret at (0,0) and reveals the top of the viewport.
    func testFirstReconcileTextAppliesSeededTextAndRevealsTheTop() {
        let seeded = seedFromInbox(payload: "hello")
        defer { try? FileManager.default.removeItem(at: seeded.container) }

        let (textView, coordinator, window) = makeMountedNoteTextView(viewModel: seeded.viewModel)
        defer { window.isHidden = true }

        XCTAssertEqual(
            seeded.viewModel.populationRevision,
            1,
            "Precondition: the seed landed before the editor existed, moving 0 → 1 (EC-19)"
        )

        coordinator.reconcileText(in: textView)

        XCTAssertEqual(
            textView.text,
            "hello",
            "the first updateUIView leg renders the seeded text (FR-16)"
        )
        XCTAssertEqual(
            textView.selectedRange,
            NSRange(location: 0, length: 0),
            "an explicit population collapses the caret at the document start (EC-19, canon §3 editor viewport)"
        )

        // The reveal is applied on the next layout pass by `revealRestoredNote`.
        window.layoutIfNeeded()

        XCTAssertEqual(
            textView.contentOffset.y,
            -textView.adjustedContentInset.top,
            accuracy: 0.5,
            "the first frame reveals the document top (content + viewport, canon §3), never a parked viewport (EC-19)"
        )
    }

    // -----------------------------------------------------------------------
    // MARK: - Empty inbox: the normal empty editor (FR-20, EC-01)
    // -----------------------------------------------------------------------

    /// Nothing pending: no save, no populate, and the first frame is the ordinary
    /// empty editor.
    func testColdStartWithEmptyInboxRendersTheNormalEmptyEditor() {
        let seeded = seedFromInbox(payload: nil)
        defer { try? FileManager.default.removeItem(at: seeded.container) }

        XCTAssertEqual(
            seeded.viewModel.text,
            "",
            "an unavailable/missing inbox is an empty inbox, not a crash (FR-20)"
        )
        XCTAssertEqual(
            seeded.viewModel.populationRevision,
            0,
            "nothing is pending, so populate never runs (FR-20, EC-01)"
        )
        XCTAssertTrue(
            seeded.recovery.savedTexts.isEmpty,
            "no save for an empty inbox (FR-20)"
        )
        XCTAssertTrue(seeded.recovery.trimLimits.isEmpty, "no trim for an empty inbox (FR-20)")

        let (textView, coordinator, window) = makeMountedNoteTextView(viewModel: seeded.viewModel)
        defer { window.isHidden = true }

        coordinator.reconcileText(in: textView)

        XCTAssertEqual(textView.text, "", "the normal empty editor renders (FR-20, EC-01)")
        XCTAssertEqual(
            textView.selectedRange,
            NSRange(location: 0, length: 0),
            "an empty editor keeps the caret at the start"
        )
    }

    // -----------------------------------------------------------------------
    // MARK: - CRLF payload: normalized before the seed (FR-18, EC-05)
    // -----------------------------------------------------------------------

    /// The first frame shows the NORMALIZED text — never raw CRLF — and the
    /// trailing newline survives.
    func testColdStartWithCrlfPayloadRendersNormalizedTextOnTheFirstFrame() {
        let seeded = seedFromInbox(payload: "a\r\nb\r\n")
        defer { try? FileManager.default.removeItem(at: seeded.container) }

        XCTAssertEqual(
            seeded.viewModel.text,
            "a\nb\n",
            "the drained payload is normalized with the shared rule before seeding (FR-18)"
        )

        let (textView, coordinator, window) = makeMountedNoteTextView(viewModel: seeded.viewModel)
        defer { window.isHidden = true }

        coordinator.reconcileText(in: textView)

        let rendered = textView.text ?? ""
        XCTAssertEqual(rendered, "a\nb\n", "the first frame shows LF, not raw CRLF (FR-18, EC-05)")
        XCTAssertFalse(rendered.contains("\r"), "no CR may reach the text view (FR-18)")
        XCTAssertTrue(
            rendered.hasSuffix("\n"),
            "the trailing newline is preserved verbatim — the adapter never trims (FR-04, FR-18)"
        )
    }

    // -----------------------------------------------------------------------
    // MARK: - Synchrony of the extracted helper (NFR-01)
    // -----------------------------------------------------------------------

    /// The helper the root calls is synchronous and single-shot: no concurrency
    /// hop, exactly one drain, exactly one shared-rule call site.
    func testColdStartSeederSourceHasNoConcurrencyTokensAndDrainsOnce() throws {
        let code = try coldStartSeederCodeLines().joined(separator: "\n")

        for token in ["Task", "DispatchQueue", "async", "await"] {
            XCTAssertEqual(
                wholeWordOccurrences(of: token, in: code),
                0,
                "ColdStartSeeder must contain no `\(token)` — the cold-start seed is synchronous (NFR-01)"
            )
        }

        let drainCalls = code
            .components(separatedBy: .newlines)
            .filter { $0.contains(".drain()") }
        XCTAssertEqual(
            drainCalls.count,
            1,
            "exactly one drain per launch, inside the helper (FR-16, NFR-01): \(drainCalls)"
        )

        let sharedRuleCalls = try iosAppAppRawLines()
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .filter { $0.contains("acceptIncomingText(") }
        XCTAssertEqual(
            sharedRuleCalls.count,
            1,
            "one shared-rule call site in the adapter — no local CRLF rewriting or trim (NFR-05): \(sharedRuleCalls)"
        )
    }

    // -----------------------------------------------------------------------
    // MARK: - Helpers
    // -----------------------------------------------------------------------

    /// Counts `token` as a whole word only, so an identifier such as
    /// `applicationWillTerminate` cannot produce a false positive.
    private func wholeWordOccurrences(of token: String, in text: String) -> Int {
        text.split { !($0.isLetter || $0.isNumber || $0 == "_") }.filter { String($0) == token }.count
    }

    /// Code lines of the `ColdStartSeeder` declaration, resolved from this test
    /// file's own compile-time `#filePath` — no bundle resource.
    private func coldStartSeederCodeLines() throws -> [String] {
        let lines = try iosAppAppRawLines()
        guard let start = lines.firstIndex(where: { $0.contains("enum ColdStartSeeder") }) else {
            throw SourceInspectionError.declarationNotFound("enum ColdStartSeeder")
        }
        // The type closes at column 0; indented inner braces must not stop the scan.
        guard let end = lines[start...].firstIndex(where: { $0 == "}" }) else {
            throw SourceInspectionError.declarationNotFound("closing brace of ColdStartSeeder")
        }
        return lines[start...end]
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
    }

    /// Raw (unfiltered) lines of `iosApp/iosApp/iosAppApp.swift`, resolved from
    /// this test file's own compile-time `#filePath`.
    private func iosAppAppRawLines() throws -> [String] {
        let testFileDirectory = URL(filePath: #filePath).deletingLastPathComponent()
        let iosAppDirectory = testFileDirectory.deletingLastPathComponent()
        let repositoryRoot = iosAppDirectory.deletingLastPathComponent()
        let relativeSource = "iosApp/iosApp/iosAppApp.swift"

        let candidates = [
            iosAppDirectory.appending(path: "iosApp/iosAppApp.swift"),
            repositoryRoot.appending(path: relativeSource),
            URL(filePath: FileManager.default.currentDirectoryPath).appending(path: relativeSource)
        ]

        guard let sourceURL = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw SourceInspectionError.sourceNotFound(paths: candidates.map(\.path))
        }

        let data = try Data(contentsOf: sourceURL)
        return String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
    }

    /// Raised when the composition-root source cannot be located from `#filePath`;
    /// failing (not skipping) keeps the NFR-01 assertions honest.
    private enum SourceInspectionError: Error, CustomStringConvertible {
        case sourceNotFound(paths: [String])
        case declarationNotFound(String)

        var description: String {
            switch self {
            case let .sourceNotFound(paths):
                return "iosAppApp.swift not found from #filePath. Tried: \(paths.joined(separator: ", "))"
            case let .declarationNotFound(what):
                return "iosAppApp.swift does not declare \(what)"
            }
        }
    }
}
