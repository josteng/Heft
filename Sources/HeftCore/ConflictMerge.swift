import Foundation

/// What a note loses when iCloud picks between two versions of it, put back.
///
/// Two devices that wrote to one note without seeing each other's text leave
/// iCloud two versions and no common ancestor, so there is no telling a line
/// one side added from a line the other deleted. This therefore only ever
/// keeps: every line of the current note stays, and every line only the other
/// version has is added where it stood. A deletion coming back is one click
/// to reject; a line silently gone is what this exists to undo.
public enum ConflictMerge {

    /// `current` with what only `other` holds. Equal to `current` when the
    /// other version has nothing of its own.
    ///
    /// Two lines count as one where keeping both would only repeat the
    /// words: the same text checked off on one side, or the same line with
    /// more written after it. The checked and the longer one is kept.
    public static func combine(current: String, other: String) -> String {
        let ending = current.contains("\r\n") ? "\r" : ""
        // Split by hand rather than on Characters: `\r\n` is one Character.
        // The current note's lines keep their `\r`, so they go back as they were.
        let mine = current.components(separatedBy: "\n")
        let theirs = other.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n").map { $0 + ending }

        let present = Set(mine.map { Line($0).text })
        var checked = Set<String>()
        for line in theirs.map(Line.init) where line.isChecked { checked.insert(line.text) }

        var result: [String] = []
        var cursor = 0
        for hunk in NoteDiff.between(original: mine, proposed: theirs, context: 0).hunks {
            result.append(contentsOf: mine[cursor..<hunk.originalRange.lowerBound])
            result.append(contentsOf: weave(hunk.added, into: hunk.removed, present: present))
            cursor = hunk.originalRange.upperBound
        }
        result.append(contentsOf: mine[cursor...])

        return result.map { raw in
            let line = Line(raw)
            guard !line.isChecked, !line.text.isEmpty, checked.contains(line.text) else { return raw }
            return line.checkedOff
        }.joined(separator: "\n")
    }

    /// One stretch where the versions differ: all of `kept`, and the lines of
    /// `added` it lacks, each after the line it followed in its own version.
    private static func weave(_ added: [String], into kept: [String], present: Set<String>) -> [String] {
        var out = kept
        let descends = descending(added) ?? descending(kept) ?? false
        // Where the next line goes when nothing says better: after what the
        // line before it became, and at first after everything kept.
        var after: Int?
        for raw in added {
            let line = Line(raw)
            guard !line.text.isEmpty else { continue }
            if let same = out.firstIndex(where: { Line($0).text == line.text }) {
                after = same + 1
                continue
            }
            // Moved, not missing.
            if present.contains(line.text) { continue }
            if let longer = out.firstIndex(where: { line.isBegun(by: Line($0)) }) {
                out[longer] = raw
                after = longer + 1
                continue
            }
            if let shorter = out.firstIndex(where: { Line($0).isBegun(by: line) }) {
                after = shorter + 1
                continue
            }
            var place = after ?? out.count
            if let time = line.time, let next = out.firstIndex(where: {
                guard let other = Line($0).time else { return false }
                return descends ? other < time : other > time
            }) {
                place = next
            } else if line.time != nil, let last = out.lastIndex(where: { Line($0).time != nil }) {
                place = last + 1
            }
            out.insert(raw, at: place)
            after = place + 1
        }
        return out
    }

    /// Whether timed lines run newest first, as an inbox can; nil when there
    /// are not two different times to tell by.
    private static func descending(_ lines: [String]) -> Bool? {
        let times = lines.compactMap { Line($0).time }
        guard let first = times.first, let last = times.last, first != last else { return nil }
        return first > last
    }

    /// A line as the comparison sees it.
    private struct Line {
        let raw: String
        /// Without its indentation, list marker and checkbox.
        let text: String
        let isChecked: Bool
        private let hasMarker: Bool
        private let hasBox: Bool

        init(_ raw: String) {
            self.raw = raw
            var rest = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            var marker = false, box = false, checked = false
            if rest == "-" || rest == "*" || rest == "+" {
                marker = true
                rest = ""
            } else if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
                marker = true
                rest = rest.dropFirst(2)
                for (prefix, isChecked) in [("[ ]", false), ("[x]", true), ("[X]", true)]
                where rest.hasPrefix(prefix) {
                    box = true
                    checked = isChecked
                    rest = rest.dropFirst(3)
                }
            }
            text = rest.trimmingCharacters(in: .whitespaces)
            hasMarker = marker
            hasBox = box
            isChecked = checked
        }

        /// Minutes since midnight, for a line that starts with a time.
        var time: Int? {
            let parts = text.prefix { $0.isNumber || $0 == ":" }.split(separator: ":")
            guard hasMarker, parts.count == 2, parts[1].count == 2,
                  let hour = Int(parts[0]), let minute = Int(parts[1]), hour < 24, minute < 60
            else { return nil }
            return hour * 60 + minute
        }

        /// Whether this line is `other` with more written after it. Not for a
        /// word or two, which many different lines begin with.
        func isBegun(by other: Line) -> Bool {
            other.text.count >= 8 && text.count > other.text.count && text.hasPrefix(other.text)
        }

        var checkedOff: String {
            guard hasMarker else { return raw }
            if hasBox, let box = raw.range(of: "[ ]") { return raw.replacingCharacters(in: box, with: "[x]") }
            guard let space = raw.firstIndex(where: { "-*+".contains($0) }) else { return raw }
            var line = raw
            line.insert(contentsOf: " [x]", at: raw.index(after: space))
            return line
        }
    }
}
