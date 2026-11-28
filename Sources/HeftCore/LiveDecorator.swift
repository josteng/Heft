import Foundation

/// One styled construct found in markdown source.
///
/// `syntax` holds the marker characters (`**`, `[[`, `# `) that live mode hides
/// when the cursor is elsewhere. Nothing here mutates the text: the editor keeps
/// the document string byte-for-byte and only changes how it is drawn, which is
/// what makes hybrid editing safe to run against a real vault.
public struct MarkdownDecoration: Sendable, Equatable {
    public enum Style: Sendable, Equatable {
        /// A backslash-escaped punctuation mark. The backslash is hidden and
        /// the character it protects is left alone, which is the whole point
        /// of having typed it.
        case escapedCharacter
        case frontmatter
        /// One line of the frontmatter, drawn in place as a row of the
        /// properties table: the key in a column, the value beside it, the
        /// fences and the `:` or `- ` hidden until the caret is on the line.
        case propertyLine(PropertyLine)
        case comment
        case codeBlock(language: String?)
        case heading(level: Int)
        /// One line of a `>` block. Carried per line rather than per block so
        /// each paragraph can be given its own indent and its own slice of the
        /// bar or callout card the editor draws behind it.
        case quoteLine(QuoteLine)
        case listMarker(kind: ListMarkerKind, depth: Int)
        /// A line that continues the list item above it, rather than starting
        /// one of its own: the second half of a hard-wrapped bullet.
        ///
        /// A paragraph style applies to a paragraph, and a hard line break
        /// starts a new one as far as TextKit is concerned, so the indent the
        /// marker line was given stopped at its own newline and the rest of
        /// the item fell back to the left margin. A long bullet in a narrow
        /// window therefore rendered ragged: one line indented, the next not.
        ///
        /// It carries no `syntax` — there is no markup on such a line to hide —
        /// and no glyph, since the editor draws one widget per line and the
        /// bullet belongs to the first.
        case listContinuation(depth: Int)
        /// A whole GFM table, header and delimiter row included. Carried as one
        /// decoration because the editor draws the grid itself rather than
        /// styling the pipe characters in place.
        case table(TableLayout)
        case image(source: String, alt: String)
        case bold
        case italic
        case strikethrough
        /// `==text==`, with Obsidian's colour when an emoji follows the
        /// opener. Nil is the theme's default.
        case highlight(HighlightColor?)
        case inlineCode
        /// The whole parsed link, not just its target: an embed needs the
        /// `#Heading` and `#^block` parts to know which slice of the other
        /// note to transclude.
        case wikiLink(WikiLink)
        case link(destination: String)
        case tag
        /// `[^1]` in the prose. The label is kept so the editor can draw the
        /// reference raised, and so a click could one day find its definition.
        case footnoteReference(label: String)
        /// `[^1]:` opening a definition line.
        case footnoteDefinition(label: String)
        /// `[label]: /url "title"`, the line a reference link points at. The
        /// label is kept so the definition still reads as the pair it is
        /// half of, rather than as a paragraph that happens to hold a URL.
        case referenceDefinition(label: String)
        /// An emphasis delimiter that has been opened and not yet closed:
        /// `**bold` while it is still being typed. `level` is 1 for `*` and 2
        /// for `**`. Carries no `syntax`, because an unclosed delimiter is
        /// literal text in the file and hiding it would misrepresent it.
        case pendingEmphasis(level: Int)
        case inlineMath(String)
        case blockMath(String)
        case thematicBreak
        /// One of the two markers fencing the section `heft agent-setup`
        /// rewrites. Drawn as a labelled rule so the boundary is visible: as a
        /// bare HTML comment it disappears, and a note typed at what looks
        /// like the end of the file is in fact on managed ground.
        case agentGuideBoundary(isEnd: Bool)
    }

    public let range: NSRange
    public let syntax: [NSRange]
    /// Optional smaller range that activates source reveal. A list's trailing
    /// space belongs to hidden syntax but not to its marker: the normal typing
    /// caret sits after that space and should continue to see the rendered
    /// bullet, numeral or checkbox.
    public let revealRange: NSRange?
    public let style: Style

    public init(
        range: NSRange, syntax: [NSRange] = [],
        revealRange: NSRange? = nil, style: Style
    ) {
        self.range = range
        self.syntax = syntax
        self.revealRange = revealRange
        self.style = style
    }

    /// The same construct, moved along the document.
    ///
    /// Inserting a character above a decoration moves it without changing it,
    /// and `RestyleScope` shifts the previous pass's decorations by that much
    /// to see which ones really are unchanged and can keep their styling.
    public func shifted(by delta: Int) -> MarkdownDecoration {
        func move(_ range: NSRange) -> NSRange {
            NSRange(location: range.location + delta, length: range.length)
        }
        return MarkdownDecoration(
            range: move(range),
            syntax: syntax.map(move),
            revealRange: revealRange.map(move),
            style: style
        )
    }
}

/// A GFM table reduced to raw cell text plus column alignment.
///
/// Cells stay as markdown source: the editor runs the decorator over each one
/// again when it draws, so `**bold**` and `[[links]]` inside a cell get the
/// same treatment they do in prose.
///
/// Every cell also carries where it came from. That is what lets the caret sit
/// *inside* a drawn table rather than dissolving it back into pipes: the
/// editor maps an insertion point to a cell, draws that one cell as source,
/// and leaves the rest of the grid rendered.
public struct TableLayout: Sendable, Hashable {
    /// Row 0 is the header.
    public let rows: [[String]]
    public let alignments: [MDColumnAlignment]
    /// The same cells as they are written in the file, with `\|` left escaped.
    /// `rows` unescapes for display, which changes the length; this does not,
    /// so `rawRows[r][c]` is exactly the text `cellRanges[r][c]` covers and a
    /// caret offset in one is an offset in the other.
    public let rawRows: [[String]]
    /// Source range of each cell's trimmed content, relative to the table's
    /// own start. Parallel to `rows`.
    public let cellRanges: [[NSRange]]
    /// Each content row's line, terminator excluded, relative to the table's
    /// start. Parallel to `rows`.
    public let rowRanges: [NSRange]
    /// The `---` line, relative to the table's start. It has no row of its own
    /// because it holds no content, so a caret landing on it is the one place
    /// the whole table falls back to plain source.
    public let delimiterRange: NSRange
    /// Length of the source the table was parsed from, so an offset past the
    /// last cell can still be clamped into one.
    public let sourceLength: Int

    public init(
        rows: [[String]],
        alignments: [MDColumnAlignment],
        rawRows: [[String]] = [],
        cellRanges: [[NSRange]] = [],
        rowRanges: [NSRange] = [],
        delimiterRange: NSRange = NSRange(location: NSNotFound, length: 0),
        sourceLength: Int = 0
    ) {
        self.rows = rows
        self.alignments = alignments
        self.rawRows = rawRows.isEmpty ? rows : rawRows
        self.cellRanges = cellRanges
        self.rowRanges = rowRanges
        self.delimiterRange = delimiterRange
        self.sourceLength = sourceLength
    }

    public var columnCount: Int { rows.map(\.count).max() ?? 0 }
}

/// Where a line sits inside the run of `>` lines it belongs to. The editor
/// paints a callout's card across several paragraphs, so each one needs to know
/// which of its corners to round.
public enum QuoteEdge: Sendable, Equatable { case only, first, middle, last }

/// One line of a note's frontmatter, as the properties table shows it.
///
/// Ranges are relative to the start of the line, so the line is the same
/// value wherever an edit above it moves it.
public struct PropertyLine: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// An opening or closing `---`.
        case fence
        /// `key: value`. `colon` is the colon and the spaces after it.
        case entry(key: NSRange, colon: NSRange, value: NSRange)
        /// `  - value`, an item of the list the key above it holds.
        /// `marker` is the indent and the dash, with its space.
        case item(marker: NSRange, value: NSRange)
        /// Anything else: a comment, a blank line, a nested map's line.
        case other
    }

    public let kind: Kind
    /// The key this line belongs to: its own, or the list's it is an item of.
    public let key: String
    /// Where the line sits among the rows between the fences, for the card
    /// drawn behind them; nil for a fence.
    public let edge: QuoteEdge?
    /// The longest key in the block, which sets how wide the key column is.
    public let widestKey: String
    /// A key holding a block list: its items, drawn on the key's own row
    /// while the caret is out of the list.
    public var items: [String] = []
    /// The key's edge with its items folded onto its row.
    public var foldedEdge: QuoteEdge?
    /// An item of such a list, folded away while the caret is out of it.
    public var folds = false
    /// The opening fence, which stands as the table's heading.
    public var opens = false
    /// Where the line sits in its list, key line first, for the outline
    /// drawn around a list being edited; nil outside a list.
    public var listEdge: QuoteEdge?
    /// A key the block holds twice, which YAML does not allow: Obsidian then
    /// reads none of the note's properties.
    public var isDuplicate = false

    /// Whether the values on this line are tags, drawn as pills.
    public var isTags: Bool { ["tags", "tag"].contains(key.lowercased()) }

    /// The `[` and `]` of an inline list, relative to the line, for hiding.
    public static func brackets(of value: NSRange, in line: NSString) -> [NSRange] {
        guard value.length >= 2,
              line.substring(with: NSRange(location: value.location, length: 1)) == "[",
              line.substring(with: NSRange(location: NSMaxRange(value) - 1, length: 1)) == "]"
        else { return [] }
        return [NSRange(location: value.location, length: 1), NSRange(location: NSMaxRange(value) - 1, length: 1)]
    }

    /// The rows of the frontmatter block at `block`, one decoration a line,
    /// each carrying the markup it hides as its `syntax`.
    static func decorations(in text: NSString, block: NSRange) -> [MarkdownDecoration] {
        var lines: [NSRange] = []
        var location = block.location
        while location < NSMaxRange(block) {
            let full = text.lineRange(for: NSRange(location: location, length: 0))
            var content = NSRange(location: full.location, length: min(NSMaxRange(full), NSMaxRange(block)) - full.location)
            while content.length > 0,
                  ["\n", "\r"].contains(text.substring(with: NSRange(location: NSMaxRange(content) - 1, length: 1))) {
                content.length -= 1
            }
            lines.append(content)
            location = NSMaxRange(full)
        }
        guard lines.count >= 2 else { return [] }

        enum Parsed { case fence, entry(NSRange, NSRange, NSRange, String), item(NSRange, NSRange), other }
        var parsed: [Parsed] = []
        var widest = ""
        for (index, line) in lines.enumerated() {
            let string = text.substring(with: line) as NSString
            if index == 0 || index == lines.count - 1 {
                parsed.append(.fence)
                continue
            }
            let trimmed = (string as String).trimmingCharacters(in: .whitespaces)
            let indented = string.length > 0 && [" ", "\t"].contains(string.substring(to: 1))
            if !indented, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("-"), !trimmed.isEmpty {
                let colon = string.range(of: ":")
                if colon.location != NSNotFound {
                    let key = (string.substring(to: colon.location) as String)
                        .trimmingCharacters(in: .whitespaces)
                    var after = NSMaxRange(colon)
                    while after < string.length, string.substring(with: NSRange(location: after, length: 1)) == " " {
                        after += 1
                    }
                    var valueEnd = string.length
                    while valueEnd > after,
                          [" ", "\t"].contains(string.substring(with: NSRange(location: valueEnd - 1, length: 1))) {
                        valueEnd -= 1
                    }
                    parsed.append(.entry(
                        NSRange(location: 0, length: colon.location),
                        NSRange(location: colon.location, length: after - colon.location),
                        NSRange(location: after, length: valueEnd - after),
                        key
                    ))
                    if key.count > widest.count { widest = key }
                    continue
                }
                // A key still being typed, its colon not yet written.
                let end = (string as String).trimmingCharacters(in: .whitespaces).utf16.count
                parsed.append(.entry(
                    NSRange(location: 0, length: end), NSRange(location: end, length: 0),
                    NSRange(location: end, length: 0), trimmed
                ))
                continue
            }
            if trimmed == "-" || trimmed.hasPrefix("- ") {
                let dash = string.range(of: "-")
                var after = NSMaxRange(dash)
                while after < string.length, string.substring(with: NSRange(location: after, length: 1)) == " " {
                    after += 1
                }
                parsed.append(.item(
                    NSRange(location: 0, length: after),
                    NSRange(location: after, length: string.length - after)
                ))
                continue
            }
            parsed.append(.other)
        }

        // A key with an empty value and the `- ` items under it: one list,
        // revealed together, folded onto the key's row otherwise.
        var groups: [Int: (end: Int, items: [String])] = [:]
        var index = 1
        while index < lines.count - 1 {
            // The key line's own text, if any, is the item being typed.
            if case .entry = parsed[index] {
                var end = index
                var items: [String] = []
                while end + 1 < lines.count - 1, case let .item(_, item) = parsed[end + 1] {
                    end += 1
                    items.append(text.substring(with: NSRange(location: lines[end].location + item.location, length: item.length)))
                }
                if end > index { groups[index] = (end, items) }
                index = end + 1
            } else {
                index += 1
            }
        }
        var groupOf: [Int: Int] = [:]
        for (start, group) in groups { for line in start...group.end { groupOf[line] = start } }
        // What the rows are once every list is folded: its items take no row.
        let shown = (1..<max(lines.count - 1, 1)).filter { line in groupOf[line].map { $0 == line } ?? true }

        var keyCounts: [String: Int] = [:]
        for entry in parsed {
            if case let .entry(_, colon, _, name) = entry, colon.length > 0 { keyCounts[name, default: 0] += 1 }
        }

        let rows = lines.count - 2
        var result: [MarkdownDecoration] = []
        var key = ""
        for (index, line) in lines.enumerated() {
            let edge: QuoteEdge? = index == 0 || index == lines.count - 1 ? nil
                : rows == 1 ? .only : index == 1 ? .first : index == lines.count - 2 ? .last : .middle
            func absolute(_ range: NSRange) -> NSRange {
                NSRange(location: line.location + range.location, length: range.length)
            }
            let kind: Kind
            var syntax: [NSRange] = []
            switch parsed[index] {
            case .fence:
                kind = .fence
                syntax = [line]
            case let .entry(keyRange, colon, value, name):
                key = name
                kind = .entry(key: keyRange, colon: colon, value: value)
                // The colon is hidden by the styler, which hangs the column's
                // gap on it; collapsed as syntax, its kern would be cleared.
                syntax = brackets(of: value, in: text.substring(with: line) as NSString).map(absolute)
            case let .item(marker, value):
                kind = .item(marker: marker, value: value)
                syntax = [absolute(marker)]
            case .other:
                kind = .other
            }
            // The whole line, its break included: a blank row is otherwise
            // an empty range, which no restyle pass ever writes to.
            let whole = NSRange(
                location: line.location,
                length: min(NSMaxRange(text.lineRange(for: NSRange(location: line.location, length: 0))), text.length)
                    - line.location
            )
            var property = PropertyLine(kind: kind, key: key, edge: edge, widestKey: widest)
            property.opens = index == 0
            if case let .entry(_, colon, _, name) = parsed[index], colon.length > 0 {
                property.isDuplicate = (keyCounts[name] ?? 0) > 1
            }
            // `[a, b]` folds onto its row as a block list does.
            if case let .entry(_, _, value) = kind {
                let lineText = text.substring(with: line) as NSString
                if !brackets(of: value, in: lineText).isEmpty {
                    let inner = lineText.substring(with: NSRange(location: value.location + 1, length: value.length - 2))
                    property.items = inner.components(separatedBy: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .map { $0.count >= 2 && ($0.hasPrefix("\"") && $0.hasSuffix("\"") || $0.hasPrefix("'") && $0.hasSuffix("'")) ? String($0.dropFirst().dropLast()) : $0 }
                        .filter { !$0.isEmpty }
                    property.foldedEdge = edge
                }
            }
            var reveal: NSRange?
            if let start = groupOf[index], let group = groups[start] {
                let first = lines[start].location
                let last = text.lineRange(for: NSRange(location: lines[group.end].location, length: 0))
                reveal = NSRange(location: first, length: min(NSMaxRange(last), NSMaxRange(lines[group.end]) + 1, text.length) - first)
                property.listEdge = start == index ? .first : index == group.end ? .last : .middle
                if start == index {
                    property.items = group.items
                    if let position = shown.firstIndex(of: index) {
                        property.foldedEdge = shown.count == 1 ? .only
                            : position == 0 ? .first : position == shown.count - 1 ? .last : .middle
                    }
                } else {
                    property.folds = true
                }
            }
            result.append(MarkdownDecoration(
                range: whole.length > 0 ? whole : line,
                syntax: syntax,
                revealRange: reveal,
                style: .propertyLine(property)
            ))
        }
        return result
    }
}

/// A block construct written *inside* a quote, after its `>` markers.
///
/// The block matchers are anchored to the start of a line, so `> - item` used
/// to be quoted prose: no bullet, no indent, and `> ## Heading` was quoted
/// text at body size. A quote is where a lot of real notes keep their lists,
/// so this is the difference between quoting a passage and quoting a document.
///
/// Carried on the quote line rather than emitted as its own decoration
/// because the editor draws one widget per line: a bullet and a quote bar on
/// the same line are one thing to draw, not two competing for the same key.
public enum QuotedBlock: Sendable, Equatable {
    /// `marker` is the literal source of the marker, `- ` or `1. ` or
    /// `- [x] `, exactly as an unquoted list carries it. The glyph is
    /// positioned from it, so revealing the source swaps in place instead of
    /// making the bullet jump sideways.
    case list(kind: ListMarkerKind, depth: Int, marker: String)
    case heading(level: Int)
}

/// One `>`-prefixed line, described in terms of the block around it.
public struct QuoteLine: Sendable, Equatable {
    /// Nesting level, counted from the number of `>` markers on the line.
    public let depth: Int
    public let edge: QuoteEdge
    /// Set on *every* line of an Obsidian callout, so the whole card is tinted.
    public let callout: CalloutKind?
    /// The word inside `[!…]`, kept even when it names no known kind so an
    /// unrecognised callout still reads as one rather than silently degrading.
    public let rawCallout: String?
    /// Text after `[!kind]`, on the callout's header line only.
    ///
    /// Three states, and they are all different: `nil` means this is not a
    /// header line at all (a body line, or any line of a plain quote); `""`
    /// means it is the header but nothing was written after the marker, so the
    /// kind's own name is drawn instead, as Obsidian does; anything else is the
    /// title the author wrote.
    public let title: String?
    /// A list item or heading written inside the quote, if any.
    public let nested: QuotedBlock?

    public init(
        depth: Int, edge: QuoteEdge, callout: CalloutKind? = nil,
        rawCallout: String? = nil, title: String? = nil,
        nested: QuotedBlock? = nil
    ) {
        self.depth = depth
        self.edge = edge
        self.callout = callout
        self.rawCallout = rawCallout
        self.title = title
        self.nested = nested
    }

    public var isCallout: Bool { rawCallout != nil }

    /// True on the one line carrying `[!kind]`, whether or not a title was
    /// written after it. Named for the line's role, not its contents: a header
    /// line with nothing after the marker is still the header.
    public var isCalloutHeader: Bool { title != nil }

    /// True when the header line carries no title, so the kind's name has to be
    /// drawn in its place.
    public var needsDrawnTitle: Bool { title?.isEmpty == true }
}

/// How a bullet is drawn at a given nesting level.
///
/// Depth is otherwise invisible in a live surface: the indent alone is easy to
/// lose track of once a list runs past a few items. Browsers have shaded
/// nested lists this way since the beginning — `list-style-type` defaults to
/// disc, then circle, then square — and Obsidian, Bear and most Markdown
/// editors inherit it, so it is the shape people already read as "one level
/// in" rather than a private convention.
public enum BulletShape: Sendable, Equatable, CaseIterable {
    /// A filled dot, for the outermost items.
    case disc
    /// A hollow ring: the same dot, one level in.
    case circle
    /// A filled square.
    case square

    /// The shape for `level`, counting the outermost list as zero.
    ///
    /// The three repeat rather than growing indefinitely. Lists nested four
    /// deep are rare enough that inventing further shapes would trade a
    /// familiar cycle for glyphs nobody recognises, and the indent is still
    /// there to say which level is which.
    public static func forLevel(_ level: Int) -> BulletShape {
        let cycle = allCases
        return cycle[max(0, level) % cycle.count]
    }
}

public enum ListMarkerKind: Sendable, Equatable {
    /// `-`, `*` or `+`: replaced by a drawn bullet, whose shape says how
    /// deeply the item is nested.
    case bullet(shape: BulletShape)
    /// `1.` / `1)`: the numeral stays legible, so it is only dimmed.
    case ordered
    /// `- [ ]` / `- [x]`: replaced by a drawn checkbox.
    case task(TaskState)
}

/// What is written between a task's brackets.
///
/// Obsidian puts a checkbox on *any* `- [c]`, whatever the character, and
/// carries that character through for a theme to style — which is how the
/// `[/]`, `[-]`, `[>]` and `[?]` conventions came to be so widespread. Reading
/// only `[ ]` and `[x]` made every one of those render as a plain bullet, so a
/// note full of half-done work looked like a note full of prose.
public enum TaskState: Sendable, Equatable {
    case unchecked
    case done
    /// Anything else between the brackets, kept so it can be drawn.
    case other(Character)

    public init(marker: Character) {
        switch marker {
        case " ", "\t": self = .unchecked
        case "x", "X": self = .done
        default: self = .other(marker)
        }
    }

    /// Whether the item counts as finished. Only `[x]` does: `[/]` is in
    /// progress and `[-]` is abandoned, and striking either through would say
    /// the work was completed.
    public var isDone: Bool { self == .done }
}

/// What the caret currently exposes as literal markdown source.
///
/// Two ranges rather than one because Obsidian treats block and inline markup
/// differently, and matching that is most of what makes the surface feel right.
/// A heading's `#` comes back as soon as the caret is anywhere on its line; a
/// `**bold**` pair comes back only when the caret is inside *that* span, so the
/// rest of the sentence stays rendered.
/// What one reveal pass decided about a single construct.
///
/// `cell` exists because a table is never wholly revealed while it is being
/// edited: the grid stays drawn and one cell shows its markdown source. The
/// restyle diff compares these values, so moving the caret from one cell to
/// the next is a change even though both are "not revealed".
public enum RevealState: Equatable, Sendable {
    case hidden
    case revealed
    case cell(row: Int, column: Int)
}

public struct Reveal: Equatable, Sendable {
    public var line: NSRange
    public var selection: NSRange

    public static let none = Reveal(
        line: NSRange(location: NSNotFound, length: 0),
        selection: NSRange(location: NSNotFound, length: 0)
    )

    public init(line: NSRange, selection: NSRange) {
        self.line = line
        self.selection = selection
    }

    /// The state a caret or selection in `text` produces.
    public init(selection: NSRange, in text: NSString) {
        self.selection = selection
        self.line = text.lineRange(for: selection)
    }

    public func reveals(_ decoration: MarkdownDecoration) -> Bool {
        switch state(of: decoration) {
        case .revealed: true
        // A property row being edited is revealed, whichever column has
        // the caret.
        case .cell: if case .propertyLine = decoration.style { true } else { false }
        case .hidden: false
        }
    }

    /// How `decoration` is styled under this reveal.
    ///
    /// Two states for everything except a table, which has a third: the grid
    /// is drawn whether or not the caret is inside it, and only which *cell*
    /// shows its source changes. That is what stops clicking a table from
    /// dissolving the whole thing into pipes, and it is why the restyle diff
    /// compares this rather than a bare "is it revealed".
    public func state(of decoration: MarkdownDecoration) -> RevealState {
        if case .table(let table) = decoration.style {
            guard touchesLine(decoration.range) else { return .hidden }
            guard let cursor = table.cursor(
                for: selection, tableStart: decoration.range.location
            ) else {
                // The delimiter row, or a selection spanning cells: there is no
                // one cell to edit, so fall back to plain source.
                return .revealed
            }
            return .cell(row: cursor.row, column: cursor.column)
        }
        if Self.revealsWithItsLine(decoration.style) {
            // A list in the frontmatter opens as one, whichever of its lines
            // the caret is on.
            if case .propertyLine(let line) = decoration.style {
                guard touchesLine(decoration.revealRange ?? decoration.range) else { return .hidden }
                // Which column the caret is in, so the row is restyled when it
                // crosses from key to value: column 0 the key, 1 the value.
                guard selection.length == 0 else { return .revealed }
                switch line.kind {
                case let .entry(_, colon, _) where colon.length > 0:
                    let keyEnd = decoration.range.location + colon.location
                    return .cell(row: 0, column: selection.location <= keyEnd ? 0 : 1)
                case .entry, .other:
                    return .cell(row: 0, column: 0)
                default:
                    return .revealed
                }
            }
            return touchesLine(decoration.range) ? .revealed : .hidden
        }
        return Self.touches(decoration.revealRange ?? decoration.range, selection)
            ? .revealed : .hidden
    }

    private func touchesLine(_ range: NSRange) -> Bool {
        guard line.location != NSNotFound else { return false }
        return NSIntersectionRange(range, line).length > 0
    }

    /// True for markup belonging to the line as a whole, so that putting the
    /// caret anywhere on that line brings it back.
    ///
    /// Everything else is an inline span and returns only when the caret is
    /// inside it. The split is what stops a sentence full of `**bold**` from
    /// dissolving into raw asterisks the moment it is clicked.
    public static func revealsWithItsLine(_ style: MarkdownDecoration.Style) -> Bool {
        switch style {
        case .frontmatter, .propertyLine, .comment, .codeBlock, .heading, .quoteLine,
             .table, .thematicBreak, .blockMath, .image, .agentGuideBoundary,
             // A definition *is* its line, and its `[^1]:` sits at the start
             // of it, where a caret arriving from the line above lands. A
             // reference definition is the same shape and reveals the same
             // way: its brackets and colon are both on that one line.
             .footnoteDefinition, .referenceDefinition:
            true
        // An embed owning its line is drawn as a block, so it behaves like one.
        case .wikiLink(let link):
            link.isEmbed
        case .listMarker, .bold, .italic, .strikethrough, .highlight, .inlineCode,
             .link, .tag, .inlineMath, .footnoteReference,
             // Two characters wide, so the caret is inside it only while
             // actually editing the escape.
             .escapedCharacter,
             // Nothing to reveal: it has no markup of its own. Answering
             // `true` would flip its reveal state as the caret crossed it,
             // which `RestyleScope` would have to restyle the line for.
             .listContinuation:
            false
        // Not really a reveal: this is the one style that is *applied* on the
        // caret's line rather than undone there. Riding the line rule is what
        // keeps it to the line being typed — an unclosed `*` left in a note
        // years ago must not italicise the rest of its line forever.
        case .pendingEmphasis:
            true
        }
    }

    /// Whether a caret or selection lies inside `range`, counting both edges.
    ///
    /// The edges matter: markup is collapsed to no width, so a click lands the
    /// caret *beside* a span far more often than within it, and a span that
    /// will not open from its own boundary is one the user cannot edit.
    public static func touches(_ range: NSRange, _ selection: NSRange) -> Bool {
        guard selection.location != NSNotFound else { return false }
        if selection.length > 0 { return NSIntersectionRange(range, selection).length > 0 }
        return selection.location >= range.location && selection.location <= NSMaxRange(range)
    }
}

/// The ranges no further pattern may match inside, kept sorted and merged.
///
/// Every construct found protects its own span, so by the time inline spans are
/// matched the set holds one entry per heading, list marker, quote marker and
/// code span in the note. Testing each new candidate against all of them in
/// turn made decoration quadratic in the size of the document, which is what
/// made a long note noticeably slower to type in than a short one. Union
/// membership is the only question ever asked of this set, so overlapping and
/// abutting ranges merge on the way in and a binary search answers it.
struct ProtectedRanges {
    private var ranges: [NSRange] = []

    init() {}

    /// True when `candidate` overlaps any protected range. Zero-length
    /// candidates never do, matching the intersection test this replaced.
    func intersects(_ candidate: NSRange) -> Bool {
        guard candidate.length > 0, !ranges.isEmpty else { return false }
        // The first range that could reach past the candidate's start.
        var low = 0
        var high = ranges.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(ranges[mid]) <= candidate.location { low = mid + 1 } else { high = mid }
        }
        guard low < ranges.count else { return false }
        return ranges[low].location < NSMaxRange(candidate)
    }

    mutating func insert(_ range: NSRange) {
        guard range.length > 0 else { return }
        var low = 0
        var high = ranges.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(ranges[mid]) < range.location { low = mid + 1 } else { high = mid }
        }
        // `low` is the first range that touches or follows the new one; absorb
        // every range it reaches, so the array stays disjoint and sorted.
        var start = range.location
        var end = NSMaxRange(range)
        var last = low
        while last < ranges.count, ranges[last].location <= end {
            start = min(start, ranges[last].location)
            end = max(end, NSMaxRange(ranges[last]))
            last += 1
        }
        ranges.replaceSubrange(low..<last, with: [
            NSRange(location: start, length: end - start),
        ])
    }

    mutating func insert(contentsOf newRanges: [NSRange]) {
        for range in newRanges { insert(range) }
    }
}

public enum LiveDecorator {

    /// Finds every construct worth styling. Emitted roughly outermost-first so a
    /// consumer applying attributes in order gets inner spans winning.
    public static func decorations(in source: String) -> [MarkdownDecoration] {
        let text = source as NSString
        var result: [MarkdownDecoration] = []

        // Code regions are computed first and everything else is excluded from
        // them, so `**not bold**` inside a fence stays literal.
        var protected = ProtectedRanges()

        if let fm = firstMatch(#"\A---\r?\n[\s\S]*?\n---"#, text) {
            result.append(MarkdownDecoration(range: fm, style: .frontmatter))
            result += PropertyLine.decorations(in: text, block: fm)
            protected.insert(fm)
        }

        for match in matches(#"(?m)^[ \t]*(```|~~~)[^\n]*\n[\s\S]*?^[ \t]*\1[ \t]*$"#, text, excluding: protected) {
            let language = languageOfFence(match, text)
            result.append(MarkdownDecoration(
                range: match, syntax: fenceSyntaxRanges(match, text), style: .codeBlock(language: language)
            ))
            protected.insert(match)
        }
        // An unterminated fence still needs protecting, or the rest of the file
        // gets styled as prose while the user is mid-typing a code block. Find
        // its opening independently: a greedy opening-to-EOF regex starts at
        // the first *completed* block and is then rejected as overlapping it.
        if let opening = matches(
            #"(?m)^[ \t]*(```|~~~)[^\n]*\n"#, text, excluding: protected
        ).first {
            let match = NSRange(
                location: opening.location, length: text.length - opening.location
            )
            result.append(MarkdownDecoration(
                range: match, syntax: [opening],
                style: .codeBlock(language: languageOfFence(match, text))
            ))
            protected.insert(match)
        }

        // Tables claim their lines whole: the editor draws a grid rather than
        // styling pipes, so nothing inside may be matched independently.
        for match in matches(tablePattern, text, excluding: protected) {
            guard let layout = parseTable(text.substring(with: match)) else { continue }
            result.append(MarkdownDecoration(range: match, style: .table(layout)))
            protected.insert(match)
        }

        // The agent-guide markers are claimed before the general comment
        // sweep, which would otherwise hide them as ordinary metadata and
        // leave the boundary invisible.
        for (marker, isEnd) in [(AgentGuide.markerStart, false), (AgentGuide.markerEnd, true)] {
            var searchStart = 0
            while searchStart < text.length {
                let found = text.range(
                    of: marker,
                    range: NSRange(location: searchStart, length: text.length - searchStart)
                )
                guard found.location != NSNotFound else { break }
                searchStart = NSMaxRange(found)
                guard !protected.intersects(found) else { continue }
                result.append(MarkdownDecoration(
                    range: found,
                    syntax: [found],
                    style: .agentGuideBoundary(isEnd: isEnd)
                ))
                protected.insert(found)
            }
        }

        // Comments are metadata, not visible prose. Keep them in the buffer
        // and reveal them on their line for editing, while shielding any
        // markdown-looking text inside from further decoration.
        //
        // Both spellings: `<!-- -->` is HTML's and `%% %%` is Obsidian's own,
        // which a vault written in Obsidian is full of and which showed here
        // as literal text with the percent signs and all. Both forms span
        // lines, because both are allowed to.
        // Obsidian's own form has two shapes and they are matched separately:
        // `%%` alone on a line opens a block comment that runs to the next
        // such line, while `%%…%%` inside a line is an inline one. Matching
        // one loose `%%[\s\S]*?%%` for both would let an inline comment leap
        // across lines and swallow the prose between two unrelated `%%` —
        // which prose about percentages really can contain.
        for match in matches(
            #"<!--[\s\S]*?-->"#
                + #"|(?m)^[ \t]*%%[ \t]*$[\s\S]*?^[ \t]*%%[ \t]*$"#
                + #"|%%[^\n]*?%%"#,
            text, excluding: protected
        ) {
            result.append(MarkdownDecoration(
                range: match,
                syntax: [match],
                style: .comment
            ))
            protected.insert(match)
        }

        // Block constructs are found *before* any inline span is protected.
        // Protection rejects a candidate that merely intersects a protected
        // range, so computing inline spans first would delete the heading on
        // `# The $h(t)$ model` (and on any heading holding code or math)
        // instead of just nesting inside it.
        let blocks = blockDecorations(text, protected: protected)
        result.append(contentsOf: blocks)

        // Marker characters themselves are off limits to inline matching, so a
        // task's `[ ]` can never be read as a link label.
        protected.insert(contentsOf: blocks.flatMap(\.syntax))

        // Block math before inline, so `$$x$$` is not read as two empty `$$`.
        for match in matches(#"\$\$[\s\S]+?\$\$"#, text, excluding: protected) {
            let inner = NSRange(location: match.location + 2, length: match.length - 4)
            guard inner.length > 0 else { continue }
            let latex = text.substring(with: inner)
            // Only `$$…$$` alone on its line becomes a drawn block. One sitting
            // mid-sentence has no line of its own to reserve, so it would be
            // painted over the surrounding prose.
            let style: MarkdownDecoration.Style = ownsItsLines(match, text)
                ? .blockMath(latex)
                : .inlineMath(latex)
            result.append(MarkdownDecoration(
                range: match,
                syntax: [NSRange(location: match.location, length: 2),
                         NSRange(location: NSMaxRange(match) - 2, length: 2)],
                style: style
            ))
            protected.insert(match)
        }

        // A double-backtick span, before the single one, which would otherwise
        // stop at the first backtick inside it. This is how a code span holds
        // a backtick of its own: ``a ` b``.
        for match in matches(#"``[^\n]+?``"#, text, excluding: protected) {
            result.append(MarkdownDecoration(
                range: match,
                syntax: [NSRange(location: match.location, length: 2),
                         NSRange(location: NSMaxRange(match) - 2, length: 2)],
                style: .inlineCode
            ))
            protected.insert(match)
        }

        for match in matches(#"`[^`\n]+`"#, text, excluding: protected) {
            result.append(MarkdownDecoration(
                range: match,
                syntax: [NSRange(location: match.location, length: 1),
                         NSRange(location: NSMaxRange(match) - 1, length: 1)],
                style: .inlineCode
            ))
            protected.insert(match)
        }

        // Inline math. Requires non-space just inside the delimiters so prices
        // ("$5 to $10") are not mistaken for math.
        for match in matches(#"\$(?![\s$])((?:[^$\n]|\\\$)+?)(?<![\s\\])\$"#, text, excluding: protected) {
            let inner = NSRange(location: match.location + 1, length: match.length - 2)
            guard inner.length > 0 else { continue }
            result.append(MarkdownDecoration(
                range: match,
                syntax: [NSRange(location: match.location, length: 1),
                         NSRange(location: NSMaxRange(match) - 1, length: 1)],
                style: .inlineMath(text.substring(with: inner))
            ))
            protected.insert(match)
        }

        // Block constructs were already collected above, before inline spans
        // were protected; collecting them again here would emit every heading
        // and list marker twice.
        // Backslash escapes, last of the protections and immediately before
        // inline matching. The order is load-bearing in both directions.
        //
        // After maths and code, because their contents are literal and full of
        // backslashes that are not markdown escapes at all: reading `\,` and
        // `\frac` in `$$…$$` as escapes protected them, which stopped the
        // block matching, and the LaTeX was left in the note as text. The cost
        // is that `\`` does not stop a code span from opening, which
        // CommonMark says it should; that is a far smaller wrong than losing
        // every formula.
        //
        // Before emphasis and links, which is the whole point.
        //
        // Protecting the pair is what does the work. Every inline matcher
        // already excludes protected ranges, so one scan here stops `\*`,
        // `\_`, `\[`, `\`` and the rest from opening anything, rather than
        // each pattern having to grow a lookbehind that would still be wrong
        // for `\\*`.
        //
        // Left to right and non-overlapping is also what makes `\\*` correct:
        // the escaped backslash is matched first and consumes both characters,
        // leaving the `*` free to emphasise, which is what CommonMark says.
        var escapes: [NSRange] = []
        for match in matches(#"\\[!-/:-@\[-`{-~]"#, text, excluding: protected) {
            result.append(MarkdownDecoration(
                range: match,
                syntax: [NSRange(location: match.location, length: 1)],
                style: .escapedCharacter
            ))
            protected.insert(match)
            escapes.append(match)
        }

        result.append(contentsOf: inlineDecorations(text, protected: protected, escapes: escapes))
        return result
    }

    // MARK: - Tables

    /// A pipe row, a delimiter row carrying at least one dash, then any number
    /// of further pipe rows. A row in a Windows note ends in `\r\n`, and the
    /// `\r` is the break's: matched as the row's, it stopped the next row.
    private static let tablePattern = #"""
    (?m)^[ \t]*\|[^\n]*\n[ \t]*\|(?=[^\n]*-)[ \t:\-|]+\|?[ \t]*(?:\r?\n[ \t]*\|[^\r\n]*)*
    """#

    /// Splits a matched table into cells. Returns nil when the delimiter row
    /// does not line up, which means it was not a table after all.
    ///
    /// Everything is measured in UTF-16 offsets from the start of `source`,
    /// because that is what the editor has to work with: a decoration range in
    /// the document, plus a caret somewhere inside it.
    static func parseTable(_ source: String) -> TableLayout? {
        let text = source as NSString
        let lines = contentLines(of: text)
        guard lines.count >= 2 else { return nil }

        // Fully trimmed, unlike a content cell: `splitRow` leaves one trailing
        // blank on a cell so a typed space has somewhere to live, and the
        // delimiter row is the one row that is never typed into.
        let delimiters = splitRow(text, lines[1])
            .map { $0.text.trimmingCharacters(in: .whitespaces) }
        guard !delimiters.isEmpty,
              delimiters.allSatisfy({
                  $0.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil
              })
        else { return nil }

        let alignments: [MDColumnAlignment] = delimiters.map { cell in
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): .center
            case (false, true): .trailing
            default: .leading
            }
        }

        let contentRows = [lines[0]] + lines.dropFirst(2)
        let split = contentRows.map { splitRow(text, $0) }
        return TableLayout(
            rows: split.map { $0.map { unescapePipes($0.text) } },
            alignments: alignments,
            rawRows: split.map { $0.map(\.text) },
            cellRanges: split.map { $0.map(\.range) },
            rowRanges: contentRows,
            delimiterRange: lines[1],
            sourceLength: text.length
        )
    }

    /// The non-blank lines of `text`, terminators excluded.
    private static func contentLines(of text: NSString) -> [NSRange] {
        var result: [NSRange] = []
        var location = 0
        while location < text.length {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            var content = line
            while content.length > 0 {
                let character = text.character(at: NSMaxRange(content) - 1)
                guard character == 10 || character == 13 else { break }
                content.length -= 1
            }
            if !text.substring(with: content).trimmingCharacters(in: .whitespaces).isEmpty {
                result.append(content)
            }
            let next = NSMaxRange(line)
            guard next > location else { break }
            location = next
        }
        return result
    }

    /// `| a | b |` to `["a", "b"]`, each with the range its text occupies.
    ///
    /// Obsidian writes `\|` for a literal pipe inside a cell, so that escape
    /// has to survive the split: an escaped pipe is not a cell boundary. The
    /// text keeps its backslash here, because unescaping changes the length
    /// and the range has to stay a description of what is in the file.
    static func splitRow(_ text: NSString, _ line: NSRange) -> [(text: String, range: NSRange)] {
        var boundaries: [Int] = []
        var escaped = false
        var index = line.location
        while index < NSMaxRange(line) {
            let character = text.character(at: index)
            if escaped {
                escaped = false
            } else if character == 92 {
                escaped = true
            } else if character == 124 {
                boundaries.append(index)
            }
            index += 1
        }

        var spans: [NSRange] = []
        var cursor = line.location
        for pipe in boundaries {
            spans.append(NSRange(location: cursor, length: pipe - cursor))
            cursor = pipe + 1
        }
        spans.append(NSRange(location: cursor, length: NSMaxRange(line) - cursor))

        func isBlank(_ range: NSRange) -> Bool {
            text.substring(with: range).trimmingCharacters(in: .whitespaces).isEmpty
        }
        // A well-formed row is bracketed by pipes, which leaves an empty span
        // at each end.
        if let first = spans.first, isBlank(first) { spans.removeFirst() }
        if spans.count > 1, let last = spans.last, isBlank(last) { spans.removeLast() }

        return spans.map { span in
            let trimmed = trimming(text, span)
            return (text.substring(with: trimmed), trimmed)
        }
    }

    /// `span` with its padding removed. An all-blank span collapses onto the
    /// position just inside its leading pad, which is where typing into an
    /// empty cell should land: `| x |`, not `|x  |`.
    ///
    /// Leading blanks all go, but only *one* trailing blank does, and that
    /// asymmetry is the point. A cell's range is where its caret is allowed to
    /// be, so trimming the whole trailing run put the space at the end of
    /// `| foo |` outside the cell: pressing space typed it into the file and
    /// then had nowhere to put the caret, so the grid redrew identically and
    /// the space looked as though it had been swallowed. One space is the pad
    /// this writes; a second is content, and the reader has to be able to see
    /// it land.
    private static func trimming(_ text: NSString, _ span: NSRange) -> NSRange {
        var start = span.location
        var end = NSMaxRange(span)
        while start < end {
            let character = text.character(at: start)
            guard character == 32 || character == 9 else { break }
            start += 1
        }
        if end > start {
            let character = text.character(at: end - 1)
            if character == 32 || character == 9 { end -= 1 }
        }
        if start == end, span.length > 0 {
            return NSRange(location: min(span.location + 1, NSMaxRange(span)), length: 0)
        }
        return NSRange(location: start, length: end - start)
    }

    private static func unescapePipes(_ cell: String) -> String {
        guard cell.contains("\\") else { return cell }
        var result = ""
        var escaped = false
        for character in cell {
            if escaped {
                result.append(character == "|" ? "|" : character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        if escaped { result.append("\\") }
        return result
    }

    /// True when nothing but whitespace shares the construct's first and last lines.
    private static func ownsItsLines(_ range: NSRange, _ text: NSString) -> Bool {
        let lines = text.lineRange(for: range)
        let before = text.substring(with: NSRange(
            location: lines.location, length: range.location - lines.location
        ))
        let after = text.substring(with: NSRange(
            location: NSMaxRange(range), length: NSMaxRange(lines) - NSMaxRange(range)
        ))
        return before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Block constructs

    private static func blockDecorations(
        _ text: NSString, protected initial: ProtectedRanges
    ) -> [MarkdownDecoration] {
        // A local copy, as `inlineDecorations` keeps: a setext heading has to
        // protect its underline from the thematic break that would otherwise
        // claim it.
        var protected = initial
        var result: [MarkdownDecoration] = []

        // Treat a marker-only line as a provisional heading while it is being
        // typed. CommonMark needs a following space and content, but waiting
        // for the first title character makes the editor visibly jump from
        // body text to H1. This also lets successive # characters preview H1,
        // H2, and so on immediately; "#tag" remains ordinary tag syntax.
        for match in matches(
            #"(?m)^(#{1,6})(?:[ \t]+.*)?$"#, text, excluding: protected
        ) {
            let line = text.substring(with: match)
            let level = line.prefix { $0 == "#" }.count
            // Hide the hashes and the space that follows them.
            var syntaxLength = level
            while syntaxLength < line.count,
                  line[line.index(line.startIndex, offsetBy: syntaxLength)] == " " {
                syntaxLength += 1
            }
            var syntax = [NSRange(location: match.location, length: syntaxLength)]
            // A closing sequence is decoration, not content: `## x ##` is the
            // heading "x". It has to be preceded by a space, or `x#` in a
            // heading would lose its hash.
            if let closing = firstMatch(#"[ \t]+#+[ \t]*$"#, line as NSString) {
                syntax.append(NSRange(
                    location: match.location + closing.location, length: closing.length
                ))
            }
            // A heading with no title keeps its hashes, as Obsidian does:
            // hiding them would leave a blank line drawn as a heading.
            var title = IndexSet(integersIn: match.location..<NSMaxRange(match))
            for range in syntax { title.remove(integersIn: range.location..<NSMaxRange(range)) }
            let hasTitle = title.contains {
                let unit = text.character(at: $0)
                return unit != 0x20 && unit != 0x09
            }
            if !hasTitle { syntax = [] }
            result.append(MarkdownDecoration(
                range: match, syntax: syntax, style: .heading(level: level)
            ))
        }

        result.append(contentsOf: quoteDecorations(text, protected: protected))

        // Setext headings and thematic breaks are decided before list
        // markers, because `- - -` matches both: a rule's line is protected
        // here, and a bullet is what it became the moment the caret landed on
        // it, the marker pass having claimed the line once the rule stopped
        // hiding it.
        // Setext headings: text with `===` under it is an H1 and text with
        // `---` under it an H2. That is CommonMark, so it is what Obsidian
        // shows, and without it a note written that way loses its headings and
        // gains a rule across the page.
        //
        // Before the thematic break, which would otherwise claim the same
        // `---`. CommonMark gives setext precedence for exactly this reason.
        //
        // One deliberate divergence: a single `-` is a valid underline to
        // CommonMark, and honouring that would turn the line above into a
        // heading the instant you typed the `-` of a list item, on every list
        // started under a paragraph. Two are required.
        for match in matches(#"(?m)^[ \t]{0,3}(?:=+|--+)[ \t]*$"#, text, excluding: protected) {
            guard match.location > 0 else { continue }
            let underline = text.substring(with: match).trimmingCharacters(in: .whitespaces)
            let previous = text.lineRange(for: NSRange(location: match.location - 1, length: 0))
            let content = text.substring(with: previous)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // The content has to be an ordinary paragraph line. A blank line
            // means the `---` is a rule, and a line that opens a block of its
            // own is that block, not a heading waiting for an underline.
            guard !content.isEmpty else { continue }
            // `<!--` is in the list because a comment is an HTML block, and
            // CommonMark does not let one carry a setext underline. Without it
            // a template whose blank line goes missing turns its own marker
            // into the heading: both lines then collapse, one as the comment
            // and one as the underline, and the note grows a tall empty band
            // where the rule should have been.
            let opensItsOwnBlock = #"^(?:#{1,6}(?:[ \t]|$)|>|[-*+](?:[ \t]|$)|\d+[.)](?:[ \t]|$)"#
                + #"|```|~~~|\||<!--|=+[ \t]*$|-+[ \t]*$)"#
            if firstMatch(opensItsOwnBlock, content as NSString) != nil { continue }

            let range = NSRange(
                location: previous.location,
                length: NSMaxRange(match) - previous.location
            )
            result.append(MarkdownDecoration(
                range: range,
                // The underline collapses the way any other block marker does,
                // and comes back when the caret is on either line.
                syntax: [match],
                style: .heading(level: underline.hasPrefix("=") ? 1 : 2)
            ))
            protected.insert(range)
        }

        for match in matches(#"(?m)^[ \t]*([-*_])(?:[ \t]*\1){2,}[ \t]*$"#, text, excluding: protected) {
            result.append(MarkdownDecoration(range: match, style: .thematicBreak))
            // Protected, or the list marker pass claims `- - -` as a bullet as
            // well, and the line turned into one the moment the caret revealed
            // it and the rule stopped hiding the dashes.
            protected.insert(match)
        }

        // Any single character between the brackets, not just ` `, `x` and
        // `X`: Obsidian puts a checkbox on every `- [c]` and carries the
        // character through for a theme to style, which is where the `[/]`,
        // `[-]` and `[>]` conventions come from. Narrowing it here made all of
        // those render as plain bullets, so a note full of half-done work
        // looked like a note full of prose.
        for match in matches(
            #"(?m)^[ \t]*([-*+]|\d+[.)])[ \t]+(\[[^\]\n]\][ \t]+)?"#, text, excluding: protected
        ) {
            let marker = text.substring(with: match)
            let leading = marker.prefix { $0 == " " || $0 == "\t" }
            // Two spaces or one tab per nesting level, which is what both
            // Obsidian and CommonMark produce.
            let depth = leading.reduce(0) { $0 + ($1 == "\t" ? 1 : 0) } + (leading.filter { $0 == " " }.count / 2)

            // Scanned rather than matched with `\[[ xX]\]`, for the same reason
            // quote markers are: this is once per list item, and building a
            // regular expression each time costs more than the whole document
            // scan that found the item.
            let kind: ListMarkerKind
            if let box = checkboxState(in: marker) {
                kind = .task(box)
            } else if marker.contains(where: \.isNumber) {
                kind = .ordered
            } else {
                kind = .bullet(shape: .forLevel(depth))
            }

            // The marker hides, indentation included: the editor redraws it as
            // a real bullet, checkbox or numeral, and positions it from the
            // paragraph indent rather than from leading whitespace.
            let visible = String(marker.dropFirst(leading.utf16.count))
            let semanticLength = visible
                .trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
            let revealRange = NSRange(
                location: match.location + leading.utf16.count,
                length: semanticLength
            )
            // The marker and the single space that separates it from the item,
            // and no more of the run than that. A collapsed space takes no
            // width, so hiding the whole run meant a second space moved
            // nothing: the caret stood still and the item never shifted, while
            // the file gained a character. What is left over is ordinary
            // whitespace and renders as itself.
            let hidden = min(
                leading.utf16.count + semanticLength + 1, match.length
            )
            result.append(MarkdownDecoration(
                range: match,
                syntax: [NSRange(location: match.location, length: hidden)],
                revealRange: revealRange,
                style: .listMarker(kind: kind, depth: depth)
            ))
        }

        result.append(contentsOf: listContinuations(text, protected: protected, blocks: result))

        return result
    }

    /// The lines that carry on a list item without starting one.
    ///
    /// Run last, so it can see every other block construct found on this pass
    /// and decline the lines they own: `- item` followed by `# Heading` is a
    /// heading, not the rest of the bullet. Fences, tables and frontmatter are
    /// already in `protected` by the time `blockDecorations` runs, so those
    /// need no special case; `$$` is found *after* this and so does.
    ///
    /// A blank line ends the run. CommonMark would let an indented paragraph
    /// after one still belong to the item, but that needs the item's content
    /// column rather than "is there a list above", and the ragged rendering
    /// this exists to fix is the hard-wrapped case.
    private static func listContinuations(
        _ text: NSString, protected: ProtectedRanges, blocks: [MarkdownDecoration]
    ) -> [MarkdownDecoration] {
        var markerDepths: [Int: Int] = [:]
        var claimed: Set<Int> = []
        for block in blocks {
            let line = text.lineRange(for: NSRange(location: block.range.location, length: 0))
            if case let .listMarker(_, depth) = block.style {
                markerDepths[line.location] = depth
            } else {
                // Every other block style owns its line outright.
                var scan = block.range.location
                let end = max(NSMaxRange(block.range), block.range.location + 1)
                while scan < end, scan <= text.length {
                    let covered = text.lineRange(for: NSRange(location: scan, length: 0))
                    claimed.insert(covered.location)
                    guard NSMaxRange(covered) > scan else { break }
                    scan = NSMaxRange(covered)
                }
            }
        }

        var result: [MarkdownDecoration] = []
        var depth: Int?
        var location = 0
        while location < text.length {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            defer {
                location = NSMaxRange(line) > location ? NSMaxRange(line) : text.length
            }

            if let found = markerDepths[line.location] {
                depth = found
                continue
            }
            guard let active = depth else { continue }

            var body = line
            while body.length > 0, isNewline(text.character(at: NSMaxRange(body) - 1)) {
                body.length -= 1
            }
            let source = text.substring(with: body)
            let stripped = source.trimmingCharacters(in: .whitespaces)
            guard !stripped.isEmpty,
                  !claimed.contains(line.location),
                  !protected.intersects(body),
                  !stripped.hasPrefix("$$")
            else {
                depth = nil
                continue
            }
            result.append(MarkdownDecoration(range: body, style: .listContinuation(depth: active)))
        }
        return result
    }

    // MARK: - Block quotes and callouts

    /// Groups contiguous `>` lines into blocks, then describes each line in
    /// terms of the block around it.
    ///
    /// Per *line* rather than per block because the editor's unit of drawing is
    /// the layout fragment, and a fragment is one paragraph. Grouping still has
    /// to happen first: a line cannot know whether it rounds the top of a
    /// callout, sits in its middle, or closes it without seeing its neighbours.
    private static func quoteDecorations(
        _ text: NSString, protected: ProtectedRanges
    ) -> [MarkdownDecoration] {
        var runs: [[NSRange]] = []
        var run: [NSRange] = []

        var location = 0
        while location < text.length {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            if markerRange(inQuoteLine: line, text) != nil {
                run.append(line)
            } else if !run.isEmpty {
                runs.append(run)
                run = []
            }
            let next = NSMaxRange(line)
            guard next > location else { break }
            location = next
        }
        if !run.isEmpty { runs.append(run) }

        var result: [MarkdownDecoration] = []
        for lines in runs {
            let span = NSRange(
                location: lines[0].location,
                length: NSMaxRange(lines[lines.count - 1]) - lines[0].location
            )
            guard !protected.intersects(span) else { continue }

            // Only the block's opening line can declare a callout, and it
            // applies to every line beneath it.
            var callout: (kind: CalloutKind?, raw: String, title: String, syntax: NSRange)?
            if let marker = markerRange(inQuoteLine: lines[0], text) {
                callout = calloutHeader(after: marker, in: lines[0], text)
            }

            for (index, line) in lines.enumerated() {
                guard let marker = markerRange(inQuoteLine: line, text) else { continue }
                let edge: QuoteEdge
                if lines.count == 1 { edge = .only }
                else if index == 0 { edge = .first }
                else if index == lines.count - 1 { edge = .last }
                else { edge = .middle }

                var syntax = [marker]
                var title: String?
                var isCalloutHeaderLine = false
                if let callout {
                    if index == 0 {
                        // `[!note]-` is markup, but the title beside it is
                        // prose and stays visible.
                        syntax.append(callout.syntax)
                        title = callout.title
                        isCalloutHeaderLine = true
                    }
                }

                // A list or heading written after the `>` markers. Never on a
                // callout's header line, where `[!kind]` has already claimed
                // what follows the marker.
                var nested: QuotedBlock?
                if !isCalloutHeaderLine,
                   let found = quotedBlock(after: marker, in: line, text) {
                    nested = found.block
                    syntax.append(found.syntax)
                }

                result.append(MarkdownDecoration(
                    range: line,
                    syntax: syntax,
                    style: .quoteLine(QuoteLine(
                        depth: depth(ofMarker: marker, text),
                        edge: edge,
                        callout: callout?.kind,
                        rawCallout: callout?.raw,
                        title: title,
                        nested: nested
                    ))
                ))
            }
        }
        return result
    }

    /// A list marker or ATX heading sitting just after a quote's `>` markers.
    ///
    /// Scanned by hand for the same reason `markerRange` is: this runs on
    /// every line of every quote in the document, and building a regular
    /// expression per line costs more than the whole scan that found it.
    ///
    /// Returns the block *and* the range of the markup that introduces it, so
    /// the caller can collapse it exactly as the unquoted forms are collapsed.
    private static func quotedBlock(
        after marker: NSRange, in line: NSRange, _ text: NSString
    ) -> (block: QuotedBlock, syntax: NSRange)? {
        let start = NSMaxRange(marker)
        var end = NSMaxRange(line)
        while end > start, isNewline(text.character(at: end - 1)) { end -= 1 }
        guard start < end else { return nil }

        // Indentation *inside* the quote is what nests the list, so it is
        // measured from where the quote's own markers stop rather than from
        // the start of the line.
        var index = start
        var spaces = 0
        var tabs = 0
        while index < end, isBlank(text.character(at: index)) {
            if text.character(at: index) == UInt16(9) { tabs += 1 } else { spaces += 1 }
            index += 1
        }
        guard index < end else { return nil }

        if text.character(at: index) == UInt16(35) {  // "#"
            var level = 0
            while index < end, text.character(at: index) == UInt16(35), level < 6 {
                level += 1
                index += 1
            }
            // CommonMark wants a space after the hashes; without one this is a
            // tag, not a heading.
            guard index < end, isBlank(text.character(at: index)) else { return nil }
            while index < end, isBlank(text.character(at: index)) { index += 1 }
            return (.heading(level: level), NSRange(location: start, length: index - start))
        }

        let depth = tabs + spaces / 2
        let bulletStart = index
        let character = text.character(at: index)
        let isBullet = character == UInt16(45) || character == UInt16(42) || character == UInt16(43)
        var isOrdered = false
        if !isBullet {
            var digits = 0
            while index < end, isDigit(text.character(at: index)) {
                digits += 1
                index += 1
            }
            guard digits > 0, index < end else { return nil }
            let delimiter = text.character(at: index)
            guard delimiter == UInt16(46) || delimiter == UInt16(41) else { return nil }
            isOrdered = true
        }
        index += 1
        // A marker with nothing after it is not a list item, it is a stray
        // character; `- ` needs its space exactly as it does outside a quote.
        guard index < end, isBlank(text.character(at: index)) else { return nil }
        while index < end, isBlank(text.character(at: index)) { index += 1 }

        var kind: ListMarkerKind = isOrdered ? .ordered : .bullet(shape: .forLevel(depth))
        if !isOrdered {
            let rest = NSRange(location: bulletStart, length: end - bulletStart)
            if let box = checkboxState(in: text.substring(with: rest)) {
                kind = .task(box)
                // The box is markup too, so the collapsed run has to reach
                // past it or `[ ]` is left sitting beside the drawn checkbox.
                if let boxEnd = checkboxEnd(from: index, limit: end, text) {
                    index = boxEnd
                }
            }
        }
        let syntax = NSRange(location: start, length: index - start)
        // The marker as written, without the indentation before it: the same
        // form `.listMarker` positions its glyph from.
        let marker = text.substring(
            with: NSRange(location: bulletStart, length: NSMaxRange(syntax) - bulletStart)
        )
        return (.list(kind: kind, depth: depth, marker: marker), syntax)
    }

    /// Where `[ ] ` ends, starting from the first character after the bullet.
    private static func checkboxEnd(from start: Int, limit: Int, _ text: NSString) -> Int? {
        var index = start
        guard index < limit, text.character(at: index) == UInt16(91) else { return nil }  // "["
        index += 1
        guard index < limit else { return nil }
        index += 1
        guard index < limit, text.character(at: index) == UInt16(93) else { return nil }  // "]"
        index += 1
        guard index < limit, isBlank(text.character(at: index)) else { return nil }
        while index < limit, isBlank(text.character(at: index)) { index += 1 }
        return index
    }

    private static func isDigit(_ character: unichar) -> Bool {
        character >= UInt16(48) && character <= UInt16(57)
    }

    private static func isNewline(_ character: unichar) -> Bool {
        character == UInt16(10) || character == UInt16(13)
    }

    /// The `> ` (or `>>`, `> > `) prefix of a quote line, or nil for prose.
    ///
    /// Scanned by hand rather than matched with `^[ \t]*(?:>[ \t]?)+`, because
    /// this runs on every line of the document and `range(of:options:)` builds
    /// a fresh `NSRegularExpression` on every call. Quote detection alone was
    /// most of the cost of decorating a long note.
    private static func markerRange(inQuoteLine line: NSRange, _ text: NSString) -> NSRange? {
        guard line.length > 0 else { return nil }
        let end = NSMaxRange(line)
        var index = line.location
        while index < end, isBlank(text.character(at: index)) { index += 1 }
        guard index < end, text.character(at: index) == UInt16(62) else { return nil }  // ">"
        while index < end, text.character(at: index) == UInt16(62) {
            index += 1
            // One optional space or tab per marker, exactly as the pattern's
            // `[ \t]?` allows — never two, or `>  indented` would lose a space.
            if index < end, isBlank(text.character(at: index)) { index += 1 }
        }
        return NSRange(location: line.location, length: index - line.location)
    }

    private static func isBlank(_ character: unichar) -> Bool {
        character == UInt16(32) || character == UInt16(9)
    }

    /// Whether a list marker carries a `[ ]`, `[x]` or `[X]` box, and whether
    /// it is ticked. Nil when the marker is a plain bullet or numeral.
    /// The state written in a task's brackets, or nil when there are none.
    ///
    /// Any single character counts, as it does in Obsidian. The brackets have
    /// to be immediately adjacent, which is what keeps a link label like
    /// `[a]` from being read as a task.
    private static func checkboxState(in marker: String) -> TaskState? {
        let source = marker as NSString
        guard source.length >= 3 else { return nil }
        for index in 0...(source.length - 3) where source.character(at: index) == UInt16(91) {
            guard source.character(at: index + 2) == UInt16(93) else { continue }
            let inner = source.character(at: index + 1)
            // A newline between brackets is not a task, it is a broken line.
            guard inner != UInt16(10), inner != UInt16(13) else { continue }
            guard let scalar = Unicode.Scalar(inner) else { continue }
            return TaskState(marker: Character(scalar))
        }
        return nil
    }

    private static func depth(ofMarker marker: NSRange, _ text: NSString) -> Int {
        max(1, text.substring(with: marker).count(where: { $0 == ">" }))
    }

    /// Parses `[!warning]- Some title` sitting just after a quote marker.
    private static func calloutHeader(
        after marker: NSRange, in line: NSRange, _ text: NSString
    ) -> (kind: CalloutKind?, raw: String, title: String, syntax: NSRange)? {
        let bodyStart = NSMaxRange(marker)
        let bodyLength = NSMaxRange(line) - bodyStart
        guard bodyLength > 0 else { return nil }
        let body = text.substring(with: NSRange(location: bodyStart, length: bodyLength))

        // The trailing `+`/`-` is Obsidian's fold state. Heft does not fold
        // yet, but the character is still markup and must not be shown.
        guard let match = body.range(
            of: #"^\[!([A-Za-z][A-Za-z0-9_-]*)\][+-]?[ \t]*"#, options: .regularExpression
        ) else { return nil }

        let header = String(body[match])
        guard let name = header.range(of: #"[A-Za-z][A-Za-z0-9_-]*"#, options: .regularExpression)
        else { return nil }
        let raw = String(header[name])

        let title = String(body[match.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            CalloutKind.parse(raw), raw, title,
            NSRange(location: bodyStart, length: (header as NSString).length)
        )
    }

    // MARK: - Inline constructs

    /// Unclosed `*`/`**`/`_`/`__` runs, one per line at most.
    ///
    /// Hand-scanned rather than matched, because the pattern would have to
    /// reach to the end of the line and `matches(_:excluding:)` rejects any
    /// candidate that so much as touches a protected range — which a line
    /// holding one code span would.
    private static func pendingEmphasis(
        _ text: NSString, protected: ProtectedRanges, closedDelimiters: Set<Int>
    ) -> [MarkdownDecoration] {
        let asterisk = UInt16(42)
        let underscore = UInt16(95)
        var result: [MarkdownDecoration] = []

        var location = 0
        while location < text.length {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            var end = NSMaxRange(line)
            while end > line.location, isNewline(text.character(at: end - 1)) { end -= 1 }

            var index = line.location
            while index < end {
                let character = text.character(at: index)
                guard character == asterisk || character == underscore else {
                    index += 1
                    continue
                }
                var runEnd = index
                while runEnd < end, text.character(at: runEnd) == character { runEnd += 1 }
                let length = runEnd - index
                defer { index = runEnd }

                // `***` is ambiguous mid-typing and three-deep emphasis is rare
                // enough that guessing wrong is worse than doing nothing.
                guard length == 1 || length == 2 else { continue }
                // A closed span starts or ends here, so this delimiter is not open.
                guard !closedDelimiters.contains(index) else { continue }
                guard !protected.intersects(NSRange(location: index, length: length)) else { continue }

                // Must open: something has to follow, and not a space — which
                // is also what keeps a `* ` list marker and a lone `5 * 3` out.
                guard runEnd < end else { continue }
                let next = text.character(at: runEnd)
                guard !isBlank(next), next != character else { continue }

                let previous: UInt16? = index > line.location ? text.character(at: index - 1) : nil
                // `_` never opens inside a word, so `snake_case` is a name and
                // not the start of an emphasis span. A single `*` follows the
                // same rule, because the closed-span grammar does: `5*3` can
                // never close, so it must not style either.
                if let previous, character == underscore || length == 1 {
                    guard !isWordCharacter(previous), previous != character else { continue }
                }
                if let previous, character == asterisk, previous == asterisk { continue }
                // A run followed by punctuation opens only after a space or
                // more punctuation, as in CommonMark: `word**,` is not the
                // start of anything.
                if isPunctuation(next), let previous, !isBlank(previous), !isPunctuation(previous) {
                    continue
                }

                result.append(MarkdownDecoration(
                    range: NSRange(location: index, length: end - index),
                    style: .pendingEmphasis(level: length)
                ))
                break
            }

            let next = NSMaxRange(line)
            guard next > location else { break }
            location = next
        }
        return result
    }

    /// How two reference labels are compared.
    ///
    /// CommonMark matches labels case-insensitively and treats any run of
    /// whitespace as one space, so `[Read More]` finds `[read   more]:`. Doing
    /// it any other way makes a link silently fail to resolve over a capital
    /// letter, which reads as the feature being broken.
    public static func referenceKey(_ label: String) -> String {
        label
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// GFM's end-of-link rule: trailing punctuation is not part of a URL,
    /// and a closing bracket counts only when something inside the URL
    /// opened it, so the paren ending "(see https://example.com)" is not
    /// swallowed by the link.
    private static func trimmingLinkTail(_ url: String) -> String {
        var body = url
        while let last = body.last {
            if ".,;:!?\"'".contains(last) { body.removeLast(); continue }
            if last == ")" || last == "]" {
                let open: Character = last == ")" ? "(" : "["
                if body.filter({ $0 == open }).count < body.filter({ $0 == last }).count {
                    body.removeLast()
                    continue
                }
            }
            break
        }
        return body
    }

    private static func isWordCharacter(_ character: unichar) -> Bool {
        (character >= UInt16(48) && character <= UInt16(57))
            || (character >= UInt16(65) && character <= UInt16(90))
            || (character >= UInt16(97) && character <= UInt16(122))
    }

    private static func isPunctuation(_ character: UInt16) -> Bool {
        guard let scalar = UnicodeScalar(character) else { return false }
        return CharacterSet.punctuationCharacters.union(.symbols).contains(scalar)
    }

    private static func inlineDecorations(
        _ text: NSString, protected initial: ProtectedRanges, escapes: [NSRange] = []
    ) -> [MarkdownDecoration] {
        var result: [MarkdownDecoration] = []
        var protected = initial

        func wrapped(_ pattern: String, _ markerLength: Int, _ style: MarkdownDecoration.Style) {
            for match in matches(pattern, text, excluding: protected) {
                result.append(MarkdownDecoration(
                    range: match,
                    syntax: [NSRange(location: match.location, length: markerLength),
                             NSRange(location: NSMaxRange(match) - markerLength, length: markerLength)],
                    style: style
                ))
            }
        }

        // `***x***` is strong *and* emphasis. Before the double, which would
        // otherwise take the first two asterisks and strand the third inside
        // the span it made.
        for match in matches(#"\*\*\*(?=\S)([^\n]+?)(?<=\S)\*\*\*"#, text, excluding: protected) {
            let syntax = [
                NSRange(location: match.location, length: 3),
                NSRange(location: NSMaxRange(match) - 3, length: 3),
            ]
            // Two decorations over one range: the styler adds a font trait per
            // decoration, so bold and italic compose rather than replace.
            result.append(MarkdownDecoration(range: match, syntax: syntax, style: .bold))
            result.append(MarkdownDecoration(range: match, syntax: syntax, style: .italic))
            protected.insert(match)
        }

        wrapped(#"\*\*(?=\S)([^\n]+?)(?<=\S)\*\*"#, 2, .bold)
        wrapped(#"(?<![*\w])\*(?=[^\s*])([^\n*]+?)(?<=[^\s*])\*(?![*\w])"#, 1, .italic)
        wrapped(#"(?<![_\w])_(?=\S)([^\n_]+?)(?<=\S)_(?![_\w])"#, 1, .italic)
        // Emphasis while it is still being typed. `**bold**` only styled once
        // the closing pair arrived, so text stayed plain until the span was
        // finished; Obsidian styles from the opening delimiter.
        //
        // Every closed span has already been matched above, so a delimiter
        // that no closed span starts or ends on is an open one. The closer
        // counts too: `**bold**,` ends in a run followed by something that is
        // not a space, which is exactly what an opener looks like.
        let closedDelimiters = Set(result.flatMap { decoration -> [Int] in
            switch decoration.style {
            case .bold: [decoration.range.location, NSMaxRange(decoration.range) - 2]
            case .italic: [decoration.range.location, NSMaxRange(decoration.range) - 1]
            default: []
            }
        })
        result.append(contentsOf: pendingEmphasis(text, protected: protected, closedDelimiters: closedDelimiters))

        wrapped(#"~~(?=\S)([^\n]+?)(?<=\S)~~"#, 2, .strikethrough)
        // The colour emoji after `==` is markup too: hidden with the
        // markers, so `==🔴word==` reads as a red `word`.
        for match in matches(#"==(?=\S)([^\n]+?)(?<=\S)=="#, text, excluding: protected) {
            var syntax = [NSRange(location: match.location, length: 2),
                          NSRange(location: NSMaxRange(match) - 2, length: 2)]
            let color = HighlightColor.leading(in: text, at: match.location + 2)
            if let color, match.length > 4 + color.length {
                syntax.insert(NSRange(location: match.location + 2, length: color.length), at: 1)
            }
            result.append(MarkdownDecoration(range: match, syntax: syntax, style: .highlight(color?.color)))
        }

        // Wikilinks and embeds. The alias marker `Target|` is hidden too, so the
        // reader sees just the alias, as Obsidian does.
        for match in matches(#"!?\[\[[^\]\n]+\]\]"#, text, excluding: protected) {
            let raw = text.substring(with: match)
            let isEmbed = raw.hasPrefix("!")
            let openLength = isEmbed ? 3 : 2
            var syntax = [
                NSRange(location: match.location, length: openLength),
                NSRange(location: NSMaxRange(match) - 2, length: 2),
            ]

            let bodyStart = match.location + openLength
            let bodyLength = match.length - openLength - 2
            let body = text.substring(with: NSRange(location: bodyStart, length: bodyLength))

            if let pipe = body.firstIndex(of: "|") {
                let prefix = body.distance(from: body.startIndex, to: pipe) + 1
                syntax.append(NSRange(location: bodyStart, length: prefix))
            }

            let link = WikiLinkParser.links(in: raw).first
                ?? WikiLink(target: body, isEmbed: isEmbed)
            result.append(MarkdownDecoration(
                range: match, syntax: syntax, style: .wikiLink(link)
            ))
            protected.insert(match)
        }

        // Footnotes before links, because `[^1]` is a bracket pair a looser
        // link matcher would be entitled to. Definitions before references,
        // because `[^1]:` opening a line is a definition and not a reference
        // that happens to be followed by a colon.
        //
        // The reference pattern's `(?!:)` is defence in depth rather than the
        // thing that separates them: a definition is matched and protected
        // first, so removing the lookahead changes nothing today, which
        // mutation confirms. It is kept because that is a property of the
        // ordering, not of the pattern.
        for match in matches(#"(?m)^[ \t]*\[\^([^\]\s]+)\]:"#, text, excluding: protected) {
            let raw = text.substring(with: match)
            guard let open = raw.range(of: "[^"), let close = raw.range(of: "]:") else { continue }
            let label = String(raw[open.upperBound..<close.lowerBound])
            let openStart = match.location + raw.distance(from: raw.startIndex, to: open.lowerBound)
            result.append(MarkdownDecoration(
                range: match,
                // `[^` and `]:` hide; the label stays, so a definition still
                // reads as the numbered note it is rather than as a stray
                // paragraph that happens to sit at the bottom of the file.
                syntax: [
                    NSRange(location: openStart, length: 2),
                    NSRange(location: match.location + match.length - 2, length: 2),
                ],
                style: .footnoteDefinition(label: label)
            ))
            protected.insert(match)
        }

        for match in matches(#"\[\^([^\]\s]+)\](?!:)"#, text, excluding: protected) {
            let raw = text.substring(with: match)
            let label = String(raw.dropFirst(2).dropLast())
            result.append(MarkdownDecoration(
                range: match,
                syntax: [
                    NSRange(location: match.location, length: 2),
                    NSRange(location: NSMaxRange(match) - 1, length: 1),
                ],
                style: .footnoteReference(label: label)
            ))
            protected.insert(match)
        }

        // Reference link definitions, and the labels they define.
        //
        // Two passes, and the only construct here that needs them: `[label]`
        // on its own is a link when something defines that label further down
        // the file and an ordinary bracketed aside when nothing does, so the
        // definitions all have to be in hand before a single reference can be
        // read. Collected here rather than in a separate walk because the
        // matcher already runs top to bottom over the whole text.
        //
        // Before the autolink matcher, or the URL in `[a]: https://example.com`
        // is claimed as a bare autolink and the definition is left in pieces.
        //
        // The single-line form only. CommonMark lets a definition put its URL
        // or title on following lines; nobody writes that by hand, and the
        // matcher here works line by line.
        var references: [String: String] = [:]
        for match in matches(
            #"(?m)^[ \t]{0,3}\[([^\^\]\n][^\]\n]*)\]:[ \t]*(\S+)(?:[ \t]+(?:"[^"\n]*"|'[^'\n]*'|\([^)\n]*\)))?[ \t]*$"#,
            text, excluding: protected
        ) {
            let raw = text.substring(with: match)
            guard let open = raw.range(of: "["), let close = raw.range(of: "]:") else { continue }
            let label = String(raw[open.upperBound..<close.lowerBound])
            let rest = raw[close.upperBound...].trimmingCharacters(in: .whitespaces)
            let destination = String(rest.prefix { !$0.isWhitespace })
            guard !destination.isEmpty else { continue }
            references[Self.referenceKey(label)] = destination
            let openStart = match.location + raw.distance(from: raw.startIndex, to: open.lowerBound)
            let closeStart = match.location + raw.distance(from: raw.startIndex, to: close.lowerBound)
            result.append(MarkdownDecoration(
                range: match,
                // `[` and `]:` hide; the label and the URL stay, because a
                // definition whose URL was hidden could not be checked or
                // corrected without revealing the line first.
                syntax: [
                    NSRange(location: openStart, length: 1),
                    NSRange(location: closeStart, length: 2),
                ],
                style: .referenceDefinition(label: label)
            ))
            protected.insert(match)
        }

        // Images before links: `![alt](x.png)` contains a valid link match, and
        // whichever runs first claims the range.
        for match in matches(#"!\[([^\]\n]*)\]\(([^)\n]+)\)"#, text, excluding: protected) {
            let raw = text.substring(with: match)
            guard let close = raw.range(of: "](") else { continue }
            let alt = String(raw[raw.index(raw.startIndex, offsetBy: 2)..<close.lowerBound])
            let source = String(raw[close.upperBound...].dropLast())
            result.append(MarkdownDecoration(
                range: match, syntax: [match], style: .image(source: source, alt: alt)
            ))
            protected.insert(match)
        }

        for (match, label) in linkCandidates(text, protected: protected, escapes: escapes) {
            // Length of the label alone, excluding the opening bracket, so the
            // trailing `](url)` range starts exactly on the `]`.
            let labelLength = label.length
            let destination = text.substring(with: NSRange(
                location: NSMaxRange(label) + 2, length: NSMaxRange(match) - NSMaxRange(label) - 3
            ))
            result.append(MarkdownDecoration(
                range: match,
                syntax: [
                    NSRange(location: match.location, length: 1),
                    NSRange(location: match.location + 1 + labelLength,
                            length: match.length - labelLength - 1),
                ],
                style: .link(destination: destination)
            ))
            protected.insert(match)
        }

        // The three reference forms, once the definitions are known. All
        // three resolve to an ordinary `.link`, so colouring, clicking and
        // every rendered view work on them without knowing they were ever
        // written this way.
        //
        // Full `[text][label]` first, then collapsed `[label][]`, then the
        // shortcut `[label]`. Longest first, because the shorter patterns are
        // prefixes of the longer ones: matching the shortcut first would take
        // the `[text]` out of `[text][label]` and leave `[label]` behind as
        // prose.
        // Skipped entirely when nothing was defined. An optimisation, not a
        // rule: each form below checks its own label against the table, so
        // running the loops on an empty table would find nothing anyway.
        if !references.isEmpty {
            for match in matches(#"\[([^\]\n]+)\]\[([^\]\n]+)\]"#, text, excluding: protected) {
                let raw = text.substring(with: match)
                guard let split = raw.range(of: "]["),
                      let destination = references[
                          Self.referenceKey(String(raw[split.upperBound...].dropLast()))
                      ] else { continue }
                let textLength = raw.distance(from: raw.index(after: raw.startIndex), to: split.lowerBound)
                result.append(MarkdownDecoration(
                    range: match,
                    syntax: [
                        NSRange(location: match.location, length: 1),
                        NSRange(location: match.location + 1 + textLength,
                                length: match.length - textLength - 1),
                    ],
                    style: .link(destination: destination)
                ))
                protected.insert(match)
            }

            for match in matches(#"\[([^\]\n]+)\]\[\]"#, text, excluding: protected) {
                let raw = text.substring(with: match)
                let label = String(raw.dropFirst().prefix { $0 != "]" })
                guard let destination = references[Self.referenceKey(label)] else { continue }
                result.append(MarkdownDecoration(
                    range: match,
                    syntax: [
                        NSRange(location: match.location, length: 1),
                        NSRange(location: match.location + 1 + label.utf16.count, length: 3),
                    ],
                    style: .link(destination: destination)
                ))
                protected.insert(match)
            }

            // The shortcut form is the one that could swallow prose, so it
            // is the strictest: only a label something actually defines, and
            // never one holding a bracket or a newline. `- [ ]` survives
            // because nothing defines a single space.
            for match in matches(#"\[([^\]\n]+)\](?![\[(:])"#, text, excluding: protected) {
                let raw = text.substring(with: match)
                let label = String(raw.dropFirst().dropLast())
                guard let destination = references[Self.referenceKey(label)] else { continue }
                result.append(MarkdownDecoration(
                    range: match,
                    syntax: [
                        NSRange(location: match.location, length: 1),
                        NSRange(location: NSMaxRange(match) - 1, length: 1),
                    ],
                    style: .link(destination: destination)
                ))
                protected.insert(match)
            }
        }

        // Autolinks, after the bracketed form so `[label](url)` keeps its own
        // decoration and the URL inside it is already protected. Both forms
        // matter because both are how a URL actually reaches a note: pasted,
        // with nobody stopping to wrap it in brackets first.
        //
        // `<https://x>` is CommonMark; a bare `https://x` is the GFM
        // extension. Neither hides anything in the bare case, so the URL stays
        // on screen exactly as typed and only gains colour and a click.
        for match in matches(#"<[A-Za-z][A-Za-z0-9+.\-]{1,31}:[^<>\s]*>"#, text, excluding: protected) {
            let raw = text.substring(with: match)
            result.append(MarkdownDecoration(
                range: match,
                syntax: [
                    NSRange(location: match.location, length: 1),
                    NSRange(location: NSMaxRange(match) - 1, length: 1),
                ],
                style: .link(destination: String(raw.dropFirst().dropLast()))
            ))
            protected.insert(match)
        }

        for match in matches(#"https?://[^\s<>]+"#, text, excluding: protected) {
            let body = trimmingLinkTail(text.substring(with: match))
            // A scheme with nothing after it is not a link, however much it
            // looks like the start of one.
            guard let scheme = body.range(of: "://"), scheme.upperBound < body.endIndex else {
                continue
            }
            let range = NSRange(location: match.location, length: (body as NSString).length)
            result.append(MarkdownDecoration(range: range, style: .link(destination: body)))
            protected.insert(range)
        }

        // An email in angle brackets is CommonMark's other autolink, and a
        // bare one is GFM's. Neither carries a scheme, so the pattern above
        // cannot see them; the destination gets `mailto:` so the link opens a
        // composer rather than being handed to the browser as a path.
        for match in matches(#"<[^\s<>@]+@[^\s<>@.]+\.[^\s<>@]+>"#, text, excluding: protected) {
            let address = String(text.substring(with: match).dropFirst().dropLast())
            result.append(MarkdownDecoration(
                range: match,
                syntax: [
                    NSRange(location: match.location, length: 1),
                    NSRange(location: NSMaxRange(match) - 1, length: 1),
                ],
                style: .link(destination: "mailto:\(address)")
            ))
            protected.insert(match)
        }

        for match in matches(
            #"(?<![\w.+-])[\w.+-]+@[\w-]+(?:\.[\w-]+)*\.[A-Za-z]{2,}"#, text, excluding: protected
        ) {
            let address = text.substring(with: match)
            result.append(MarkdownDecoration(
                range: match, style: .link(destination: "mailto:\(address)")
            ))
            protected.insert(match)
        }

        // GFM's `www.` autolink. No scheme is typed, so one is supplied.
        for match in matches(#"(?<![\w.@/-])www\.[^\s<>]+"#, text, excluding: protected) {
            let body = trimmingLinkTail(text.substring(with: match))
            guard body.count > "www.".count else { continue }
            let range = NSRange(location: match.location, length: (body as NSString).length)
            result.append(MarkdownDecoration(
                range: range, style: .link(destination: "https://\(body)")
            ))
            protected.insert(range)
        }

        // Obsidian's third case, beyond GFM: a bare host ending in a two- to
        // four-letter top-level domain, linked only when a slash follows. So
        // `example.com/docs` is a link and `example.com`, `Note.md` and
        // `Heft.app` on their own are not. The same rule, false positives
        // included, because a vault has to read the same in both editors.
        for match in matches(
            #"(?<![\w.@/-])[A-Za-z0-9][A-Za-z0-9.\-]*\.[A-Za-z]{2,4}/[^\s<>]*"#, text, excluding: protected
        ) {
            let body = trimmingLinkTail(text.substring(with: match))
            let range = NSRange(location: match.location, length: (body as NSString).length)
            result.append(MarkdownDecoration(
                range: range, style: .link(destination: "https://\(body)")
            ))
            protected.insert(range)
        }

        for match in matches(#"(?<![\w/&])#[A-Za-z][\w/-]*"#, text, excluding: protected) {
            result.append(MarkdownDecoration(range: match, style: .tag))
        }

        return result
    }

    // MARK: - Regex helpers

    private static var cache: [String: NSRegularExpression] = [:]
    private static let cacheLock = NSLock()

    private static func regex(_ pattern: String) -> NSRegularExpression {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let hit = cache[pattern] { return hit }
        // Patterns are literals in this file; a failure is a programmer error.
        let made = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        cache[pattern] = made
        return made
    }

    /// `[label](url)` spans, with the label's range.
    ///
    /// Unlike every other inline construct, a link's label may hold backslash
    /// escapes: a page title with brackets in it is written as `[\[Shop\]
    /// Sale](url)`, and CommonMark and Obsidian read that as a link. So the
    /// escapes inside a label do not disqualify it, where the generic matcher
    /// rejects anything touching a protected range. An escaped opening
    /// bracket, or anything else protected, still does.
    private static func linkCandidates(
        _ text: NSString, protected: ProtectedRanges, escapes: [NSRange]
    ) -> [(match: NSRange, label: NSRange)] {
        let full = NSRange(location: 0, length: text.length)
        return regex(#"\[((?:\\.|[^\]\\\n])*)\]\(([^)\n]+)\)"#)
            .matches(in: text as String, range: full)
            .compactMap { result in
                let match = result.range
                let label = result.range(at: 1)
                let outside = [
                    NSRange(location: match.location, length: label.location - match.location),
                    NSRange(location: NSMaxRange(label), length: NSMaxRange(match) - NSMaxRange(label)),
                ]
                guard !outside.contains(where: protected.intersects) else { return nil }
                var position = label.location
                while position < NSMaxRange(label) {
                    if let escape = escapes.first(where: { NSLocationInRange(position, $0) }) {
                        position = NSMaxRange(escape)
                        continue
                    }
                    if protected.intersects(NSRange(location: position, length: 1)) { return nil }
                    position += 1
                }
                return (match, label)
            }
    }

    private static func matches(
        _ pattern: String, _ text: NSString, excluding: ProtectedRanges = ProtectedRanges()
    ) -> [NSRange] {
        let full = NSRange(location: 0, length: text.length)
        return regex(pattern).matches(in: text as String, range: full)
            .map(\.range)
            .filter { !excluding.intersects($0) }
    }

    private static func firstMatch(_ pattern: String, _ text: NSString) -> NSRange? {
        matches(pattern, text).first
    }

    private static func languageOfFence(_ range: NSRange, _ text: NSString) -> String? {
        let firstLineEnd = text.range(of: "\n", options: [], range: range)
        guard firstLineEnd.location != NSNotFound else { return nil }
        let header = text.substring(with: NSRange(
            location: range.location, length: firstLineEnd.location - range.location
        ))
        // `\r` too: a Windows note's break is `\r\n`, and `swift\r` is no language.
        let language = header.trimmingCharacters(in: CharacterSet(charactersIn: " \t`~\r"))
        return language.isEmpty ? nil : language
    }

    /// The opening fence line and the closing fence, which live mode hides.
    private static func fenceSyntaxRanges(_ range: NSRange, _ text: NSString) -> [NSRange] {
        var syntax = openingFenceSyntaxRange(range, text).map { [$0] } ?? []
        if let lastNewline = lastIndexOfNewline(in: range, text) {
            syntax.append(NSRange(location: lastNewline, length: NSMaxRange(range) - lastNewline))
        }
        return syntax
    }

    private static func openingFenceSyntaxRange(_ range: NSRange, _ text: NSString) -> NSRange? {
        let firstLineEnd = text.range(of: "\n", options: [], range: range)
        guard firstLineEnd.location != NSNotFound else { return nil }
        return NSRange(
            location: range.location,
            length: firstLineEnd.location - range.location + 1
        )
    }

    private static func lastIndexOfNewline(in range: NSRange, _ text: NSString) -> Int? {
        let found = text.range(of: "\n", options: .backwards, range: range)
        return found.location == NSNotFound ? nil : found.location
    }
}
