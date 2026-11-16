#if os(macOS)
import AppKit
#else
import UIKit
#endif
import HeftCore

/// Where a styling pass sends the attributes it produces.
///
/// An incremental restyle has to run every decoration through the styler,
/// because the `LiveLayout` it builds describes widgets for the whole document
/// and TextKit can ask for any fragment at any time. What it must *not* do is
/// write outside the ranges that actually changed: setting an attribute — even
/// to the value already there — throws away the layout for that range, and
/// re-laying out the whole note is precisely the per-keystroke cost being
/// removed. So the passes are written once, against this, and the decorations
/// whose styling is already correct simply drop what they produce.
///
/// Reads go straight through: outside the dirty ranges the storage still holds
/// the previous pass's attributes, which are by definition the right ones.
final class StyleSink {
    let storage: NSTextStorage
    var writes = true

    init(_ storage: NSTextStorage) { self.storage = storage }

    var length: Int { storage.length }

    func attribute(
        _ name: NSAttributedString.Key, at location: Int, effectiveRange: NSRangePointer?
    ) -> Any? {
        storage.attribute(name, at: location, effectiveRange: effectiveRange)
    }

    func enumerateAttribute(
        _ name: NSAttributedString.Key, in range: NSRange,
        using block: (Any?, NSRange, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {
        storage.enumerateAttribute(name, in: range, using: block)
    }

    func addAttribute(_ name: NSAttributedString.Key, value: Any, range: NSRange) {
        guard writes else { return }
        storage.addAttribute(name, value: value, range: range)
    }

    func addAttributes(_ attributes: [NSAttributedString.Key: Any], range: NSRange) {
        guard writes else { return }
        storage.addAttributes(attributes, range: range)
    }
}

/// Turns `LiveDecorator` output into text attributes, plus a `LiveLayout`
/// describing what the layout fragments must draw.
///
/// Markup is hidden by *collapsing* it: the characters stay in the storage and
/// keep their place in every offset, but get a hairline font and clear colour
/// so they take no visible width. Nothing is deleted, so the buffer always
/// equals the file, and copying across hidden markup yields real source.
///
/// Constructs with no attribute equivalent (tables, formulae, images, bullets)
/// are collapsed the same way and then painted by `HeftLayoutFragment`.
enum LiveStyler {

    /// Rendered size for a heading of `level`, matching the reading renderer.
    static func headingSize(_ level: Int) -> CGFloat {
        let sizes: [CGFloat] = [28, 22, 18, 16, 15, 14]
        return sizes[min(max(level, 1), 6) - 1]
    }

    /// Leading edge of the text inside a quote or callout at `depth`.
    static func quoteIndent(depth: Int, callout: Bool) -> CGFloat {
        (callout ? 36 : 22) + CGFloat(max(0, depth - 1)) * 18
    }

    /// Leading edge of the text in a list item at `depth`. The marker is
    /// collapsed, so both the first and the wrapped lines start here and the
    /// glyph is drawn in the gutter to the left.
    static func listIndent(depth: Int) -> CGFloat { 26 + CGFloat(depth) * 22 }

    /// - Parameters:
    ///   - decorations: the parse of `storage`'s text, when the caller already
    ///     has it. It needs one to work out `dirty`, and parsing twice per
    ///     keystroke is exactly the sort of waste this scoping exists to remove.
    ///   - dirty: the only ranges this pass may write to, or nil for the whole
    ///     document. Every decoration is either wholly inside one of them or
    ///     wholly outside all of them — `RestyleScope` guarantees it — so the
    ///     ranges can be reset to base attributes and rebuilt from scratch,
    ///     while everything else keeps the attributes, and the layout, it has.
    ///
    ///     The returned `LiveLayout` still describes the *whole* document
    ///     either way: a layout fragment can be rebuilt by TextKit at any
    ///     moment, anywhere, and it asks this for the widgets to draw.
    @discardableResult
    static func apply(
        to storage: NSTextStorage,
        reveal: Reveal,
        context: RenderContext,
        baseFont: NSFont = Theme.liveFont,
        drawsWidgets: Bool = true,
        contentWidth: CGFloat = Theme.contentMaxWidth,
        decorations precomputed: [MarkdownDecoration]? = nil,
        incremental: Incremental? = nil
    ) -> LiveLayout {
        let source = storage.string
        let text = source as NSString
        let full = NSRange(location: 0, length: storage.length)

        let body = bodyParagraphStyle()
        let decorations = precomputed ?? LiveDecorator.decorations(in: source)
        let scope = (incremental?.dirty ?? [full]).compactMap { range -> NSRange? in
            let clamped = NSIntersectionRange(range, full)
            return clamped.length > 0 ? clamped : nil
        }
        /// Whether this pass has anything to do for a decoration at all. The
        /// ones it says no to are the ones whose styling is already in the
        /// storage and whose widgets are carried over below.
        func writes(_ range: NSRange) -> Bool {
            guard incremental != nil else { return true }
            return scope.contains { NSIntersectionRange($0, range).length > 0 }
        }

        let sink = StyleSink(storage)
        storage.beginEditing()
        defer { storage.endEditing() }

        for range in scope {
            storage.setAttributes([
                .font: baseFont,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: body,
            ], range: range)
            styleEmptyBodyLines(in: storage, text: text, within: range)
        }

        // Widgets on paragraphs this pass is not touching are exactly the ones
        // it drew last time, moved along by however much the edit displaced
        // them. Re-deriving them instead would mean measuring every table and
        // typesetting every formula in the note on each keystroke.
        var layout = incremental.map {
            carryOver($0.previous, edit: $0.edit, dirty: scope)
        } ?? LiveLayout()
        layout.palette = context.palette

        // The caret has to be able to re-enter a span it just left, so the
        // ranges that reveal on the caret alone are reported back to the
        // editor: it compares them on every selection change to decide whether
        // a restyle is needed at all.
        layout.revealableSpans = decorations
            .filter { !Reveal.revealsWithItsLine($0.style) }
            .map { $0.revealRange ?? $0.range }
        // A property's key counts as well: crossing from it to the value stays
        // on the line, and the shaded cell moves with the caret.
        layout.revealableSpans += decorations.compactMap { decoration -> NSRange? in
            guard case .propertyLine(let line) = decoration.style,
                  case let .entry(key, colon, _) = line.kind, colon.length > 0
            else { return nil }
            return NSRange(location: decoration.range.location + key.location, length: colon.location - key.location)
        }
        // A table's cells count too. Moving from one column to the next stays
        // on the same line, so the line test alone would miss it and the caret
        // would keep drawing itself into the cell it had left.
        layout.revealableSpans += decorations.flatMap { decoration -> [NSRange] in
            guard case .table(let table) = decoration.style else { return [] }
            return table.cellRanges.flatMap { $0 }.map {
                NSRange(location: $0.location + decoration.range.location, length: $0.length)
            }
        }

        // A selection over several lines is a selection, not a row being
        // edited: the properties it crosses get no outline.
        let selection = reveal.selection
        let selectsLines = selection.location != NSNotFound && selection.length > 0
            && NSMaxRange(selection) <= text.length
            && text.substring(with: selection).contains("\n")
        for decoration in decorations where writes(decoration.range) {
            sink.writes = true
            var focusInKey = false
            if case .cell(_, let column) = reveal.state(of: decoration) { focusInKey = column == 0 }
            style(
                decoration, in: sink, base: baseFont, body: body,
                context: context, layout: &layout, drawsWidgets: drawsWidgets,
                revealed: reveal.reveals(decoration), contentWidth: contentWidth,
                selectsLines: selectsLines, focusInKey: focusInKey
            )
        }

        // Second pass so collapsing always wins over the styling above.
        for decoration in decorations {
            guard !reveal.reveals(decoration), writes(decoration.range) else { continue }
            // Shown as text, the frontmatter hides nothing.
            if context.propertiesAsText, case .propertyLine = decoration.style { continue }
            sink.writes = true
            for range in decoration.syntax where range.length > 0 && NSMaxRange(range) <= storage.length {
                collapse(range, in: sink)
            }
        }

        // A blank line outside a block construct is plain body, whatever the
        // paragraph above it happens to be. Run *after* the decorations, and
        // not only inside the base pass above, because a heading's styling
        // reaches the line under it whenever an edit leaves that line out of
        // the restyle scope: pressing Return at the end of a heading left the
        // new line carrying the heading's font and spacing, and a caret
        // standing on a line styled as a heading is drawn the height of one.
        // The caret's own line as well as the scope. An edit can leave the
        // line it just made outside the dirty range, and that is exactly the
        // line a wrong caret is standing on.
        var plainable = scope
        if reveal.line.location != NSNotFound, NSMaxRange(reveal.line) <= text.length {
            plainable.append(reveal.line)
        }
        for range in plainable {
            plainBlankLines(
                in: storage, text: text, within: range, blocks: layout.blocks, base: baseFont
            )
        }

        guard drawsWidgets else { return layout }

        // Third pass: constructs the editor draws instead of showing. They are
        // hidden whole, not just at their markers, so this cannot run until
        // every attribute above is settled.
        for decoration in decorations where writes(decoration.range) {
            guard !reveal.reveals(decoration) else { continue }
            sink.writes = true
            widget(
                decoration, in: sink, text: text, base: baseFont,
                context: context, layout: &layout, contentWidth: contentWidth,
                state: reveal.state(of: decoration)
            )
        }

        return layout
    }

    /// What one incremental pass needs to know about the one before it.
    struct Incremental {
        /// The only ranges the pass may write to.
        let dirty: [NSRange]
        /// How the text moved, so carried-over widgets move with it.
        let edit: SourceEdit
        /// The widgets the previous pass produced.
        let previous: LiveLayout
    }

    /// The previous pass's widgets, shifted by the edit and stripped of
    /// anything sitting on a paragraph this pass is about to rebuild.
    ///
    /// Keys and the locations inside the entries are absolute document
    /// offsets, so both move. Anything landing inside the edit itself is on a
    /// changed line and therefore dropped: `RestyleScope` guarantees a
    /// decoration is wholly inside the dirty ranges or wholly outside them, so
    /// no widget can be half carried and half rebuilt.
    private static func carryOver(
        _ previous: LiveLayout, edit: SourceEdit, dirty: [NSRange]
    ) -> LiveLayout {
        func moved(_ location: Int) -> Int { edit.mapStart(location) }
        func rebuilt(_ location: Int) -> Bool {
            dirty.contains { NSLocationInRange(location, $0) }
        }

        var layout = LiveLayout()
        for (start, widget) in previous.blocks {
            let start = moved(start)
            guard !rebuilt(start) else { continue }
            // A grid knows where it is in the document, and an edit above it
            // moves it. Carrying that over unchanged would leave clicks and
            // carets in a table below an edit resolving against stale offsets.
            if case .table(var grid) = widget {
                grid.documentStart = start
                layout.blocks[start] = .table(grid)
                continue
            }
            layout.blocks[start] = widget
        }
        for (start, items) in previous.inlineMath {
            let start = moved(start)
            guard !rebuilt(start) else { continue }
            layout.inlineMath[start] = items.map { (moved($0.location), $0.image) }
        }
        for (start, tags) in previous.inlineTags {
            let start = moved(start)
            guard !rebuilt(start) else { continue }
            layout.inlineTags[start] = tags.map {
                (
                    NSRange(location: moved($0.range.location), length: $0.range.length),
                    $0.color, $0.font, $0.ink
                )
            }
        }
        // What a click on a picture selects. Left behind, every picture the
        // pass did not redraw stopped answering clicks after one keystroke.
        for (start, picture) in previous.images {
            let start = moved(start)
            guard !rebuilt(start) else { continue }
            layout.images[start] = DrawnPicture(
                range: NSRange(location: moved(picture.range.location), length: picture.range.length),
                url: picture.url
            )
        }
        return layout
    }

    /// AppKit considers every newline a paragraph boundary, while Markdown
    /// considers a single newline a soft break. Keep ordinary source lines on
    /// one continuous baseline rhythm; the empty source line in `\n\n` is what
    /// supplies the visible paragraph separation.
    ///
    /// Empty TextKit 2 paragraphs otherwise include line spacing in the caret.
    /// Moving that spacing after the empty paragraph preserves the next
    /// baseline while leaving its insertion point at the font's natural height.
    static func bodyParagraphStyle(compactEmptyLine: Bool = false) -> NSMutableParagraphStyle {
        let body = NSMutableParagraphStyle()
        body.lineSpacing = compactEmptyLine ? 0 : Theme.lineSpacing
        body.paragraphSpacing = compactEmptyLine ? Theme.lineSpacing : 0
        return body
    }

    /// A blank line laid out exactly like a line with text on it.
    ///
    /// Same `lineSpacing`, so its box sits at the same offset inside the
    /// fragment and the caret stands where the first character will land. An
    /// empty line carrying its spacing below instead put the caret a
    /// line-space above the text, and the first keystroke appeared to drop it.
    ///
    /// The line height is pinned because that spacing is otherwise drawn into
    /// the insertion point: TextKit 2 gives an empty paragraph a box as tall
    /// as the font *and* its spacing, and AppKit draws the caret the height of
    /// the box. Pinning it to the font's own height costs nothing, since the
    /// total is the same either way.
    static func blankLineParagraphStyle() -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        let font = Theme.liveFont
        let height = ceil(font.ascender - font.descender + font.leading)
        style.lineSpacing = 0
        style.paragraphSpacingBefore = Theme.lineSpacing
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        return style
    }

    /// Puts a blank line back to plain body text.
    ///
    /// Only where nothing is drawn on the line: a blank line inside a quote,
    /// a callout or a code block belongs to that block and keeps its
    /// styling, which is what leaves room for the bar or the fill.
    private static func plainBlankLines(
        in storage: NSTextStorage, text: NSString, within: NSRange,
        blocks: [Int: BlockWidget], base: NSFont
    ) {
        guard text.length > 0, within.length > 0 else { return }
        let compact = blankLineParagraphStyle()
        var location = within.location
        while location < NSMaxRange(within) {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            let contents = text.substring(with: line)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if contents.isEmpty, blocks[line.location] == nil, line.length > 0 {
                storage.addAttributes([
                    .font: base,
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: compact,
                ], range: line)
            }
            let next = NSMaxRange(line)
            guard next > location else { break }
            location = next
        }
    }

    private static func styleEmptyBodyLines(
        in storage: NSTextStorage, text: NSString, within: NSRange
    ) {
        guard text.length > 0, within.length > 0 else { return }
        let compact = bodyParagraphStyle(compactEmptyLine: true)
        var location = within.location
        while location < NSMaxRange(within) {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            let contents = text.substring(with: line)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if contents.isEmpty {
                storage.addAttribute(.paragraphStyle, value: compact, range: line)
            }
            let next = NSMaxRange(line)
            guard next > location else { break }
            location = next
        }
    }

    // MARK: - Widgets

    private static func widget(
        _ decoration: MarkdownDecoration,
        in storage: StyleSink,
        text: NSString,
        base: NSFont,
        context: RenderContext,
        layout: inout LiveLayout,
        contentWidth: CGFloat,
        state: RevealState
    ) {
        let range = decoration.range
        guard range.location >= 0, NSMaxRange(range) <= storage.length else { return }
        let lineStart = text.lineRange(for: NSRange(location: range.location, length: 0)).location

        switch decoration.style {
        case .table(let table):
            // The caret does not dissolve a table back into pipes: the grid is
            // drawn either way and one cell shows its source instead.
            var active: TableGrid.ActiveCell?
            if case .cell(let row, let column) = state {
                active = TableGrid.ActiveCell(row: row, column: column)
            }
            var grid = TableGrid.measure(
                table, maxWidth: contentWidth, context: context,
                fontSize: base.pointSize - 1, active: active
            )
            guard grid.size.height > 0 else { return }
            // Set after the measurement, which is cached: two identical tables
            // in one note share a grid and differ only in where they sit.
            grid.documentStart = range.location
            grid.accent = context.resolved(context.accentColor)
            hideWhole(range, in: storage, text: text, reserving: grid.reservedHeight)
            layout.blocks[lineStart] = .table(grid)

        case .blockMath(let latex):
            guard let image = MathRenderer.image(
                latex: latex, fontSize: base.pointSize + 3,
                color: context.resolved(.labelColor), display: true
            ) else { return }
            hideWhole(range, in: storage, text: text, reserving: image.size.height)
            layout.blocks[lineStart] = .blockMath(image)

        case .inlineMath(let latex):
            // Sampled one character in, past the `$`: the delimiter is part of
            // the syntax the previous pass already collapsed to a hairline, so
            // reading the size there would typeset the formula at 0.01pt.
            // The +1 undoes the monospace shrink applied to the body.
            let inner = min(range.location + 1, max(0, storage.length - 1))
            let size = max(9, fontSize(at: inner, in: storage, fallback: base) + 1)
            guard let image = MathRenderer.image(
                latex: latex, fontSize: size, color: context.resolved(.labelColor), display: false
            ) else { return }
            collapse(range, in: storage)
            // The collapsed source occupies no width, so the gap the formula
            // needs is bought with kerning on its last character.
            storage.addAttribute(
                .kern, value: image.size.width + 3,
                range: NSRange(location: NSMaxRange(range) - 1, length: 1)
            )
            growLineHeight(to: image.size.height + 2, forLineAt: range.location, in: storage, text: text)
            layout.inlineMath[lineStart, default: []].append((range.location, image))

        case .image(let source, let alt):
            guard let url = context.resolveResource(source), let image = ImageCache.image(at: url)
            else { return }
            let lead = blockLead(range, text: text, lineStart: lineStart, in: storage, layout: layout)
            // `![a cat|300](shot.png)`: the size Obsidian reads from the alt,
            // with the same room as a wikilink's written size.
            let wanted = ImageEmbed.markdownAlt(alt)
            let size = HeftLayoutFragment.displaySize(
                for: image, width: wanted.width, height: wanted.height,
                maxWidth: wanted.width != nil || wanted.height != nil
                    ? max(contentWidth - lead.indent, 1)
                    : min(HeftLayoutFragment.maximumPictureWidth, max(contentWidth - lead.indent, 1))
            )
            hideWhole(
                range, in: storage, text: text, indent: lead.indent,
                reserving: size.height
            )
            layout.blocks[lineStart] = .image(image, size: size, lead: lead)
            layout.images[lineStart] = DrawnPicture(range: range, url: url)

        case .wikiLink(let link):
            guard link.isEmbed,
                  BlockLine.leadingMarkers(before: range, in: text) != nil,
                  let hit = context.resolve(link)
            else { return }
            let lead = blockLead(range, text: text, lineStart: lineStart, in: storage, layout: layout)

            // A markdown target is transcluded; anything else is a picture.
            if hit.isMarkdown {
                guard let embed = EmbedRenderer.render(
                    link: link, note: hit, maxWidth: contentWidth - lead.indent,
                    context: context, fontSize: base.pointSize - 0.5
                ) else { return }
                hideWhole(
                    range, in: storage, text: text, indent: lead.indent,
                    reserving: embed.size.height
                )
                layout.blocks[lineStart] = .embed(embed, lead: lead)
                return
            }

            guard let image = ImageCache.image(at: hit.url) else { return }
            // `![[shot.png|500]]` says how wide to draw it, and was ignored.
            //
            // A size in the link may use the whole text column. The narrower
            // cap is there so a picture dropped in at whatever size it was
            // saved at does not read as a banner; a number written by hand is
            // not that, and clamping it to 460 looked like the picture being
            // cut off at some arbitrary point.
            let asked = link.embedWidth != nil || link.embedHeight != nil
            let size = HeftLayoutFragment.displaySize(
                for: image, width: link.embedWidth, height: link.embedHeight,
                maxWidth: asked
                    ? max(contentWidth - lead.indent, 1)
                    // The cap, or the column where that is narrower: a phone's
                    // column is, and the picture ran off its edge.
                    : min(HeftLayoutFragment.maximumPictureWidth, max(contentWidth - lead.indent, 1))
            )
            hideWhole(
                range, in: storage, text: text, indent: lead.indent,
                reserving: size.height
            )
            layout.blocks[lineStart] = .image(image, size: size, lead: lead)
            layout.images[lineStart] = DrawnPicture(range: range, url: hit.url)

        case .thematicBreak:
            // The dashes collapse to nothing, so without a reserved height the
            // rule would be drawn into a line with no room and clipped away.
            hideWhole(range, in: storage, text: text, reserving: 2)
            layout.blocks[lineStart] = .thematicBreak

        case .agentGuideBoundary(let isEnd):
            // Enough height for the label the rule carries.
            hideWhole(range, in: storage, text: text, reserving: 14)
            layout.blocks[lineStart] = .agentGuide(isEnd: isEnd)

        default:
            break
        }
    }

    /// True when only whitespace shares the range's line, so the construct can
    /// be given the whole line's height without painting over prose.
    /// What the line a block widget is about to claim still owes the reader.
    ///
    /// A picture on a bullet, or inside a quote, is one line with two things
    /// on it, and the editor draws one widget per line. The marker's own
    /// widget was written in the first pass and is about to be overwritten
    /// here, so what it would have drawn is lifted out of it and carried by
    /// the picture instead.
    ///
    /// The indent is read from the paragraph style that widget's own styling
    /// wrote, rather than recomputed from the marker's depth, so the two
    /// cannot disagree. It must be read *before* `hideWhole`, which replaces
    /// that paragraph style.
    private static func blockLead(
        _ range: NSRange, text: NSString, lineStart: Int,
        in storage: StyleSink, layout: LiveLayout
    ) -> BlockLead {
        guard let markers = BlockLine.leadingMarkers(before: range, in: text), markers > 0
        else { return BlockLead() }
        let indent = (storage.attribute(.paragraphStyle, at: lineStart, effectiveRange: nil)
            as? NSParagraphStyle)?.headIndent ?? 0

        switch layout.blocks[lineStart] {
        case .list(let glyph, let markerOffset, let fontSize):
            return BlockLead(
                indent: indent,
                bullet: LeadingBullet(
                    glyph: glyph, markerOffset: markerOffset, fontSize: fontSize
                )
            )
        case .quote(let quote, _, let isRevealed, let bullet):
            // The quote widget already carries any list written inside it, so
            // `> - ![[shot.png]]` needs nothing further.
            return BlockLead(
                indent: indent, bullet: bullet,
                quote: LeadingQuote(line: quote, isRevealed: isRevealed)
            )
        default:
            return BlockLead()
        }
    }

    /// The paragraph spacing on either side of a block widget's line.
    static let blockSpacing: CGFloat = 8

    /// Hides every line a multi-line construct occupies, then gives its *first*
    /// line enough height for the widget that replaces it.
    ///
    /// The height is bought with `minimumLineHeight` rather than by overriding
    /// the fragment's frame. Line height is ordinary paragraph geometry that
    /// the layout manager has to honour, so the space is really there and the
    /// drawing cannot be clipped to a hairline.
    private static func hideWhole(
        _ range: NSRange, in storage: StyleSink, text: NSString,
        indent: CGFloat = 0, reserving height: CGFloat
    ) {
        collapse(range, in: storage)
        let lines = text.lineRange(for: range)

        // Continuation lines keep their characters but take no space.
        let flat = NSMutableParagraphStyle()
        flat.lineSpacing = 0
        flat.paragraphSpacing = 0
        flat.paragraphSpacingBefore = 0
        flat.maximumLineHeight = 0.01
        flat.minimumLineHeight = 0.01
        storage.addAttribute(.paragraphStyle, value: flat, range: lines)

        let first = text.lineRange(for: NSRange(location: lines.location, length: 0))
        let block = NSMutableParagraphStyle()
        block.lineSpacing = 0
        block.paragraphSpacingBefore = blockSpacing
        block.paragraphSpacing = blockSpacing
        block.minimumLineHeight = height + HeftLayoutFragment.blockInset * 2
        // A block on a list line keeps the list's indent, because the widget
        // positions its bullet from where the line's text begins.
        block.headIndent = indent
        block.firstLineHeadIndent = indent
        // Deliberately no maximum: it would clamp the height back down.
        storage.addAttribute(.paragraphStyle, value: block, range: first)
    }

    private static func growLineHeight(
        to height: CGFloat, forLineAt location: Int, in storage: StyleSink, text: NSString
    ) {
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        guard line.length > 0 else { return }
        let existing = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil)
        let style = (existing as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
            ?? NSMutableParagraphStyle()
        style.minimumLineHeight = max(style.minimumLineHeight, height)
        storage.addAttribute(.paragraphStyle, value: style, range: line)
    }

    private static func fontSize(at location: Int, in storage: StyleSink, fallback: NSFont) -> CGFloat {
        guard location < storage.length,
              let font = storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont
        else { return fallback.pointSize }
        return font.pointSize
    }

    private static func collapse(_ range: NSRange, in storage: StyleSink) {
        storage.addAttributes([
            .font: NSFont.systemFont(ofSize: 0.01),
            .foregroundColor: NSColor.clear,
            .kern: 0,
        ], range: range)
    }

    // MARK: - Attributes

    private static func style(
        _ decoration: MarkdownDecoration,
        in storage: StyleSink,
        base: NSFont,
        body: NSMutableParagraphStyle,
        context: RenderContext,
        layout: inout LiveLayout,
        drawsWidgets: Bool,
        revealed: Bool,
        contentWidth: CGFloat = Theme.contentMaxWidth,
        selectsLines: Bool = false,
        focusInKey: Bool = false
    ) {
        let range = decoration.range
        guard range.location >= 0, NSMaxRange(range) <= storage.length else { return }
        let text = storage.storage.string as NSString

        switch decoration.style {
        // Nothing to style: the backslash is collapsed as syntax, and the
        // character it protects is meant to look like ordinary text. Which is
        // the point of having escaped it.
        case .escapedCharacter:
            break

        // Its lines style themselves, as rows of the properties table.
        case .frontmatter:
            break

        case .propertyLine(let line):
            if context.propertiesAsText {
                // The YAML as written, every character of it.
                storage.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: base.pointSize - 2, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ], range: range)
            } else {
                styleProperty(line, range: range, in: storage, base: base, context: context,
                              layout: &layout, drawsWidgets: drawsWidgets, revealed: revealed,
                              contentWidth: contentWidth, selectsLines: selectsLines, focusInKey: focusInKey)
            }

        case .comment:
            storage.addAttributes([
                .font: NSFont.monospacedSystemFont(
                    ofSize: base.pointSize - 2,
                    weight: .regular
                ),
                .foregroundColor: NSColor.tertiaryLabelColor,
            ], range: range)

        case .codeBlock(let language):
            let code = NSMutableParagraphStyle()
            code.lineSpacing = 2
            code.firstLineHeadIndent = 10
            code.headIndent = 10
            code.paragraphSpacingBefore = 0
            code.minimumLineHeight = base.pointSize * 1.55
            storage.addAttributes([
                .font: NSFont.monospacedSystemFont(ofSize: base.pointSize - 1, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: code,
            ], range: range)
            if decoration.syntax.count >= 2, let closing = decoration.syntax.last {
                let footer = code.mutableCopy() as! NSMutableParagraphStyle
                // Keep the opening fence at normal line height so revealing
                // its literal source cannot resize the block. Balance that
                // header space below the code through the closing-fence row.
                footer.minimumLineHeight = base.pointSize * 2.05
                let closingLocation = max(closing.location, NSMaxRange(closing) - 1)
                storage.addAttribute(
                    .paragraphStyle, value: footer,
                    range: text.lineRange(for: NSRange(location: closingLocation, length: 0))
                )
            }
            // Token colours come from a highlighter that only exists for
            // AppKit; on iOS a fence is drawn in the code colour alone.
            #if os(macOS)
            if storage.writes {
                CodeSyntaxHighlighting.apply(
                    to: storage.storage, decoration: decoration, language: language
                )
            }
            #endif
            if drawsWidgets {
                addCodeBlockWidgets(
                    decoration: decoration,
                    language: revealed ? nil : language,
                    text: text,
                    layout: &layout
                )
            }

        case .table:
            // Only seen when the caret is inside: the table shows as source.
            storage.addAttributes([
                .font: NSFont.monospacedSystemFont(ofSize: base.pointSize - 2, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ], range: range)

        case .heading(let level):
            let heading = NSMutableParagraphStyle()
            heading.lineSpacing = 2
            heading.paragraphSpacingBefore = level <= 2 ? 20 : 14
            heading.paragraphSpacing = level <= 2 ? 12 : 6
            storage.addAttributes([
                .font: Theme.headingFont(level, size: headingSize(level), face: context.headingFont),
                .paragraphStyle: heading,
            ], range: text.lineRange(for: range))
            if drawsWidgets, context.headingBars {
                layout.blocks[text.lineRange(for: range).location] =
                    .headingAccent(level: level, color: context.headingColor(level))
            }

        case .quoteLine(let quote):
            let quoteEdge = quoteIndent(depth: quote.depth, callout: quote.isCallout)
            // A list inside a quote is indented from the quote's own text
            // edge, not from the page: the bullet belongs inside the card.
            var indent = quoteEdge
            var quotedBullet: LeadingBullet?
            if case .list(let kind, let depth, let marker) = quote.nested {
                // The full list indent, on top of the quote's own text edge:
                // a quoted list steps in from quoted prose by exactly what an
                // unquoted list steps in from the page. Anything less and the
                // gutter is too narrow for the glyph, which then lands on the
                // quote bar instead of inside the card.
                indent = quoteEdge + listIndent(depth: depth)
                if drawsWidgets, !revealed {
                    let glyph: ListGlyph = switch kind {
                    case .bullet(let shape): .bullet(shape)
                    case .task(let state): .checkbox(state, accent: context.accentColor)
                    case .ordered: .ordered(orderedLabel(marker))
                    }
                    quotedBullet = LeadingBullet(
                        glyph: glyph,
                        markerOffset: listGlyphOffset(marker: marker, kind: kind, font: base),
                        fontSize: base.pointSize
                    )
                }
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = Theme.lineSpacing
            // Both edges use the same indent: the `>` markers are collapsed, so
            // the first line has no marker occupying space and would otherwise
            // start further left than the lines it wraps onto.
            paragraph.firstLineHeadIndent = indent
            paragraph.headIndent = indent
            paragraph.tailIndent = -12
            // The card is one background painted across several paragraphs, so
            // the space belongs outside the block, not between its lines — and
            // it has to be equal on both sides, or the block sits visibly high
            // inside its own background.
            let isFirst = quote.edge == .first || quote.edge == .only
            let isLast = quote.edge == .last || quote.edge == .only
            // Every line already carries `lineSpacing` worth of lead inside its
            // fragment, so the opening line needs only the remainder to match
            // the closing line's trail. Measured with `Heft render`, which
            // prints each fragment's box against the text inside it.
            paragraph.paragraphSpacingBefore = isFirst
                ? max(0, Theme.quoteBlockPadding - Theme.lineSpacing) + Theme.quoteBlockMargin
                : 0
            paragraph.paragraphSpacing = isLast ? Theme.quoteBlockPadding + Theme.quoteBlockMargin : 0

            // An ordinary line's height, always.
            //
            // Every character of `> ` is collapsed markup, so a quote line with
            // no text of its own is entirely hairline font and TextKit gives it
            // a fragment barely over zero high. Pressing Return inside a quote
            // produced exactly that: a new line that drew as a slot a fraction
            // of a line tall, with nowhere to put the caret.
            //
            // The same reservation is what gives a callout's drawn title and
            // icon room when its header carries no text either. It is sized to
            // the line the revealed source produces, so a line moves neither
            // when it is clicked into nor when it is left, and a line that
            // already holds text is unaffected: its natural height is this.
            paragraph.minimumLineHeight = ceil(base.ascender - base.descender + base.leading)
            storage.addAttribute(.paragraphStyle, value: paragraph, range: range)

            // Quoted text stays at full contrast. Dimming it is the obvious
            // way to say "this is set apart", but the card already says that,
            // and a quote is usually the passage that matters most on the page.
            if quote.isCalloutHeader {
                // The title is prose and stays visible; only `[!kind]` hides.
                // Weight is what separates it from the body beneath it.
                addTrait(.boldFontMask, to: storage, range: range, base: base)
            }

            // `> ## Heading` is a heading that happens to be quoted, and has
            // to look like one, or a quoted document reads as flat prose.
            if case .heading(let level) = quote.nested {
                storage.addAttribute(
                    .font,
                    value: Theme.headingFont(level, size: headingSize(level), face: context.headingFont),
                    range: range
                )
                // Enough room for the larger glyphs, which the quote's own
                // line height knows nothing about.
                paragraph.minimumLineHeight = ceil(headingSize(level) * 1.25)
                storage.addAttribute(.paragraphStyle, value: paragraph, range: range)
            }

            // The card is drawn even while the source shows, so editing a
            // callout does not make it flicker out of existence. What must not
            // survive is the *drawn* title: with the source visible, the real
            // `> [!tip]` text is on the line and the painted label lands on
            // top of it.
            if drawsWidgets {
                // The card is drawn back from the fragment's own origin, so
                // this has to be the paragraph indent that origin came from —
                // the nested one on a list line. Passing the quote's own edge
                // instead leaves the fragment indented and the card not, which
                // steps the whole card right on every list line.
                layout.blocks[text.lineRange(for: range).location] =
                    .quote(quote, indent: indent, isRevealed: revealed, bullet: quotedBullet)
            }

        // The rest of a hard-wrapped item. Same indent, no marker to reveal
        // and no glyph to draw: the bullet belongs to the line above, and the
        // editor draws one widget per line.
        case .listContinuation(let depth):
            let indent = listIndent(depth: depth)
            let carried = NSMutableParagraphStyle()
            carried.lineSpacing = Theme.lineSpacing
            carried.paragraphSpacing = 2
            carried.minimumLineHeight = ceil(base.ascender - base.descender + base.leading)
            carried.headIndent = indent
            carried.firstLineHeadIndent = indent
            storage.addAttribute(
                .paragraphStyle, value: carried, range: text.lineRange(for: range)
            )

        case .listMarker(let kind, let depth):
            let indent = listIndent(depth: depth)
            let marker = text.substring(with: range)
            let leading = marker.prefix { $0 == " " || $0 == "\t" }
            let leadingLength = leading.utf16.count
            let visibleMarker = String(marker.dropFirst(leadingLength))
            // The canonical spelling, because only that much of the run is
            // collapsed. Any space beyond the first renders either way, so
            // measuring it here too would pull the revealed line left by a
            // width it had already accounted for and the item would jump.
            let visibleMarkerWidth = markerWidth(canonicalMarker(visibleMarker), font: base)
            let glyphOffset = listGlyphOffset(
                marker: visibleMarker, kind: kind, font: base
            )
            let list = NSMutableParagraphStyle()
            list.lineSpacing = Theme.lineSpacing
            list.paragraphSpacing = 2
            // With no item text, every character in the line is collapsed
            // marker syntax. TextKit would then shrink the fragment to the
            // hairline font, clipping the painted glyph and leaving almost no
            // row to click. Reserve the same height as an ordinary body line.
            list.minimumLineHeight = ceil(base.ascender - base.descender + base.leading)
            list.headIndent = indent
            // Collapsed, the marker takes no width, so the first line starts
            // where the wrapped lines do and the glyph is drawn to its left.
            // Revealed, only the semantic `- [ ] ` marker reappears. Leading
            // source indentation stays collapsed because tabs have different
            // widths in paragraph layout and would shift nested item text.
            list.firstLineHeadIndent = revealed
                ? indent - visibleMarkerWidth
                : indent
            let tabCount = leading.count(where: { $0 == "\t" })
            if tabCount > 0 {
                // A clear, hairline-font tab still advances to a paragraph tab
                // stop. Anchor private stops just beyond the marker origin so
                // source tabs occupy the same subpixel width in both states.
                let markerOrigin = revealed ? indent - visibleMarkerWidth : indent
                list.tabStops = (1...tabCount).map { index in
                    NSTextTab(
                        textAlignment: .left,
                        location: markerOrigin + CGFloat(index) * 0.25
                    )
                }
            }
            let line = text.lineRange(for: range)
            storage.addAttribute(.paragraphStyle, value: list, range: line)
            if revealed, leadingLength > 0 {
                collapse(NSRange(location: range.location, length: leadingLength), in: storage)
            }


            // No glyph while the source is showing: the drawn bullet and the
            // literal `-` would both be visible, which is what the collapsed
            // rendering exists to avoid.
            if drawsWidgets, !revealed {
                let glyph: ListGlyph = switch kind {
                case .bullet(let shape): .bullet(shape)
                case .task(let state): .checkbox(state, accent: context.accentColor)
                case .ordered: .ordered(orderedLabel(marker))
                }
                layout.blocks[line.location] = .list(
                    glyph: glyph, markerOffset: glyphOffset, fontSize: base.pointSize
                )
            }

            // Only a finished task is struck through. `[/]` is in progress
            // and `[-]` is abandoned; striking either would say the work was
            // completed.
            guard case .task(let state) = kind, state.isDone else { break }
            let rest = NSRange(
                location: NSMaxRange(range), length: max(0, NSMaxRange(line) - NSMaxRange(range))
            )
            if rest.length > 0 {
                storage.addAttributes([
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .foregroundColor: NSColor.secondaryLabelColor,
                ], range: rest)
            }

        case .bold:
            addTrait(.boldFontMask, to: storage, range: range, base: base)
            if context.colorfulFormatting {
                storage.addAttribute(.foregroundColor, value: context.boldColor, range: range)
            }
        case .italic:
            addTrait(.italicFontMask, to: storage, range: range, base: base)
            if context.colorfulFormatting {
                storage.addAttribute(.foregroundColor, value: context.italicColor, range: range)
            }
        case .strikethrough:
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        case .highlight(let color):
            storage.addAttribute(.backgroundColor, value: Palette.highlightFill(color, context.palette), range: range)

        case .inlineCode:
            // Size comes from whatever font is already there, so inline code
            // inside a heading stays heading-sized.
            monospace(storage, range: range, delta: -1, base: base, color: context.codeColor)
            storage.addAttribute(.backgroundColor, value: Palette.codeFill(context.palette), range: range)

        case .wikiLink(let link):
            let resolved = context.index.resolve(link, from: context.current) != nil
            // Same hue either way, so a broken link still reads as a link
            // rather than jumping to an unrelated colour (that used to be
            // `.systemOrange`, which is also the colourful-italic colour, so
            // a link like `*[[missing]]*` looked like plain italic text).
            storage.addAttribute(
                .foregroundColor,
                value: resolved ? context.linkColor : context.linkColor.withAlphaComponent(0.55),
                range: range
            )
            if let url = InlineText.heftURL(link) {
                storage.addAttributes(linkAttributes(url), range: range)
            }

        case .link(let destination):
            storage.addAttribute(.foregroundColor, value: context.linkColor, range: range)
            if let url = URL(string: destination), url.scheme != nil {
                storage.addAttributes(linkAttributes(url), range: range)
            }

        case .image:
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)

        case .pendingEmphasis(let level):
            // Applied only while the caret is on this line, which is what
            // `revealsWithItsLine` arranges: this is emphasis being typed, and
            // an unclosed delimiter elsewhere in the note is literal text.
            //
            // Nothing is collapsed — the decoration carries no `syntax` — so
            // the `**` stays on screen while it is being written, which is
            // what tells you the span is still open.
            guard revealed else { break }
            addTrait(
                level >= 2 ? .boldFontMask : .italicFontMask,
                to: storage, range: range, base: base
            )
            // The same colour the finished span gets. Styling the weight but
            // not the colour made a span change appearance twice — once as it
            // opened and again as it closed — which reads as a glitch rather
            // than as the span being completed.
            if context.colorfulFormatting {
                storage.addAttribute(
                    .foregroundColor,
                    value: level >= 2 ? context.boldColor : context.italicColor,
                    range: range
                )
            }

        case .footnoteReference:
            // Raised and small, the way a footnote marker has looked in print
            // for four hundred years. An attribute rather than a widget: this
            // is exactly what baseline offset is for, and a drawn glyph would
            // have to be positioned against text that reflows.
            //
            // Only while it is collapsed. Revealed, the line holds the real
            // `[^1]` and raising that would lift the brackets being edited off
            // the baseline with it.
            if revealed {
                storage.addAttribute(.foregroundColor, value: context.linkColor, range: range)
            } else {
                storage.addAttributes([
                    .font: NSFont.systemFont(ofSize: max(7, base.pointSize * 0.72)),
                    .baselineOffset: base.pointSize * 0.32,
                    .foregroundColor: context.linkColor,
                ], range: range)
            }

        case .referenceDefinition(let label):
            // The label takes the link colour so it reads as one half of a
            // pair; the URL after it is dimmed, because it is machinery the
            // reader keeps but does not read. Nothing here is hidden beyond
            // the brackets and the colon: a definition whose URL could not be
            // seen could not be corrected without revealing the line first.
            // Past the opening bracket: it is collapsed, not removed, so it
            // still holds a character position and colouring from the start
            // of the range tints `[` and leaves the label's last letter bare.
            let labelLength = (label as NSString).length
            let start = range.location + 1
            if labelLength > 0, start + labelLength <= NSMaxRange(range) {
                storage.addAttribute(
                    .foregroundColor, value: context.linkColor,
                    range: NSRange(location: start, length: labelLength)
                )
                let rest = NSRange(
                    location: start + labelLength,
                    length: NSMaxRange(range) - start - labelLength
                )
                if rest.length > 0 {
                    storage.addAttribute(
                        .foregroundColor, value: NSColor.secondaryLabelColor, range: rest
                    )
                }
            }

        case .footnoteDefinition:
            // The label keeps the reference's colour so the two read as a
            // pair; the definition's prose is left alone.
            storage.addAttribute(.foregroundColor, value: context.linkColor, range: range)
            // A hanging indent, so a definition running to several lines stays
            // a block under its own number instead of unwrapping to the margin.
            let definition = NSMutableParagraphStyle()
            definition.lineSpacing = Theme.lineSpacing
            definition.headIndent = 18
            storage.addAttribute(
                .paragraphStyle, value: definition, range: text.lineRange(for: range)
            )

        case .tag:
            // The pill behind it is drawn by the layout fragment, not set as
            // a `.backgroundColor`: that attribute can only ever paint a
            // square-cornered box tight around the glyphs, and a tag wants
            // Obsidian's rounded capsule with a little room inside it.
            storage.addAttribute(.foregroundColor, value: context.tagColor, range: range)

            // The pill is drawn wider than its text, and drawing alone
            // reserves no room, so without extra space it laps over the
            // spaces either side and all but touches the neighbouring words.
            // Kerning opens that room — but never on the character
            // immediately before one whose position matters, because TextKit
            // reports that next character a couple of points to the left of
            // where it actually draws. The error does not accumulate; only
            // the character right after a kerned one is affected.
            //
            // So the gap in front is opened *before* the space rather than on
            // it, leaving the tag's own reported position exact for placing
            // the pill. The gap behind goes on the tag's last character
            // rather than on the space after it, which leaves the caret
            // sitting where the next typed character will actually land.
            // Kerning that space instead put the gap after it: the caret
            // stopped short of the following letter, and the gap only
            // appeared once something was typed, since a line's trailing
            // whitespace has no width to widen.
            func kern(at location: Int) {
                guard location >= 0, location < storage.length else { return }
                // Two tags with one space between them both claim that
                // space: the first opens its gap on its last character,
                // and the second, looking back past the space, lands on
                // the same character. One padding there left the two pills
                // touching, so a character kerned twice carries both.
                let already = storage.attribute(.kern, at: location, effectiveRange: nil) as? CGFloat ?? 0
                storage.addAttribute(
                    .kern, value: already + HeftLayoutFragment.tagPadding,
                    range: NSRange(location: location, length: 1)
                )
            }
            func isSpace(at location: Int) -> Bool {
                guard location >= 0, location < storage.length else { return false }
                return text.substring(with: NSRange(location: location, length: 1)) == " "
            }
            // Only against a space: a tag butted against punctuation is
            // better overlapping it slightly than shoving it out of place.
            if isSpace(at: range.location - 1) { kern(at: range.location - 2) }
            if isSpace(at: NSMaxRange(range)) { kern(at: NSMaxRange(range) - 1) }

            // Where the tag's ink actually falls inside the space its glyphs
            // advance through. Centring the pill on the advance box instead
            // left it visibly skewed: `#` carries a wider side bearing than
            // most letters end with, so the drawn text sits right of that
            // box's centre. Ink bounds are what the eye is judging.
            let font = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
                ?? base
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: text.substring(with: range), attributes: [.font: font])
            )
            let lineStart = text.lineRange(for: NSRange(location: range.location, length: 0)).location
            layout.inlineTags[lineStart, default: []].append(
                (range, context.tagColor, font, CTLineGetImageBounds(line, nil))
            )

        case .inlineMath, .blockMath:
            monospace(storage, range: range, delta: -1, base: base, color: .systemTeal)

        case .thematicBreak, .agentGuideBoundary:
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: range)
        }
    }

    /// Room for a row's type icon, left of its key: the key starts here.
    static let propertyPadding: CGFloat = 24

    /// The symbol before a key, from what its value looks like, as Obsidian
    /// marks a property's type: tags, aliases, a list, a number, a date, a
    /// checkbox, or text.
    static func propertySymbol(key: String, value: String, isList: Bool) -> String {
        switch key.lowercased() {
        case "tags", "tag": return "tag"
        case "aliases", "alias": return "arrow.turn.up.right"
        default: break
        }
        if isList { return "list.bullet" }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if ["true", "false"].contains(trimmed.lowercased()) { return "checkmark.square" }
        if !trimmed.isEmpty, Double(trimmed) != nil { return "number" }
        if trimmed.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil { return "calendar" }
        return "text.alignleft"
    }

    /// One frontmatter line as a row of the properties table, styled in
    /// place as Obsidian lays its properties out: a "Properties" heading,
    /// then per row a type icon, the key muted in a column of its own, the
    /// value at full contrast beside it, a list's items as pills, and an
    /// "Add property" line under the last row. The `:` and `- ` are
    /// collapsed while the caret is elsewhere, and on the caret's line shown
    /// faintly without moving the value: the gap the column needs is a kern,
    /// on the key's last character while the colon is hidden and on the
    /// colon's last while it shows.
    private static func styleProperty(
        _ line: PropertyLine, range: NSRange, in storage: StyleSink, base: NSFont,
        context: RenderContext, layout: inout LiveLayout, drawsWidgets: Bool, revealed: Bool,
        contentWidth: CGFloat, selectsLines: Bool = false, focusInKey: Bool = false
    ) {
        let text = storage.storage.string as NSString
        let paragraphRange = text.lineRange(for: NSRange(location: range.location, length: 0))
        let size = base.pointSize - 1
        let font = NSFont.systemFont(ofSize: size)
        func width(_ string: String, _ font: NSFont) -> CGFloat {
            ceil(NSAttributedString(string: string, attributes: [.font: font]).size().width)
        }
        func absolute(_ part: NSRange) -> NSRange {
            NSRange(location: range.location + part.location, length: part.length)
        }
        func flatten() {
            let flat = NSMutableParagraphStyle()
            flat.maximumLineHeight = 0.01
            flat.minimumLineHeight = 0.01
            storage.addAttribute(.paragraphStyle, value: flat, range: paragraphRange)
        }
        let padding = propertyPadding
        let column = min(max(width(line.widestKey, font) + 24, 120), 220)

        // The table folded to its heading: every row but the heading takes
        // no room, and nothing is drawn for it.
        if context.propertiesFolded, drawsWidgets, !line.opens {
            collapse(range, in: storage)
            flatten()
            return
        }
        // An item of a list folded onto its key's row: no row of its own.
        // Folded whether or not the caret is in the list: a list is edited
        // as its pills, on its key's row, as Obsidian edits one.
        if line.folds, drawsWidgets {
            collapse(range, in: storage)
            flatten()
            return
        }
        let blockList = line.listEdge != nil
        let folded = drawsWidgets && !line.items.isEmpty && (blockList || !revealed)
        let editingList = revealed && blockList && drawsWidgets
        var keyEnd: (range: NSRange, width: CGFloat, colon: NSRange)?
        var issue: String?
        guard let edge = folded ? (line.foldedEdge ?? line.edge) : line.edge else {
            // A fence: plain `---` on the caret's line. Otherwise the closing
            // one is gone and the opening one is the table's heading.
            if revealed || !drawsWidgets {
                storage.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: base.pointSize - 2, weight: .regular),
                    .foregroundColor: NSColor.tertiaryLabelColor,
                ], range: range)
            } else if line.opens {
                collapse(range, in: storage)
                let heading = NSMutableParagraphStyle()
                heading.minimumLineHeight = PropertyChips.headingHeight
                heading.maximumLineHeight = PropertyChips.headingHeight
                storage.addAttribute(.paragraphStyle, value: heading, range: paragraphRange)
                layout.blocks[paragraphRange.location] = .propertyHeading
            } else {
                flatten()
            }
            return
        }

        storage.addAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: range)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = Theme.lineSpacing
        paragraph.firstLineHeadIndent = padding
        paragraph.headIndent = padding + column
        let isLast = edge == .last || edge == .only
        // A little room above and below every row, inside its fragment, so
        // the outline around an edited row clears the rows beside it. An
        // open list's lines sit together inside one outline.
        let inList = false
        paragraph.paragraphSpacingBefore = inList && line.listEdge != .first ? 0 : PropertyChips.rowInset
        // The last row carries the "Add property" line under it.
        paragraph.paragraphSpacing = isLast
            ? (drawsWidgets ? PropertyChips.addRowHeight + PropertyChips.bottomMargin : Theme.quoteBlockPadding)
            : (inList && line.listEdge != .last ? 0 : PropertyChips.rowInset)
        paragraph.minimumLineHeight = ceil(font.ascender - font.descender + font.leading)

        var values: [NSRange] = []
        var symbol: String?
        switch line.kind {
        case .fence:
            break
        case let .entry(key, colon, value):
            let keyRange = absolute(key)
            let colonRange = absolute(colon)
            if case let .entry(_, colon, value) = line.kind, colon.length > 0 {
                let valueText = text.substring(with: absolute(value))
                issue = PropertyRules.issue(
                    key: line.key, value: line.listEdge != nil ? "" : valueText,
                    items: line.listEdge != nil ? line.items : [],
                    type: PropertyTypes.type(of: line.key, in: PropertyTypes.types(in: context.vaultRoot))
                )
                // A broken tag is marked on its own pill, not the whole row.
                if line.isTags, !line.items.isEmpty { issue = nil }
            }
            storage.addAttribute(.foregroundColor, value: line.isDuplicate || issue != nil ? NSColor.systemRed : NSColor.secondaryLabelColor, range: keyRange)
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: colonRange)
            let keyWidth = width(text.substring(with: keyRange), font)
            keyEnd = (keyRange, keyWidth, colonRange)
            // The colon stays hidden on the row being edited too, as
            // Obsidian never shows it; a key still being typed has none yet,
            // and no gap, so the caret stays at its end.
            // The colon is collapsed here rather than as `syntax`, on every
            // row, and carries the column's gap as a kern: on the key's last
            // letter instead, the gap belonged to the key, and a caret placed
            // after the key stood at the value while typing went to the key.
            if colonRange.length > 0 {
                collapse(colonRange, in: storage)
                storage.addAttribute(.kern, value: max(column - keyWidth, 4), range: NSRange(location: colonRange.location, length: 1))
            }
            let valueRange = absolute(value)
            let lineText = text.substring(with: range) as NSString
            // The type Obsidian keeps for the key, where it has one; else what
            // the value looks like.
            symbol = PropertyTypes.type(of: line.key, in: PropertyTypes.types(in: context.vaultRoot))?.symbol
                ?? propertySymbol(
                    key: line.key, value: text.substring(with: valueRange),
                    isList: !line.items.isEmpty || line.listEdge != nil
                )
            let brackets = PropertyLine.brackets(of: value, in: lineText)
            if line.listEdge != nil {
                // A block list's key line holds the item being typed, plain
                // text until Return makes it a pill.
                values = []
            } else if brackets.isEmpty {
                values = [valueRange]
            } else {
                // The items of `[a, b]`, each its own value.
                let inner = NSRange(location: value.location + 1, length: value.length - 2)
                var start = inner.location
                for index in inner.location...NSMaxRange(inner) {
                    let atEnd = index == NSMaxRange(inner)
                    guard atEnd || lineText.substring(with: NSRange(location: index, length: 1)) == "," else { continue }
                    var item = NSRange(location: start, length: index - start)
                    while item.length > 0, lineText.substring(with: NSRange(location: item.location, length: 1)) == " " {
                        item.location += 1
                        item.length -= 1
                    }
                    if item.length > 0 { values.append(absolute(item)) }
                    start = index + 1
                }
                for bracket in brackets {
                    storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: absolute(bracket))
                }
            }
        case let .item(marker, value):
            let markerRange = absolute(marker)
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: markerRange)
            let markerWidth = revealed ? width(text.substring(with: markerRange), font) : 0
            paragraph.firstLineHeadIndent = max(padding, padding + column - markerWidth)
            // An open list is being edited: its items are text, the pill
            // would reach over the dash beside them.
            values = revealed ? [] : [absolute(value)]
        case .other:
            // A blank row is where a key is about to be typed: in the row's
            // own font, or its caret stands small and high and the line
            // jumps when the first letter turns it into a key.
            let blank = text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !blank {
                storage.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: base.pointSize - 2, weight: .regular),
                    .foregroundColor: NSColor.tertiaryLabelColor,
                ], range: range)
            }
            paragraph.firstLineHeadIndent = blank ? padding : padding + column
            // Laid out as a row with a key in it, as a blank body line is
            // (`blankLineParagraphStyle`): TextKit 2 puts an empty
            // paragraph's line spacing into its line box, which moved the
            // row and its outline up and stretched the caret, until the
            // first letter put them back.
            if blank {
                paragraph.paragraphSpacingBefore += paragraph.lineSpacing
                paragraph.lineSpacing = 0
                paragraph.maximumLineHeight = paragraph.minimumLineHeight
            }
        }
        storage.addAttribute(.paragraphStyle, value: paragraph, range: paragraphRange)

        if line.isTags, drawsWidgets {
            for value in values where value.length > 0 {
                storage.addAttribute(.foregroundColor, value: context.tagColor, range: value)
                let ink = CTLineGetImageBounds(CTLineCreateWithAttributedString(
                    NSAttributedString(string: text.substring(with: value), attributes: [.font: font])
                ), nil)
                layout.inlineTags[paragraphRange.location, default: []].append(
                    (value, context.tagColor, font, ink)
                )
            }
        }
        var chips: PropertyChips?
        if folded {
            // An inline list's own text gives way to its chips; a block
            // list's key line holds the item being typed, which stays.
            if case let .entry(_, _, value) = line.kind, value.length > 0, !blockList {
                collapse(absolute(value), in: storage)
                layout.inlineTags[paragraphRange.location] = nil
            }
            let available = max(contentWidth - padding - column, 80)
            let rowPitch = ceil(font.ascender - font.descender + font.leading) + Theme.lineSpacing
            var labels: [NSAttributedString] = []
            var xs: [CGFloat] = []
            var widths: [CGFloat] = []
            var rows: [Int] = []
            var x: CGFloat = 0
            var row = 0
            // Every pill carries its ×, as Obsidian's do.
            let extra = PropertyChips.removeWidth
            // Tags read as the body's tags do, in the tag colour, without
            // the `#` a property's tags never carry.
            let ink = line.isTags ? context.tagColor : NSColor.labelColor
            var invalid: Set<Int> = []
            for (position, item) in line.items.enumerated() {
                // A tag with a space is not one: that pill is the red one.
                let broken = line.isTags && item.contains(" ")
                if broken { invalid.insert(position) }
                let label = NSAttributedString(string: item, attributes: [
                    .font: font, .foregroundColor: broken ? NSColor.systemRed : ink,
                ])
                let width = ceil(label.size().width) + PropertyChips.padding * 2 + extra
                if x > 0, x + width > available {
                    row += 1
                    x = 0
                }
                labels.append(label)
                xs.append(x)
                widths.append(width)
                rows.append(row)
                x += width + PropertyChips.gap
            }
            chips = PropertyChips(
                labels: labels, x: xs, widths: widths, rows: rows, column: padding + column,
                rowPitch: rowPitch, font: font, tint: line.isTags ? context.tagColor : nil,
                removable: true, invalid: invalid
            )
            // The typed item's place: after the last pill, or at the start
            // of a row of its own when that one has too little room left.
            // What is typed lives on the key's line in the file, which TextKit
            // can only draw on the row's first line, so it is drawn here
            // instead, its own glyphs made clear, and the caret with it.
            var inputRow = row
            if editingList {
                let lastEnd = xs.last.map { $0 + (widths.last ?? 0) + PropertyChips.gap } ?? 0
                var inputX = lastEnd
                if !xs.isEmpty, available - lastEnd < PropertyChips.inputRoom {
                    inputRow = row + 1
                    inputX = 0
                }
                var typed = ""
                if case let .entry(_, colon, value) = line.kind, colon.length > 0 {
                    // To the line's end, not the value's last letter: a space
                    // typed between words is the item's too, and left out it
                    // showed only once the next letter came.
                    var end = NSMaxRange(paragraphRange)
                    while end > absolute(value).location, [10, 13].contains(text.character(at: end - 1)) { end -= 1 }
                    let typedRange = NSRange(location: absolute(value).location, length: end - absolute(value).location)
                    if typedRange.length > 0 {
                        typed = text.substring(with: typedRange)
                        storage.addAttribute(.foregroundColor, value: NSColor.clear, range: typedRange)
                    }
                }
                chips?.input = PropertyChips.Input(
                    row: inputRow, x: inputX,
                    label: NSAttributedString(string: typed, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
                )
            }
            // Pills wrapped onto more lines get the room below the row's
            // line, not a taller line: AppKit sets a line's text at the
            // bottom of its height, which put the key and icon low and the
            // pills over the next row.
            paragraph.paragraphSpacing += rowPitch * CGFloat(inputRow)
            storage.addAttribute(.paragraphStyle, value: paragraph, range: paragraphRange)
        }
        if drawsWidgets {
            var row = PropertyRow(edge: edge, indent: paragraph.firstLineHeadIndent, chips: chips, symbol: symbol)
            row.warns = line.isDuplicate || issue != nil
            row.column = padding + column
            if revealed, !selectsLines {
                row.focus = .only
                row.focusInKey = focusInKey
                switch line.kind {
                case let .entry(_, _, value):
                    row.showsEmpty = value.length == 0 && line.listEdge == nil
                case .other:
                    let blank = text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    row.showsEmpty = blank
                    if blank { row.symbol = "text.alignleft" }
                default:
                    break
                }
            }
            layout.blocks[paragraphRange.location] = .propertyRow(row)
        }
    }

    /// Width the literal marker occupies once it is visible again.
    private static func markerWidth(_ marker: String, font: NSFont) -> CGFloat {
        NSAttributedString(string: marker, attributes: [.font: font]).size().width
    }

    /// The marker as it would be written the ordinary way: no indentation, and
    /// one space wherever the source ran several together.
    ///
    /// The glyph is only ever drawn while the marker is collapsed, and a
    /// collapsed run of whitespace takes no width on screen. Measuring the
    /// literal run therefore moved the glyph a further space to the left for
    /// every space that happened to be typed, walking it out of the gutter the
    /// line reserves, while the text it belongs to never moved at all.
    private static func canonicalMarker(_ marker: String) -> String {
        let squeezed = marker.replacingOccurrences(
            of: #"[ \t]+"#, with: " ", options: .regularExpression
        )
        return String(squeezed.drop(while: { $0 == " " }))
    }

    /// Centre of the rendered glyph relative to the list item's content edge.
    /// It is derived from the source marker, so revealing `-`, `1.` or `[ ]`
    /// swaps in place rather than making the marker jump sideways. From its
    /// canonical spelling rather than the literal one, because the whitespace
    /// the literal carries is collapsed at the moment this is used.
    static func listGlyphOffset(
        marker literal: String, kind: ListMarkerKind, font: NSFont
    ) -> CGFloat {
        var marker = canonicalMarker(literal)
        // Measured as an open box whatever is in it: `[x]` is wider than
        // `[ ]` in the body font, and ticking a task moved its drawn box,
        // and the click target with it, out from under the pointer.
        if case .task = kind {
            marker = marker.replacingOccurrences(of: #"\[[^\]]\]"#, with: "[ ]", options: .regularExpression)
        }
        let fullWidth = markerWidth(marker, font: font)
        switch kind {
        case .bullet:
            let token = marker.trimmingCharacters(in: .whitespacesAndNewlines)
            return -fullWidth + markerWidth(token, font: font) / 2
        case .ordered:
            let token = orderedLabel(marker)
            return -fullWidth + markerWidth(token, font: font) / 2
        case .task:
            let source = marker as NSString
            let box = source.range(of: #"\[[ xX]\]"#, options: .regularExpression)
            guard box.location != NSNotFound else { return -fullWidth / 2 }
            let before = source.substring(with: NSRange(location: 0, length: box.location))
            let token = source.substring(with: box)
            return -fullWidth
                + markerWidth(before, font: font)
                + markerWidth(token, font: font) / 2
        }
    }

    private static func addCodeBlockWidgets(
        decoration: MarkdownDecoration,
        language: String?,
        text: NSString,
        layout: inout LiveLayout
    ) {
        var starts: [Int] = []
        var location = decoration.range.location
        let end = NSMaxRange(decoration.range)
        repeat {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            starts.append(line.location)
            let next = NSMaxRange(line)
            guard next > location, next < end else { break }
            location = next
        } while location <= end

        for (index, start) in starts.enumerated() {
            let edge: CodeBlockEdge
            if starts.count == 1 { edge = .only }
            else if index == 0 { edge = .first }
            else if index == starts.count - 1 { edge = .last }
            else { edge = .middle }
            layout.blocks[start] = .codeBlock(
                edge: edge, language: index == 0 ? language : nil
            )
        }
    }

    /// `1.` / `12)` taken off the front of a matched ordered-list marker.
    private static func orderedLabel(_ marker: String) -> String {
        let trimmed = marker.trimmingCharacters(in: .whitespaces)
        return String(trimmed.prefix { $0.isNumber || $0 == "." || $0 == ")" })
    }

    private static func monospace(
        _ storage: StyleSink, range: NSRange, delta: CGFloat, base: NSFont, color: NSColor
    ) {
        storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
            let size = ((value as? NSFont) ?? base).pointSize
            storage.addAttribute(
                .font,
                value: NSFont.monospacedSystemFont(ofSize: size + delta, weight: .regular),
                range: subrange
            )
        }
        storage.addAttribute(.foregroundColor, value: color, range: range)
    }

    /// A link, and on the Mac the pointing hand over it.
    private static func linkAttributes(_ url: URL) -> [NSAttributedString.Key: Any] {
        #if os(macOS)
        [.link: url, .cursor: NSCursor.pointingHand]
        #else
        [.link: url]
        #endif
    }

    private static func addTrait(
        _ trait: NSFontTraitMask, to storage: StyleSink, range: NSRange, base: NSFont
    ) {
        storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
            let font = (value as? NSFont) ?? base
            storage.addAttribute(
                .font, value: NSFontManager.shared.convert(font, toHaveTrait: trait), range: subrange
            )
        }
    }
}
