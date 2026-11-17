#if os(macOS)
import AppKit
#else
import ImageIO
import UIKit
#endif
import HeftCore
import SwiftUI

/// Everything the renderer needs to turn a link or an embed into something
/// concrete on disk.
struct RenderContext {
    let index: VaultIndex
    let current: NoteRef?
    let vaultRoot: URL?
    /// Mirrors the vault's Obsidian setting; see `ObsidianSettings`.
    var strictLineBreaks: Bool = false
    /// Bold and italic in their own colours.
    var colorfulFormatting: Bool = false
    /// The face headings are set in.
    var headingFont: AppearancePreferences.HeadingFont = .system
    /// A bar in the level's colour beside each heading.
    var headingBars: Bool = false
    /// The frontmatter as plain YAML instead of the properties table.
    var propertiesAsText: Bool = false
    /// The properties table folded to its heading.
    var propertiesFolded: Bool = false
    /// Decides code's fill, highlights and callouts; the colours below are
    /// already resolved through it.
    var palette: AppearancePreferences.ColorPalette = .vivid
    /// User-customisable via the Appearance settings pane; default to the
    /// same values `AppearanceSettings` falls back to when nothing is set.
    var accentColor: NSColor = StyleDefaults.accentColor
    var linkColor: NSColor = StyleDefaults.accentColor
    var tagColor: NSColor = StyleDefaults.accentColor
    var codeColor: NSColor = StyleDefaults.codeColor
    var boldColor: NSColor = StyleDefaults.boldColor
    var italicColor: NSColor = StyleDefaults.italicColor
    /// h1 through h6, in order.
    var headingColors: [NSColor] = StyleDefaults.headingColors
    /// Which version of the pictures on disk this context draws. Read when
    /// the context is built, so one built after a figure was replaced differs
    /// from the one before and every view holding it draws again.
    var imageGeneration: Int = ImageCache.generation

    /// - Parameter level: 1-based heading level, as written in Markdown (h1…h6+).
    func headingColor(_ level: Int) -> NSColor {
        let index = min(max(level, 1), headingColors.count) - 1
        return headingColors[index]
    }
    /// The appearance the surface is actually drawn in.
    ///
    /// System colours are dynamic, and resolving one *outside* a drawing
    /// context picks whatever `NSAppearance.current` happens to be, which is
    /// nothing in particular during a restyle. That is how typeset formulae
    /// ended up painted in the dark-mode label colour on a light page: the
    /// colour is baked into the rendered image, so the mistake is permanent.
    /// Anything whose colour gets flattened into a bitmap goes through
    /// `resolved(_:)` first.
    var appearance: NSAppearance?

    /// The appearance a SwiftUI view is being drawn in.
    ///
    /// SwiftUI does not set `NSAppearance.current` while it evaluates a body,
    /// so a context built there has to be told, or every colour baked into an
    /// image by that view is resolved against whatever was last current.
    static func appearance(for scheme: ColorScheme) -> NSAppearance? {
        #if os(macOS)
        NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        #else
        UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        #endif
    }

    func resolved(_ color: NSColor) -> NSColor {
        guard let appearance else { return color.usingColorSpace(.sRGB) ?? color }
        var out = color
        appearance.performAsCurrentDrawingAppearance {
            out = color.usingColorSpace(.sRGB) ?? color
        }
        return out
    }

    func resolve(_ link: WikiLink) -> NoteRef? { index.resolve(link, from: current) }

    /// Resolves a standard markdown path (`![](x.png)`) which may be vault-
    /// relative, note-relative, absolute, or a remote URL.
    func resolveResource(_ source: String) -> URL? {
        guard let decoded = source.removingPercentEncoding ?? Optional(source) else { return nil }
        if let url = URL(string: decoded), url.scheme != nil, url.scheme != "file" { return url }
        guard let vaultRoot else { return nil }

        if decoded.hasPrefix("/") { return URL(fileURLWithPath: decoded) }

        let noteDirectory = current?.url.deletingLastPathComponent() ?? vaultRoot
        let candidates = [
            noteDirectory.appendingPathComponent(decoded),
            vaultRoot.appendingPathComponent(decoded),
        ]
        for candidate in candidates
        where FileManager.default.fileExists(atPath: candidate.standardizedFileURL.path) {
            return candidate.standardizedFileURL
        }
        // Last resort: match on filename alone, which is how Obsidian finds
        // attachments that have since been moved to another folder.
        let name = (decoded as NSString).lastPathComponent
        return index.allFiles.first { $0.url.lastPathComponent == name }?.url
    }
}

/// A fragment of one line of text. Inline math is an image that has to sit
/// *inside* the flow of a sentence, which `AttributedString` cannot express, so
/// runs are concatenated into a SwiftUI `Text` instead.
enum InlineRun {
    case styled(AttributedString)
    case math(NSImage)
}

/// A paragraph is a run of styled text interrupted by things that cannot live
/// inside an `AttributedString`: images, transclusions and display math.
enum ParagraphPiece: Identifiable {
    case text([InlineRun])
    case image(url: URL, width: CGFloat?, height: CGFloat?, alt: String)
    case mathBlock(NSImage, latex: String)
    case noteEmbed(NoteRef)
    case brokenEmbed(String)

    var id: String {
        switch self {
        case .text(let runs):
            "t:" + runs.map {
                switch $0 {
                case .styled(let s): String(s.characters.prefix(24))
                case .math: "⟨math⟩"
                }
            }.joined()
        case .image(let url, _, _, _): "i:\(url.path)"
        case .mathBlock(_, let latex): "m:\(latex)"
        case .noteEmbed(let ref): "n:\(ref.relativePath)"
        case .brokenEmbed(let name): "b:\(name)"
        }
    }
}

enum InlineText {

    /// Internal URL scheme used to route clicks in rendered text back into the
    /// app. Real `http(s)` links keep their own destination and open normally.
    private static func heftURL(target: String) -> URL? {
        var components = URLComponents()
        components.scheme = "heft"
        components.host = "follow"
        components.queryItems = [URLQueryItem(name: "target", value: target)]
        return components.url
    }

    /// The URL for a whole link, heading and block id included.
    ///
    /// Every caller wants this one. `heftURL(target:)` takes a bare string and
    /// the live surface passed `link.target` to it, which silently dropped the
    /// `#Heading` and landed every sectioned link on line one while the
    /// rendered preview, which composed the string first, jumped correctly.
    static func heftURL(_ link: WikiLink) -> URL? {
        heftURL(target: linkTarget(link))
    }

    static func pieces(
        _ inlines: [MDInline],
        context: RenderContext,
        baseFont: Font = Theme.body,
        mathPointSize: CGFloat = Theme.bodySize,
        fontScale: CGFloat = 1
    ) -> [ParagraphPiece] {
        var pieces: [ParagraphPiece] = []
        var runs: [InlineRun] = []
        var buffer = AttributedString()

        func sealBuffer() {
            if !buffer.characters.isEmpty {
                runs.append(.styled(buffer))
                buffer = AttributedString()
            }
        }
        func flush() {
            sealBuffer()
            if !runs.isEmpty {
                pieces.append(.text(runs))
                runs = []
            }
        }

        func append(_ list: [MDInline], _ style: Style) {
            for inline in list {
                switch inline {
                case .text(let s):
                    buffer += styled(s, style, baseFont, context: context)

                case .emphasis(let c):
                    append(c, style.with(italic: true))
                case .strong(let c):
                    append(c, style.with(bold: true))
                case .strikethrough(let c):
                    append(c, style.with(strike: true))
                case .highlight(let c, let color):
                    append(c, style.with(highlight: true, highlightColor: color))

                case .code(let s):
                    var run = AttributedString(s)
                    run.font = Theme.mono(scale: fontScale)
                    run.backgroundColor = Color(nsColor: Palette.codeFill(context.palette))
                    run.foregroundColor = Color(nsColor: context.codeColor)
                    if let link = style.link { run.link = link }
                    buffer += run

                case .link(let destination, let children):
                    let url = destination.flatMap { URL(string: $0) }
                    append(children, style.with(link: url, color: Color(nsColor: context.linkColor)))

                case .wikiLink(let link):
                    let resolved = context.resolve(link)
                    let url = heftURL(link)
                    let linkColor = resolved == nil
                        ? Color(nsColor: context.linkColor.withAlphaComponent(0.55))
                        : Color(nsColor: context.linkColor)
                    append(
                        [.text(link.displayText)],
                        style.with(link: url, color: linkColor)
                    )

                case .image(let source, let alt):
                    if let source, let url = context.resolveResource(source) {
                        flush()
                        let wanted = ImageEmbed.markdownAlt(alt)
                        pieces.append(.image(
                            url: url, width: wanted.width.map { CGFloat($0) },
                            height: wanted.height.map { CGFloat($0) }, alt: wanted.alt
                        ))
                    } else {
                        buffer += styled(alt.isEmpty ? "🖼︎" : alt, style, baseFont, context: context)
                    }

                case .embed(let link):
                    flush()
                    pieces.append(embedPiece(link, context: context))

                case .math(let latex, let display):
                    let rendered = MathRenderer.image(
                        latex: latex,
                        fontSize: display ? mathPointSize + 3 : mathPointSize,
                        // Through `resolved`, like every other colour that
                        // gets flattened into a bitmap. Passed raw, the
                        // dynamic `.textColor` resolved against whatever
                        // `NSAppearance.current` happened to be during the
                        // restyle — which is nothing in particular — and baked
                        // the dark-mode colour into formulae on a light page.
                        color: context.resolved(.textColor),
                        display: display
                    )
                    guard let rendered else {
                        // Unparseable LaTeX (often just mid-typing): show the
                        // source rather than dropping the content.
                        buffer += styled(
                            display ? "$$\(latex)$$" : "$\(latex)$",
                            style.with(highlight: false),
                            Theme.mono(scale: fontScale),
                            context: context
                        )
                        continue
                    }
                    if display {
                        flush()
                        pieces.append(.mathBlock(rendered, latex: latex))
                    } else {
                        sealBuffer()
                        runs.append(.math(rendered))
                    }

                case .tag(let name):
                    var run = AttributedString("#\(name)")
                    run.font = baseFont
                    run.foregroundColor = Color(nsColor: context.tagColor)
                    // Square-cornered, unlike the live surface's rounded
                    // pill: an `AttributedString` background is a plain
                    // rectangle, and the only way round that is to break the
                    // tag out into its own view, which would take it out of
                    // the text flow and stop the paragraph wrapping through
                    // it.
                    run.backgroundColor = Color(nsColor: context.tagColor)
                        .opacity(Theme.tagBackgroundOpacity)
                    buffer += run

                case .softBreak:
                    // Obsidian's default renders a single newline as a break.
                    buffer += AttributedString(context.strictLineBreaks ? " " : "\n")
                case .lineBreak:
                    buffer += AttributedString("\n")
                }
            }
        }

        append(inlines, Style())
        flush()
        return pieces
    }

    /// Renders `[[Target#Heading]]` back into the string form the model parses,
    /// so the click handler can re-resolve it without carrying extra state.
    private static func linkTarget(_ link: WikiLink) -> String {
        var s = link.target
        if let blockID = link.blockID { s += "#^\(blockID)" }
        else if let heading = link.heading { s += "#\(heading)" }
        return s
    }

    private static func embedPiece(_ link: WikiLink, context: RenderContext) -> ParagraphPiece {
        guard let ref = context.resolve(link) else { return .brokenEmbed(link.target) }
        switch ref.kind {
        case .image:
            return .image(
                url: ref.url,
                width: link.embedWidth.map(CGFloat.init),
                height: link.embedHeight.map(CGFloat.init),
                alt: link.alias ?? ref.name
            )
        case .markdown:
            return .noteEmbed(ref)
        default:
            return .brokenEmbed(ref.name)
        }
    }

    // MARK: - Styling

    private struct Style {
        var bold = false
        var italic = false
        var strike = false
        var highlight = false
        /// Nil for a plain highlight, in the theme's default colour.
        var highlightColor: HighlightColor?
        var link: URL?
        var color: Color?

        func with(
            bold: Bool? = nil, italic: Bool? = nil, strike: Bool? = nil,
            highlight: Bool? = nil, highlightColor: HighlightColor? = nil, link: URL? = nil, color: Color? = nil
        ) -> Style {
            var copy = self
            if let bold { copy.bold = bold }
            if let italic { copy.italic = italic }
            if let strike { copy.strike = strike }
            if let highlight { copy.highlight = highlight }
            if let highlightColor { copy.highlightColor = highlightColor }
            if let link { copy.link = link }
            if let color { copy.color = color }
            return copy
        }
    }

    private static func styled(
        _ string: String,
        _ style: Style,
        _ baseFont: Font,
        context: RenderContext
    ) -> AttributedString {
        var run = AttributedString(string)
        var font = baseFont
        if style.bold { font = font.bold() }
        if style.italic { font = font.italic() }
        run.font = font
        if style.strike { run.strikethroughStyle = .single }
        if style.highlight {
            run.backgroundColor = Color(nsColor: Palette.highlightFill(style.highlightColor, context.palette))
        }
        if let color = style.color {
            run.foregroundColor = color
        } else if context.colorfulFormatting, style.bold {
            run.foregroundColor = Color(nsColor: context.boldColor)
        } else if context.colorfulFormatting, style.italic {
            run.foregroundColor = Color(nsColor: context.italicColor)
        }
        if let link = style.link { run.link = link }
        return run
    }
}

/// Small NSImage cache so scrolling a note with several embeds does not hit
/// the disk on every layout pass.
///
/// Each entry remembers the file's modification date and size, and a lookup
/// that finds them moved reloads. Keyed on the path alone, a figure exported
/// again with new numbers kept its first version until the app quit, even
/// through deleting the embed and writing it again.
enum ImageCache {
    static let shared = Store()

    /// Moves whenever `refreshChanged()` finds a cached picture replaced on
    /// disk, so a view that already drew it knows to draw again.
    static var generation: Int { shared.generation }

    static func image(at url: URL) -> NSImage? { shared.image(at: url) }

    @discardableResult
    static func refreshChanged() -> Bool { shared.refreshChanged() }

    /// An instance so a test can own one; the app uses `shared`.
    final class Store: @unchecked Sendable {
        private struct Stamp: Equatable {
            let modified: Date?
            let size: Int?
        }

        private struct Entry {
            let image: NSImage
            let stamp: Stamp
        }

        /// Locked because styling also runs off the main thread, as `NSCache`,
        /// which this replaced, never had to be.
        private let lock = NSLock()
        private var cache: [URL: Entry] = [:]
        private var current = 0

        var generation: Int { lock.withLock { current } }

        func image(at url: URL) -> NSImage? {
            guard url.isFileURL else { return nil }
            let stamp = Self.stamp(of: url)
            if let hit = lock.withLock({ cache[url] }), hit.stamp == stamp { return hit.image }
            #if os(macOS)
            let image = NSImage(contentsOf: url)
            #else
            let image = Self.decodedPicture(at: url)
            #endif
            lock.withLock {
                // Plain eviction, as for embeds: a vault's pictures are not
                // worth an LRU, only a bound.
                if cache.count >= 80 { cache.removeAll(keepingCapacity: true) }
                cache[url] = image.map { Entry(image: $0, stamp: stamp) }
            }
            return image
        }

        #if !os(macOS)
        /// A picture decoded once, at no more than 2048 pixels on its long
        /// side. `UIImage(contentsOfFile:)` decodes lazily and again for each
        /// draw, so a twelve-megapixel photo in a note was decoded over and
        /// over while the note scrolled and was typed in.
        private static func decodedPicture(at url: URL) -> NSImage? {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 2048,
                      kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary)
            else { return NSImage(contentsOfFile: url.path) }
            return NSImage(cgImage: picture)
        }
        #endif

        /// Drops every picture whose file changed or went away, and says
        /// whether there was one. A stat per cached file; called on vault
        /// disk events.
        @discardableResult
        func refreshChanged() -> Bool {
            let cached = lock.withLock { cache }
            let stale = cached.filter { Self.stamp(of: $0.key) != $0.value.stamp }.keys
            guard !stale.isEmpty else { return false }
            lock.withLock {
                for url in stale { cache[url] = nil }
                current += 1
            }
            return true
        }

        private static func stamp(of url: URL) -> Stamp {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            return Stamp(
                modified: attributes?[.modificationDate] as? Date,
                size: (attributes?[.size] as? NSNumber)?.intValue
            )
        }
    }
}

extension RenderContext {
    /// The built-in formatting colours as `palette` draws them, for a
    /// surface with no reader's choices to start from: the command line.
    mutating func applyBuiltInColors(_ palette: AppearancePreferences.ColorPalette) {
        self.palette = palette
        linkColor = Palette.followingAccent(accentColor, palette)
        tagColor = Palette.followingAccent(accentColor, palette)
        codeColor = Palette.code(palette, chosen: nil)
        boldColor = Palette.bold(palette)
        italicColor = Palette.italic(palette)
        headingColors = (1...6).map { Palette.heading($0, palette) }
    }
}
