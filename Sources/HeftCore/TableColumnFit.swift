import Foundation

/// How a table's columns share a width too narrow for all of them at their
/// natural size. Shared by the live surface and the rendered views, so a
/// table wraps its cells the same way in the editor and on a slide.
public enum TableColumnFit {
    /// Narrow columns stay legible; the overflow comes off the wide ones.
    public static let floorWidth: CGFloat = 64

    /// `natural` scaled down to fit `maxWidth`, or returned unchanged when it
    /// already fits.
    public static func fit(_ natural: [CGFloat], into maxWidth: CGFloat) -> [CGFloat] {
        let total = natural.reduce(0, +)
        guard total > maxWidth, total > 0 else { return natural }
        let scale = maxWidth / total
        var widths = natural.map { max(min($0, floorWidth), $0 * scale) }
        let corrected = widths.reduce(0, +)
        if corrected > maxWidth {
            widths = widths.map { $0 * (maxWidth / corrected) }
        }
        return widths
    }
}
