import XCTest
import SwiftUI
import UIKit
@testable import iosApp
import shared

private final class StubSettingsRepository: SettingsRepository {
    var storedSettings = AppSettings(colorScheme: AppColorScheme.follow, fontSizeIndex: 8)

    func load() -> AppSettings { storedSettings }
    func save(settings: AppSettings) { storedSettings = settings }
}

private final class NoopRecoveryRepository: RecoveryRepository {
    func save(text: String) -> String { "" }
    func trim(keep: Int32) {}
    func list() -> [RecoveryNote] { [] }
    func read(path: String) -> String? { nil }
    func delete(path: String) {}
    func deleteAll() {}
}

@MainActor
private final class TestSafeAreaWindow: UIWindow {
    var safeAreaTop: CGFloat

    init(safeAreaTop: CGFloat) {
        self.safeAreaTop = safeAreaTop
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override var safeAreaInsets: UIEdgeInsets {
        UIEdgeInsets(top: safeAreaTop, left: 0, bottom: 0, right: 0)
    }
}

@MainActor
final class NoteEditorInsetTests: XCTestCase {
    func testRestoringShortNoteResetsScrolledLongNoteWithoutOpeningKeyboard() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = makeScrolledEditor(in: window)
        let model = NoteViewModel(settings: StubSettingsRepository())
        let coordinator = NoteEditor.Coordinator(viewModel: model)

        model.populate("Restored note")
        coordinator.reconcileText(in: view)
        view.layoutIfNeeded()

        XCTAssertEqual(view.text, "Restored note")
        XCTAssertEqual(view.selectedRange, NSRange(location: 0, length: 0))
        XCTAssertEqual(view.contentOffset.y, -view.adjustedContentInset.top, accuracy: 0.5)
        XCTAssertFalse(view.isFirstResponder)
    }

    func testRestoringIdenticalTextStillRevealsBeginning() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = makeScrolledEditor(in: window)
        let model = NoteViewModel(settings: StubSettingsRepository())
        let coordinator = NoteEditor.Coordinator(viewModel: model)
        model.updateText(view.text)
        coordinator.reconcileText(in: view)
        XCTAssertGreaterThan(view.contentOffset.y, 0)

        model.populate(view.text)
        coordinator.reconcileText(in: view)
        view.layoutIfNeeded()

        XCTAssertEqual(view.selectedRange, NSRange(location: 0, length: 0))
        XCTAssertEqual(view.contentOffset.y, -view.adjustedContentInset.top, accuracy: 0.5)
    }

    /// The menu-dismissal case: the restore reset runs while the adjusted inset is still zero,
    /// so the one-shot anchor is the raw view top. When the safe area / navigation bar settles,
    /// the parked viewport must follow the new anchor — otherwise the first line stays clipped
    /// above the screen until the keyboard makes UIKit re-scroll the caret.
    func testRestoreReanchorsWhenTheInsetSettlesAfterTheReset() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = NoteEditor.NoteTextView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.addSubview(view)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset.top = 0
        view.text = String(repeating: "A line of the previous note\n", count: 150)
        view.setContentOffset(CGPoint(x: 0, y: 400), animated: false)
        view.layoutIfNeeded()

        let model = NoteViewModel(settings: StubSettingsRepository())
        let coordinator = NoteEditor.Coordinator(viewModel: model)
        model.populate("Restored note")
        coordinator.reconcileText(in: view)
        view.layoutIfNeeded()
        XCTAssertEqual(view.contentOffset.y, 0, accuracy: 0.5)

        view.contentInset.top = 103
        view.setNeedsLayout()
        view.layoutIfNeeded()

        XCTAssertEqual(view.contentOffset.y, -103, accuracy: 0.5)
        XCTAssertFalse(view.isFirstResponder)
    }

    /// UIKit's text-assignment relayout can park the offset at the raw view top *after* the
    /// reset already ran; the tracked anchor pulls it back instead of leaving the first line
    /// above the screen.
    func testOffsetDriftAfterRestoreIsPulledBackToTheTopAnchor() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = NoteEditor.NoteTextView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.addSubview(view)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset.top = 103
        view.text = String(repeating: "A line of the restored note\n", count: 150)

        let model = NoteViewModel(settings: StubSettingsRepository())
        let coordinator = NoteEditor.Coordinator(viewModel: model)
        model.populate(view.text)
        coordinator.reconcileText(in: view)
        view.layoutIfNeeded()
        XCTAssertEqual(view.contentOffset.y, -103, accuracy: 0.5)

        view.setContentOffset(.zero, animated: false)
        view.setNeedsLayout()
        view.layoutIfNeeded()

        XCTAssertEqual(view.contentOffset.y, -103, accuracy: 0.5)
    }

    /// ...but the anchor is only authoritative while the viewport is untouched: a user drag
    /// ends the tracking, so later geometry changes leave the user's position alone.
    func testUserDragAfterRestoreEndsTheAnchorTracking() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = NoteEditor.NoteTextView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.addSubview(view)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset.top = 103
        view.text = String(repeating: "A line of the restored note\n", count: 150)

        let model = NoteViewModel(settings: StubSettingsRepository())
        let coordinator = NoteEditor.Coordinator(viewModel: model)
        model.populate(view.text)
        coordinator.reconcileText(in: view)
        view.layoutIfNeeded()
        XCTAssertEqual(view.contentOffset.y, -103, accuracy: 0.5)

        coordinator.scrollViewWillBeginDragging(view)
        view.setContentOffset(CGPoint(x: 0, y: 120), animated: false)
        view.setNeedsLayout()
        view.layoutIfNeeded()

        view.contentInset.top = 130
        view.setNeedsLayout()
        view.layoutIfNeeded()

        XCTAssertEqual(view.contentOffset.y, 120, accuracy: 0.5)
    }

    func testEditingAfterRestoreDoesNotResetSelectionOrScrollAgain() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = makeScrolledEditor(in: window)
        let model = NoteViewModel(settings: StubSettingsRepository())
        let coordinator = NoteEditor.Coordinator(viewModel: model)
        model.populate(view.text)
        coordinator.reconcileText(in: view)
        view.layoutIfNeeded()
        // The user scrolls away from the restored position (a drag, as UIKit would report).
        coordinator.scrollViewWillBeginDragging(view)
        view.selectedRange = NSRange(location: 100, length: 0)
        view.setContentOffset(CGPoint(x: 0, y: 200), animated: false)
        view.layoutIfNeeded()
        let offset = view.contentOffset
        let selection = view.selectedRange

        model.updateText(view.text)
        coordinator.reconcileText(in: view)
        view.setNeedsLayout()
        view.layoutIfNeeded()

        XCTAssertEqual(view.contentOffset, offset)
        XCTAssertEqual(view.selectedRange, selection)
    }

    func testDetachedRestoreUsesInsetsFromFirstAttachedLayout() {
        let view = NoteEditor.NoteTextView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let model = NoteViewModel(settings: StubSettingsRepository())
        let coordinator = NoteEditor.Coordinator(viewModel: model)
        model.populate("Restored before attachment")
        coordinator.reconcileText(in: view)
        view.layoutIfNeeded()
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        window.addSubview(view)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset.top = 103
        view.layoutIfNeeded()

        XCTAssertEqual(view.contentOffset.y, -103, accuracy: 0.5)
        XCTAssertFalse(view.isFirstResponder)
    }

    private func makeScrolledEditor(in window: UIWindow) -> NoteEditor.NoteTextView {
        let view = NoteEditor.NoteTextView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.addSubview(view)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset.top = 103
        view.text = String(repeating: "A line of the previous note\n", count: 150)
        view.selectedRange = NSRange(location: (view.text as NSString).length, length: 0)
        view.layoutIfNeeded()
        view.setContentOffset(CGPoint(x: 0, y: 400), animated: false)
        return view
    }

    func testNativeNavigationSafeAreaIsNotAddedToTextPadding() {
        let view = NoteEditor.NoteTextView()
        let safeAreaTops: [CGFloat] = [0, 20, 47, 59]
        for safeAreaTop in safeAreaTops {
            let window = TestSafeAreaWindow(safeAreaTop: safeAreaTop)
            window.addSubview(view)
            view.textContainerInset = UIEdgeInsets(top: 99, left: 1, bottom: 1, right: 1)
            view.reconcileTopInset()
            XCTAssertEqual(view.textContainerInset.top, 0)
            XCTAssertEqual(view.textContainerInset.left, ChromeMetrics.chromeHorizontalInset)
            XCTAssertEqual(view.textContainerInset.right, ChromeMetrics.chromeHorizontalInset)
            XCTAssertEqual(view.contentInsetAdjustmentBehavior, .automatic)
            view.removeFromSuperview()
        }
    }

    func testDetachedViewKeepsLastAppliedInsets() {
        let view = NoteEditor.NoteTextView()
        let applied = UIEdgeInsets(top: 3, left: 16, bottom: 5, right: 16)
        view.textContainerInset = applied
        view.reconcileTopInset()
        XCTAssertEqual(view.textContainerInset, applied)
    }

    func testAttachmentAppliesContentPaddingAndDetachmentPreservesIt() {
        let view = NoteEditor.NoteTextView()
        view.textContainerInset.top = 99
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        window.addSubview(view)
        XCTAssertEqual(view.textContainerInset.top, 0)
        let applied = view.textContainerInset
        view.removeFromSuperview()
        view.reconcileTopInset()
        XCTAssertEqual(view.textContainerInset, applied)
    }

    func testConvergedTopDoesNotRewriteInsets() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = NoteEditor.NoteTextView()
        window.addSubview(view)
        let applied = UIEdgeInsets(top: 0, left: 99, bottom: 99, right: 99)
        view.textContainerInset = applied
        view.reconcileTopInset()
        XCTAssertEqual(view.textContainerInset, applied)
    }

    func testReconciliationPreservesTextSelectionAndTypingAttributes() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = NoteEditor.NoteTextView()
        window.addSubview(view)
        view.text = "mid-edit content"
        view.selectedRange = NSRange(location: 4, length: 7)
        view.typingAttributes = [.font: UIFont.monospacedSystemFont(ofSize: 21, weight: .regular)]
        view.textContainerInset.top = 99
        let text = view.text
        let selection = view.selectedRange
        let typing = view.typingAttributes as NSDictionary

        NoteEditor.reconcileInset(of: view)

        XCTAssertEqual(view.textContainerInset.top, 0)
        XCTAssertEqual(view.text, text)
        XCTAssertEqual(view.selectedRange, selection)
        XCTAssertEqual(view.typingAttributes as NSDictionary, typing)
    }

    func testSafeAreaChangeDoesNotMoveTextContainerPadding() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = NoteEditor.NoteTextView()
        window.addSubview(view)
        view.text = "rotation keeps my text"
        view.selectedRange = NSRange(location: 9, length: 4)
        let applied = view.textContainerInset
        let selection = view.selectedRange
        window.safeAreaTop = 0
        view.safeAreaInsetsDidChange()
        XCTAssertEqual(view.textContainerInset, applied)
        XCTAssertEqual(view.text, "rotation keeps my text")
        XCTAssertEqual(view.selectedRange, selection)
    }

    func testReconciliationLeavesOtherTextViewsUntouched() {
        let view = UITextView()
        let applied = view.textContainerInset
        NoteEditor.reconcileInset(of: view)
        XCTAssertEqual(view.textContainerInset, applied)
    }

    func testPasteWhileIdleRevealsFullContentFromRestingTop() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = NoteEditor.NoteTextView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.addSubview(view)
        let model = NoteViewModel(settings: StubSettingsRepository())
        let coordinator = NoteEditor.Coordinator(viewModel: model)
        coordinator.textView = view
        view.delegate = coordinator

        UIPasteboard.general.string = "First pasted line\nSecond pasted line"
        coordinator.pasteAtCaret()
        view.layoutIfNeeded()

        XCTAssertEqual(view.text, "First pasted line\nSecond pasted line")
        XCTAssertEqual(
            view.selectedRange,
            NSRange(location: (view.text as NSString).length, length: 0)
        )
        XCTAssertEqual(view.contentOffset.y, -view.adjustedContentInset.top, accuracy: 0.5)
        XCTAssertFalse(view.isFirstResponder)
    }

    func testIdleOffsetAboveRestingRangeClampsBack() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = makeScrolledEditor(in: window)
        XCTAssertEqual(view.contentOffset.y, 400, accuracy: 0.5)
        let coordinator = NoteEditor.Coordinator(viewModel: NoteViewModel(settings: StubSettingsRepository()))
        view.delegate = coordinator

        view.setContentOffset(CGPoint(x: 0, y: -500), animated: false)

        XCTAssertEqual(view.contentOffset.y, -103, accuracy: 0.5)
        XCTAssertFalse(view.isFirstResponder)
    }

    func testEditingSessionOffsetIsNeverClamped() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = NoteEditor.NoteTextView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.addSubview(view)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset.top = 103
        view.text = String(repeating: "Line\n", count: 5)
        view.layoutIfNeeded()
        view.becomeFirstResponder()

        view.setContentOffset(CGPoint(x: 0, y: -500), animated: false)
        view.clampIdleOffset()

        XCTAssertEqual(view.contentOffset.y, -500, accuracy: 0.5)
    }

    /// The off-screen text case: the offset is out of range and no scroll callback follows
    /// (no delegate here), so only the layout pass can bring the text back.
    func testIdleLayoutClampsAnOffsetLeftBelowTheContent() {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = makeScrolledEditor(in: window)
        view.setContentOffset(CGPoint(x: 0, y: view.contentSize.height), animated: false)

        view.setNeedsLayout()
        view.layoutIfNeeded()

        let range = NoteEditor.NoteTextView.restingRange(
            contentSize: view.contentSize,
            boundsHeight: view.bounds.height,
            adjustedInset: view.adjustedContentInset
        )
        XCTAssertLessThanOrEqual(view.contentOffset.y, range.upperBound + 0.5)
        XCTAssertGreaterThanOrEqual(view.contentOffset.y, range.lowerBound - 0.5)
        XCTAssertFalse(view.isFirstResponder)
    }

    func testLongWrappedPasteWhileIdleLeavesTheCaretVisible() throws {
        let window = TestSafeAreaWindow(safeAreaTop: 59)
        let view = NoteEditor.NoteTextView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.addSubview(view)
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset.top = 103
        let coordinator = NoteEditor.Coordinator(viewModel: NoteViewModel(settings: StubSettingsRepository()))
        coordinator.textView = view
        view.delegate = coordinator
        view.layoutIfNeeded()

        UIPasteboard.general.string = String(
            repeating: "A long pasted paragraph that wraps across several lines. ",
            count: 100
        )
        coordinator.pasteAtCaret()
        view.layoutIfNeeded()

        let caretPosition = try XCTUnwrap(
            view.position(from: view.beginningOfDocument, offset: view.selectedRange.location)
        )
        XCTAssertTrue(view.bounds.intersects(view.caretRect(for: caretPosition)))
        XCTAssertFalse(view.isFirstResponder)
    }

    // MARK: Caret against the bottom toolbar, in the real ContentView hierarchy

    func testPasteWithPillToolbarLeavesTheCaretAboveIt() throws {
        try assertPasteLeavesCaretAboveToolbar(keyboardLayout: false)
    }

    /// The keyboard-up toolbar is taller and sits above the safe area. The notification
    /// switches the toolbar layout without depending on the simulator's software keyboard.
    func testPasteWithKeyboardToolbarLeavesTheCaretAboveIt() throws {
        try assertPasteLeavesCaretAboveToolbar(keyboardLayout: true)
    }

    private func assertPasteLeavesCaretAboveToolbar(
        keyboardLayout: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let model = NoteViewModel(settings: StubSettingsRepository())
        let recovery = NoopRecoveryRepository()
        let lifecycle = LifecycleSaveCoordinator(
            recovery: recovery,
            textProvider: { model.text },
            resetNote: { model.populate($0) }
        )
        let drainer = ShareInboxDrainer(
            inbox: ShareInbox(containerURL: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)),
            normalize: { $0 },
            saveCurrentBuffer: { true },
            populate: { _ in }
        )
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ContentView(
            viewModel: model, recovery: recovery, lifecycle: lifecycle, drainer: drainer
        ))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        settle(window)

        if keyboardLayout {
            NotificationCenter.default.post(
                name: UIResponder.keyboardWillShowNotification, object: nil
            )
            settle(window)
        }

        let view = try XCTUnwrap(findEditor(in: window))
        let coordinator = try XCTUnwrap(view.delegate as? NoteEditor.Coordinator)
        UIPasteboard.general.string = (1...100).map { "Line \($0)" }.joined(separator: "\n")
        coordinator.pasteAtCaret()
        settle(window)

        let safeBottom = window.safeAreaInsets.bottom
        let toolbarTop = keyboardLayout
            ? window.bounds.maxY - safeBottom
                - ChromeMetrics.keyboardToolbarGap - ChromeMetrics.keyboardToolbarHeight
            : window.bounds.maxY - safeBottom
                + min(safeBottom, ChromeMetrics.toolbarBottomOverhang) - ChromeMetrics.pillHeight
        let caret = view.convert(view.caretRect(for: view.endOfDocument), to: window)
        let geometry = "caret \(caret), toolbar top \(toolbarTop), "
            + "editor \(view.convert(view.bounds, to: window)), "
            + "adjusted inset \(view.adjustedContentInset), safe area \(window.safeAreaInsets), "
            + "content size \(view.contentSize), offset \(view.contentOffset)"

        XCTAssertGreaterThan(view.contentSize.height, view.bounds.height, geometry, file: file, line: line)
        XCTAssertGreaterThanOrEqual(caret.minY, window.safeAreaInsets.top, geometry, file: file, line: line)
        XCTAssertLessThanOrEqual(caret.maxY, toolbarTop + 0.5, geometry, file: file, line: line)
    }

    // MARK: Cold-start paste (launch reset, editor never focused)
    //
    // Device report: a paste ends under the bottom toolbar until the keyboard has been
    // opened once. Each content shape runs cold and after one focus, so the logs show
    // what the first focus changes.

    func testColdPasteOfManyLines() throws { try assertLaunchPaste(manyLines, focusFirst: false) }
    func testWarmPasteOfManyLines() throws { try assertLaunchPaste(manyLines, focusFirst: true) }
    func testColdPasteOfWrappedParagraphs() throws { try assertLaunchPaste(wrappedParagraphs, focusFirst: false) }
    func testWarmPasteOfWrappedParagraphs() throws { try assertLaunchPaste(wrappedParagraphs, focusFirst: true) }
    func testColdPasteSlightlyTallerThanTheScreen() throws { try assertLaunchPaste(justOverflowing, focusFirst: false) }
    func testWarmPasteSlightlyTallerThanTheScreen() throws { try assertLaunchPaste(justOverflowing, focusFirst: true) }

    private var manyLines: String {
        (1...100).map { "Line \($0)" }.joined(separator: "\n")
    }

    private var wrappedParagraphs: String {
        let sentence = "A long pasted paragraph that wraps across several lines. "
        return (1...30).map { "\($0). " + String(repeating: sentence, count: 4) }.joined(separator: "\n\n")
    }

    private var justOverflowing: String {
        (1...34).map { "Line \($0)" }.joined(separator: "\n")
    }

    private func assertLaunchPaste(
        _ paste: String,
        focusFirst: Bool,
        name: String = #function,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let model = NoteViewModel(settings: StubSettingsRepository())
        let recovery = NoopRecoveryRepository()
        let lifecycle = LifecycleSaveCoordinator(
            recovery: recovery,
            textProvider: { model.text },
            resetNote: { model.populate($0) }
        )
        let drainer = ShareInboxDrainer(
            inbox: ShareInbox(containerURL: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)),
            normalize: { $0 },
            saveCurrentBuffer: { true },
            populate: { _ in }
        )
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ContentView(
            viewModel: model, recovery: recovery, lifecycle: lifecycle, drainer: drainer
        ))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        settle(window)

        // A hosted view never gets the scene-phase change that a real launch delivers.
        ContentView.dispatchScenePhase(.active, to: lifecycle, drainer: drainer)
        settle(window)

        let view = try XCTUnwrap(findEditor(in: window))
        let coordinator = try XCTUnwrap(view.delegate as? NoteEditor.Coordinator)
        if focusFirst {
            XCTAssertTrue(view.becomeFirstResponder(), file: file, line: line)
            settle(window)
            view.resignFirstResponder()
            settle(window)
        }

        let safeBottom = window.safeAreaInsets.bottom
        let toolbarTop = window.bounds.maxY - safeBottom
            + min(safeBottom, ChromeMetrics.toolbarBottomOverhang) - ChromeMetrics.pillHeight
        func caret() -> CGRect {
            view.convert(view.caretRect(for: view.endOfDocument), to: window)
        }
        func geometry(_ stage: String) -> String {
            "COLDPASTE \(name) \(stage): caret \(caret()), toolbar top \(toolbarTop), "
                + "offset \(view.contentOffset.y), content height \(view.contentSize.height), "
                + "bounds height \(view.bounds.height), content inset \(view.contentInset), "
                + "adjusted inset \(view.adjustedContentInset), safe area \(window.safeAreaInsets)"
        }
        print(geometry("before paste"))
        // The safe area must be reserved before the first focus, on the still empty editor.
        XCTAssertGreaterThanOrEqual(view.adjustedContentInset.top, window.safeAreaInsets.top,
                                    geometry("before paste"), file: file, line: line)
        XCTAssertEqual(view.adjustedContentInset.bottom, safeBottom + view.contentInset.bottom,
                       accuracy: 0.5, geometry("before paste"), file: file, line: line)

        UIPasteboard.general.string = paste
        coordinator.pasteAtCaret()
        settle(window)

        let afterPaste = geometry("after paste")
        print(afterPaste)
        XCTAssertLessThanOrEqual(caret().maxY, toolbarTop + 1, afterPaste, file: file, line: line)

        // Separates "the automatic scroll fell short" from "no room is reserved".
        let range = NoteEditor.NoteTextView.restingRange(
            contentSize: view.contentSize,
            boundsHeight: view.bounds.height,
            adjustedInset: view.adjustedContentInset
        )
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: range.upperBound), animated: false)
        settle(window)

        let atBottom = geometry("scrolled to bottom")
        print(atBottom)
        XCTAssertLessThanOrEqual(caret().maxY, toolbarTop + 1, atBottom, file: file, line: line)
    }

    /// Typed and pasted text must follow the appearance: black on the dark background otherwise.
    func testTypedAndPastedTextUsesTheLabelColor() throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NoteEditor(
            viewModel: NoteViewModel(settings: StubSettingsRepository())
        ))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        settle(window)

        let view = try XCTUnwrap(findEditor(in: window))
        let coordinator = try XCTUnwrap(view.delegate as? NoteEditor.Coordinator)
        view.insertText("typed ")
        UIPasteboard.general.string = "pasted"
        coordinator.pasteAtCaret()

        XCTAssertEqual(view.typingAttributes[.foregroundColor] as? UIColor, UIColor.label)
        for location in 0..<view.textStorage.length {
            let color = view.textStorage.attribute(
                .foregroundColor, at: location, effectiveRange: nil
            ) as? UIColor
            XCTAssertEqual(color, UIColor.label, "character \(location)")
        }
    }

    private func settle(_ window: UIWindow) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        window.layoutIfNeeded()
    }

    private func findEditor(in view: UIView) -> NoteEditor.NoteTextView? {
        if let editor = view as? NoteEditor.NoteTextView { return editor }
        return view.subviews.lazy.compactMap { self.findEditor(in: $0) }.first
    }

    func testRestingRangeCollapsesShortContentToTopAnchor() {
        let range = NoteEditor.NoteTextView.restingRange(
            contentSize: CGSize(width: 390, height: 200),
            boundsHeight: 600,
            adjustedInset: UIEdgeInsets(top: 103, left: 0, bottom: 0, right: 0)
        )
        XCTAssertEqual(range.lowerBound, -103, accuracy: 0.5)
        XCTAssertEqual(range.upperBound, -103, accuracy: 0.5)
    }

    func testRestingRangeCoversScrolledTallContent() {
        let range = NoteEditor.NoteTextView.restingRange(
            contentSize: CGSize(width: 390, height: 2000),
            boundsHeight: 600,
            adjustedInset: UIEdgeInsets(top: 103, left: 0, bottom: 14, right: 0)
        )
        XCTAssertEqual(range.lowerBound, -103, accuracy: 0.5)
        XCTAssertEqual(range.upperBound, 1414, accuracy: 0.5)
    }
}
