import Foundation

/// `<br>` in a table cell: the only way to break a line inside one, and what
/// Obsidian writes for Shift-Return there.
///
/// The live surface draws it as a newline padded with zero-width characters
/// to the tag's own length, so an offset into a drawn cell is still an offset
/// into the file. The keys treat it as one character for the same reason.
public enum CellBreak {
    /// What Shift-Return types.
    public static let tag = "<br>"

    private static let pattern = try! NSRegularExpression(
        pattern: #"<br\s*/?>"#, options: .caseInsensitive
    )

    /// `<br>`, `<br/>` or `<br />`, in any case, and nothing else.
    public static func isTag(_ raw: String) -> Bool {
        let text = raw as NSString
        let whole = NSRange(location: 0, length: text.length)
        return pattern.firstMatch(in: raw, options: .anchored, range: whole)?.range == whole
    }

    /// Every tag in `range` of `text`, in order.
    public static func ranges(in text: NSString, within range: NSRange? = nil) -> [NSRange] {
        let scope = range ?? NSRange(location: 0, length: text.length)
        guard scope.length >= 4 else { return [] }
        return pattern.matches(in: text as String, range: scope).map(\.range)
    }

    /// The tag a caret at `caret` would delete or step over going `forward`
    /// or back, within one cell. A caret inside a tag counts as touching it:
    /// it can only get there by a click, and the tag draws as one break.
    public static func touching(
        _ caret: Int, forward: Bool, in text: NSString, cell: NSRange
    ) -> NSRange? {
        ranges(in: text, within: cell).first { tag in
            forward
                ? caret >= tag.location && caret < NSMaxRange(tag)
                : caret > tag.location && caret <= NSMaxRange(tag)
        }
    }

    /// The text a drawn cell shows in place of `tag`: a newline, then
    /// zero-width spaces to the tag's length.
    public static func drawn(length: Int) -> String {
        "\n" + String(repeating: "\u{200B}", count: max(0, length - 1))
    }
}
