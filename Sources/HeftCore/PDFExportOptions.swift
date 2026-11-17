import Foundation

/// What a PDF export should look like.
///
/// Pure and in the core so the settings can be round-tripped and tested
/// without a print system. The one that matters is `scalePercent`: everything
/// else is paper handling.
public struct PDFExportOptions: Equatable, Sendable, Codable {

    public enum Paper: String, CaseIterable, Sendable, Identifiable, Codable {
        case a4, letter, legal, tabloid
        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .a4: "A4"
            case .letter: "US Letter"
            case .legal: "US Legal"
            case .tabloid: "Tabloid"
            }
        }

        /// Portrait size in points, at the 72dpi the print system works in.
        public var size: (width: Double, height: Double) {
            switch self {
            case .a4: (595, 842)
            case .letter: (612, 792)
            case .legal: (612, 1008)
            case .tabloid: (792, 1224)
            }
        }
    }

    public enum Margin: String, CaseIterable, Sendable, Identifiable, Codable {
        case narrow, normal, wide
        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .narrow: "Narrow"
            case .normal: "Normal"
            case .wide: "Wide"
            }
        }

        /// White space from the paper's edge to the text, in points.
        ///
        /// Nothing below 28pt is offered, because the text view imposes a
        /// 28pt gutter of its own that no print margin can take back.
        public var points: Double {
            switch self {
            case .narrow: 28
            case .normal: 56
            case .wide: 84
            }
        }
    }

    /// What to do with the editor's colours on paper.
    public enum Colours: String, CaseIterable, Sendable, Identifiable, Codable {
        /// Exactly what the editor shows.
        case editor
        /// The same hues, darkened where they would be too pale on white.
        case paper
        /// No colour at all.
        case monochrome

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .editor: "Match the editor"
            case .paper: "Adjusted for paper"
            case .monochrome: "Black and white"
            }
        }
    }

    /// Which palette the built-in colours and the swatches are drawn in.
    ///
    /// The editor's choice by default. Muted is chosen for a screen read all
    /// day; on paper the vivid hues can be what someone wants, without
    /// switching the editor over and back for one export.
    public enum PaletteChoice: String, CaseIterable, Sendable, Identifiable, Codable {
        case editor, vivid, muted
        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .editor: "Same as editor"
            case .vivid: "Vivid"
            case .muted: "Muted"
            }
        }

        public func resolved(
            editor: AppearancePreferences.ColorPalette
        ) -> AppearancePreferences.ColorPalette {
            switch self {
            case .editor: editor
            case .vivid: .vivid
            case .muted: .muted
            }
        }
    }

    /// The face headings are printed in, the editor's by default.
    public enum HeadingFontChoice: String, CaseIterable, Sendable, Identifiable, Codable {
        case editor, system, newYork
        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .editor: "Same as editor"
            case .system: AppearancePreferences.HeadingFont.system.title
            case .newYork: AppearancePreferences.HeadingFont.newYork.title
            }
        }

        public func resolved(
            editor: AppearancePreferences.HeadingFont
        ) -> AppearancePreferences.HeadingFont {
            switch self {
            case .editor: editor
            case .system: .system
            case .newYork: .newYork
            }
        }
    }

    public var colours: Colours
    public var palette: PaletteChoice
    public var headingFont: HeadingFontChoice
    public var paper: Paper
    public var isLandscape: Bool
    public var margin: Margin
    /// The size body text is printed at, in points.
    ///
    /// Absolute, not a percentage of what the editor shows. A point is 1/72
    /// inch and the print system works in them, so 12pt here is 12pt on A4 on
    /// any Mac — no display, resolution or scale factor enters into it. Said
    /// as a percentage it was the same number, but it read as though it might
    /// depend on the screen, and it would have quietly changed meaning the day
    /// the editor gained a font-size setting.
    ///
    /// Everything else on the page scales with it: headings, code, tables,
    /// formulae and line spacing keep their relationship to the body.
    ///
    /// The default is **12**, against an editor that draws body text at 15.
    /// The editor's size is chosen to be read on a display at arm's length and
    /// is too big for A4 — a book sets its body around 10pt. At 15 the same
    /// note ran to four pages where Obsidian took three.
    public var bodyPointSize: Double
    /// Whether to put the note's filename at the top as a heading.
    public var includesTitle: Bool

    public static let bodySizeRange: ClosedRange<Double> = 7...20

    public init(
        colours: Colours = .paper,
        palette: PaletteChoice = .editor,
        headingFont: HeadingFontChoice = .editor,
        paper: Paper = .a4,
        isLandscape: Bool = false,
        margin: Margin = .normal,
        bodyPointSize: Double = 12,
        includesTitle: Bool = false
    ) {
        self.colours = colours
        self.palette = palette
        self.headingFont = headingFont
        self.paper = paper
        self.isLandscape = isLandscape
        self.margin = margin
        self.bodyPointSize = bodyPointSize.clamped(to: Self.bodySizeRange)
        self.includesTitle = includesTitle
    }

    /// How much the laid-out view has to shrink to put body text on paper at
    /// `bodyPointSize`, given the size the editor draws it at.
    ///
    /// Taking the editor's size as a *parameter* rather than a constant is
    /// what keeps the printed size honest: change what the editor draws, or
    /// let someone set it, and 12pt on paper is still 12pt.
    public func scale(forEditorBodySize editorBodySize: Double) -> Double {
        guard editorBodySize > 0 else { return 1 }
        return bodyPointSize / editorBodySize
    }

    /// The paper's size with the orientation applied.
    public var paperSize: (width: Double, height: Double) {
        let size = paper.size
        return isLandscape ? (size.height, size.width) : size
    }
}

extension Double {
    fileprivate func clamped(to range: ClosedRange<Double>) -> Double {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

extension PDFExportOptions {
    /// Decoded field by field, every one optional.
    ///
    /// The synthesised `Codable` requires all of them, so adding a single
    /// setting made every file written before it undecodable — and the
    /// fallback is the defaults, so everyone's remembered paper size, margin
    /// and text size would have silently reset the first time they exported
    /// after an update. A settings struct is a format, and a format has to
    /// tolerate being older than the code reading it.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = PDFExportOptions()
        self.init(
            colours: try container.decodeIfPresent(Colours.self, forKey: .colours)
                ?? defaults.colours,
            palette: try container.decodeIfPresent(PaletteChoice.self, forKey: .palette)
                ?? defaults.palette,
            headingFont: try container.decodeIfPresent(HeadingFontChoice.self, forKey: .headingFont)
                ?? defaults.headingFont,
            paper: try container.decodeIfPresent(Paper.self, forKey: .paper)
                ?? defaults.paper,
            isLandscape: try container.decodeIfPresent(Bool.self, forKey: .isLandscape)
                ?? defaults.isLandscape,
            margin: try container.decodeIfPresent(Margin.self, forKey: .margin)
                ?? defaults.margin,
            bodyPointSize: try container.decodeIfPresent(Double.self, forKey: .bodyPointSize)
                ?? defaults.bodyPointSize,
            includesTitle: try container.decodeIfPresent(Bool.self, forKey: .includesTitle)
                ?? defaults.includesTitle
        )
    }

    /// Round-tripped through JSON rather than a hand-written dictionary, so a
    /// field added later cannot be forgotten in one direction and silently
    /// stop being remembered.
    public var encoded: Data? { try? JSONEncoder().encode(self) }

    /// Decodes, falling back to the defaults for anything missing or corrupt:
    /// a settings file from an older version must not stop the export working.
    public init(decoding data: Data?) {
        guard let data else { self = PDFExportOptions(); return }
        guard let decoded = try? JSONDecoder().decode(Self.self, from: data) else {
            // A settings file written while this was still a percentage of the
            // editor's size. Converted rather than discarded, so nobody's
            // choice is silently thrown away by the rename.
            if let legacy = try? JSONDecoder().decode(LegacyScale.self, from: data) {
                self = PDFExportOptions(
                    paper: legacy.paper,
                    isLandscape: legacy.isLandscape,
                    margin: legacy.margin,
                    bodyPointSize: legacy.scalePercent / 100 * LegacyScale.editorBodySize,
                    includesTitle: legacy.includesTitle
                )
                return
            }
            self = PDFExportOptions()
            return
        }
        // Re-run through the initialiser so a hand-edited or stale file cannot
        // put an out-of-range scale into the print system.
        self = PDFExportOptions(
            colours: decoded.colours,
            palette: decoded.palette,
            headingFont: decoded.headingFont,
            paper: decoded.paper,
            isLandscape: decoded.isLandscape,
            margin: decoded.margin,
            bodyPointSize: decoded.bodyPointSize,
            includesTitle: decoded.includesTitle
        )
    }

    /// The shape settings were stored in before the size became absolute.
    private struct LegacyScale: Decodable {
        /// What the editor drew body text at when this format was written.
        static let editorBodySize: Double = 15

        let paper: Paper
        let isLandscape: Bool
        let margin: Margin
        let scalePercent: Double
        let includesTitle: Bool
    }
}
