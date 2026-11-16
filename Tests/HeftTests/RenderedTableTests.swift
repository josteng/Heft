import AppKit
import HeftCore
import SwiftUI
import Testing
@testable import Heft

/// A table in the rendered view (presentation, preview, embeds) fits its
/// columns to the width it is given, as the live surface does, instead of
/// scrolling sideways off the edge of a slide.
@MainActor
@Suite("Tables in the rendered view")
struct RenderedTableTests {

    private let note = """
        | Review | Proposal |
        | --- | --- |
        | A reviewer comment long enough that it has to wrap onto several lines whenever the slide is narrower than the sentence. | Short |
        """

    private func height(at width: CGFloat) throws -> CGFloat {
        let view = MarkdownView(
            blocks: MarkdownModel.parse(note).blocks,
            context: RenderContext(index: .empty, current: nil, vaultRoot: nil)
        )
        .frame(width: width)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return try #require(renderer.nsImage).size.height
    }

    @Test("A long cell wraps in a narrow column rather than running off the side")
    func longCellWraps() throws {
        #expect(try height(at: 320) > height(at: 2400) * 1.5)
    }

    @Test("Columns that do not fit are scaled to the width, keeping a floor")
    func columnsFit() {
        let widths = TableColumnFit.fit([900, 40], into: 500)
        #expect(widths.reduce(0, +) <= 500.5)
        // Plain proportional scaling would leave it about 21 wide.
        #expect(widths[1] > 35, "the narrow column was squeezed with the wide one")
        #expect(TableColumnFit.fit([100, 40], into: 500) == [100, 40])
    }

    @Test("<br> in a cell is a line break, not text")
    func breakTag() {
        for tag in ["<br>", "<br/>", "<BR />"] {
            guard case .table(_, let rows, _)? = MarkdownModel.parse(
                "| a |\n| --- |\n| one\(tag)two |"
            ).blocks.first else {
                Issue.record("no table for \(tag)")
                continue
            }
            let cell = rows[0][0].map { "\($0)" }
            #expect(cell == ["\(MDInline.text("one"))", "\(MDInline.lineBreak)", "\(MDInline.text("two"))"], "\(tag)")
        }
    }
}
