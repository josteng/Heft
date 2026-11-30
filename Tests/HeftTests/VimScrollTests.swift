import AppKit
import HeftCore
import Testing
@testable import Heft

/// A Vim motion that carries the caret off screen has to bring the page
/// with it. A selection set in code does not scroll on its own, and the
/// restyle pass only follows the caret when the move changes what is
/// revealed, so `G` in a long note once left the page where it was.
@MainActor
@Suite("Vim motions keep the caret on screen")
struct VimScrollTests {

    @Test("G scrolls to the end of a long note and gg back to the top")
    func ggAndG() throws {
        let source = (1...400).map { "Line \($0) of a long note" }.joined(separator: "\n")
        let context = RenderContext(index: .empty, current: nil, vaultRoot: nil)
        let editor = LiveTextEditor(
            text: .constant(source), documentIdentity: "long.md", generation: 0,
            generationKeepsPosition: false, findSelection: nil, insertion: nil,
            context: context, onAttachment: { _ in nil }, onFollowLink: { _ in },
            onVimSearch: { _ in }
        )
        let coordinator = LiveTextEditor.Coordinator(editor)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        // Closed by the test, released by Swift: AppKit must not release it too.
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        let view = HeftTextKit2View(usingTextLayoutManager: true)
        view.isVerticallyResizable = true
        view.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        view.textContainer?.size = NSSize(width: 644, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.textLayoutManager?.delegate = coordinator
        view.textStorage?.delegate = coordinator
        view.delegate = coordinator
        scroll.documentView = view
        window.contentView = scroll
        view.string = source
        view.textLayoutManager?.ensureLayout(for: view.textLayoutManager!.documentRange)
        view.sizeToFit()
        view.vimEnabled = true
        view.setSelectedRange(NSRange(location: 0, length: 0))
        try #require(view.frame.height > 2 * scroll.contentView.bounds.height, "\(view.frame)")

        func press(_ character: String) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0
            ))
            view.keyDown(with: event)
        }
        func caretOnScreen() throws -> Bool {
            let caret = try #require(view.rect(forSelection: NSRange(location: view.selectedRange().location, length: 0)))
            return view.visibleRect.intersects(caret)
        }

        try press("G")
        let lastLine = (source as NSString).lineRange(for: NSRange(location: (source as NSString).length, length: 0))
        #expect(view.selectedRange().location == lastLine.location)
        #expect(try caretOnScreen(), "G left the caret off screen: \(view.visibleRect)")
        #expect(scroll.contentView.bounds.minY > 0)

        try press("g")
        try press("g")
        #expect(view.selectedRange().location == 0)
        #expect(try caretOnScreen(), "gg left the caret off screen: \(view.visibleRect)")
        #expect(scroll.contentView.bounds.minY < 50)
    }
}
