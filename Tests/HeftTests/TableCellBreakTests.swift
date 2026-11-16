import AppKit
import Foundation
import Testing
@testable import HeftCore
@testable import Heft

/// Shift-Return in a table cell is a line inside the cell, written as `<br>`
/// the way Obsidian writes it, and the editor draws and edits it as one break.
@MainActor
@Suite("Line breaks inside a table cell")
struct TableCellBreakTests {

    private static let document = """
    Above.

    | Option | Notes |
    | --- | --- |
    | One | first<br>second |

    Below.
    """

    private func editor(_ text: String = document) -> HeftTextKit2View {
        let context = RenderContext(index: .empty, current: nil, vaultRoot: nil)
        let editor = LiveTextEditor(
            text: .constant(text), documentIdentity: "probe.md", generation: 0,
            generationKeepsPosition: false, findSelection: nil, insertion: nil,
            context: context, onAttachment: { _ in nil }, onFollowLink: { _ in },
            onVimSearch: { _ in }
        )
        let coordinator = LiveTextEditor.Coordinator(editor)
        let view = HeftTextKit2View(usingTextLayoutManager: true)
        view.isVerticallyResizable = true
        view.frame = NSRect(x: 0, y: 0, width: 700, height: 900)
        view.textContainerInset = NSSize(width: 28, height: 28)
        view.textContainer?.size = NSSize(width: 644, height: CGFloat.greatestFiniteMagnitude)
        view.textLayoutManager?.delegate = coordinator
        view.delegate = coordinator
        view.string = text
        coordinator.restyle(view)
        // Kept alive with the view, as SwiftUI would.
        objc_setAssociatedObject(view, "coordinator", coordinator, .OBJC_ASSOCIATION_RETAIN)
        return view
    }

    private func caret(_ view: HeftTextKit2View, after needle: String) {
        let found = (view.string as NSString).range(of: needle)
        view.setSelectedRange(NSRange(location: NSMaxRange(found), length: 0))
    }

    @Test("Shift-Return in a cell writes <br> and leaves the table one table")
    func shiftReturnWritesBreak() {
        let view = editor()
        caret(view, after: "| One")
        #expect(view.handleTableLineBreak())
        #expect(view.string.contains("| One<br> |"))
        #expect(view.liveLayout.tables.count == 1)
        #expect(view.string.components(separatedBy: "\n").count
            == Self.document.components(separatedBy: "\n").count, "a row was added")
    }

    @Test("The Shift-Return key itself reaches it, and plain Return still moves down")
    func shiftReturnKey() throws {
        func press(_ view: HeftTextKit2View, shift: Bool) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
                timestamp: 0, windowNumber: 0, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36
            ))
            view.keyDown(with: event)
        }
        let shifted = editor()
        caret(shifted, after: "| One")
        try press(shifted, shift: true)
        #expect(shifted.string.contains("| One<br> |"))

        let plain = editor()
        caret(plain, after: "| One")
        try press(plain, shift: false)
        #expect(!plain.string.contains("<br> |"))
    }

    @Test("Ctrl-Return in a cell writes <br> too, not a raw newline")
    func controlReturn() {
        let view = editor()
        caret(view, after: "| One")
        view.insertLineBreak(nil)
        #expect(view.string.contains("| One<br> |"))
    }

    @Test("Shift-Return outside a table is left to the ordinary newline")
    func outsideTableDeclines() {
        let view = editor()
        caret(view, after: "Above")
        #expect(!view.handleTableLineBreak())
    }

    @Test("Backspace after a break takes the whole tag")
    func backspaceTakesTag() {
        let view = editor()
        caret(view, after: "first<br>")
        view.deleteBackward(nil)
        #expect(view.string.contains("| firstsecond |"))
    }

    @Test("Delete before a break takes the whole tag")
    func deleteForwardTakesTag() {
        let view = editor()
        caret(view, after: "first")
        view.deleteForward(nil)
        #expect(view.string.contains("| firstsecond |"))
    }

    @Test("The arrows cross a break in one press")
    func arrowsStepOver() {
        let view = editor()
        caret(view, after: "first")
        let before = view.selectedRange().location
        view.moveRight(nil)
        #expect(view.selectedRange().location == before + 4)
        view.moveLeft(nil)
        #expect(view.selectedRange().location == before)
    }

    @Test("A drawn cell breaks its line at the tag and keeps the file's length")
    func drawnCellBreaks() {
        let context = RenderContext(index: .empty, current: nil, vaultRoot: nil)
        for revealed in [false, true] {
            let drawn = CellText.render(
                "first<br>second", bold: false, fontSize: 15, context: context, revealed: revealed
            )
            #expect(drawn.length == 15, "offsets would drift")
            #expect(drawn.string.hasPrefix("first\n"))
            #expect(!drawn.string.contains("<br>"))
        }
    }

    @Test("Spell check leaves the tag alone")
    func spellCheckSkipsTag() {
        let text = Self.document as NSString
        let exclusions = SpellCheckScope.exclusions(
            for: LiveDecorator.decorations(in: Self.document), in: text
        )
        let tag = text.range(of: "<br>")
        #expect(SpellCheckScope.excludes(NSRange(location: tag.location + 1, length: 2), in: exclusions))
    }

    @Test("Only real <br> tags count")
    func tagShapes() {
        for tag in ["<br>", "<br/>", "<BR />"] { #expect(CellBreak.isTag(tag), "\(tag)") }
        for other in ["<b>", "<brx>", "<br>x"] { #expect(!CellBreak.isTag(other), "\(other)") }
    }
}
