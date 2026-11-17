import AppKit
import SwiftUI
import HeftCore

/// User-chosen colours for the caret and checkboxes (accent), links, inline
/// code, and the two colourful-formatting hues (bold, italic). App-wide
/// rather than per-vault, and shared as a singleton rather than living on
/// `AppModel` so a change in one window's Settings pane repaints every open
/// window immediately, instead of only the window that made the change.
///
/// `nil` means "use the built-in default", which is what makes per-colour
/// reset-to-default possible without a second set of "is this customised"
/// flags.
final class AppearanceSettings: ObservableObject {
    static let shared = AppearanceSettings()

    static let defaultAccentColor = StyleDefaults.accentColor
    static let defaultBoldColor = StyleDefaults.boldColor
    static let defaultItalicColor = StyleDefaults.italicColor
    /// h1 through h6, in order.
    static let defaultHeadingColors = StyleDefaults.headingColors

    @Published var customAccentColor: NSColor? {
        didSet {
            Self.persist(customAccentColor, key: Self.accentKey)
            AppearanceSync.changed()
        }
    }
    /// Separate from `customAccentColor` so links can be recoloured without
    /// also recolouring the caret and checkboxes; `nil` falls back to
    /// whatever the accent colour currently is, not to a fixed constant, so
    /// an un-set link colour still tracks an accent change.
    @Published var customLinkColor: NSColor? {
        didSet {
            Self.persist(customLinkColor, key: Self.linkKey)
            AppearanceSync.changed()
        }
    }
    /// Falls back to the accent colour for the same reason links do: a tag is
    /// something to click through, and reads as one when it shares their
    /// colour.
    @Published var customTagColor: NSColor? {
        didSet {
            Self.persist(customTagColor, key: Self.tagKey)
            AppearanceSync.changed()
        }
    }
    @Published var customCodeColor: NSColor? {
        didSet {
            Self.persist(customCodeColor, key: Self.codeKey)
            AppearanceSync.changed()
        }
    }
    @Published var customBoldColor: NSColor? {
        didSet {
            Self.persist(customBoldColor, key: Self.boldKey)
            AppearanceSync.changed()
        }
    }
    @Published var customItalicColor: NSColor? {
        didSet {
            Self.persist(customItalicColor, key: Self.italicKey)
            AppearanceSync.changed()
        }
    }
    /// One slot per heading level (index 0 = h1); `nil` entries fall back to
    /// `defaultHeadingColors`. A single array, rather than six named
    /// properties, so the settings row's one "Reset" button can clear all
    /// six at once without six separate calls.
    @Published var customHeadingColors: [NSColor?] = Array(repeating: nil, count: 6) {
        didSet {
            for (index, color) in customHeadingColors.enumerated() {
                Self.persist(color, key: Self.headingKey(index))
            }
            AppearanceSync.changed()
        }
    }
    /// Was per-window on `AppModel` until every open window's copy could
    /// drift from every other's. Living here means one toggle, anywhere,
    /// repaints every open window immediately.
    @Published var colorfulFormattingEnabled: Bool {
        didSet {
            HeftDefaults.shared.set(colorfulFormattingEnabled, forKey: Self.colorfulFormattingKey)
            AppearanceSync.changed()
        }
    }

    /// Whether a note opens with its properties folded to their heading.
    /// Folding or opening one by hand holds for that note while the app runs.
    @Published var foldsProperties: Bool {
        didSet {
            HeftDefaults.shared.set(foldsProperties, forKey: Self.foldsPropertiesKey)
            AppearanceSync.changed()
        }
    }

    /// The frontmatter as the YAML it is, rather than drawn as a table.
    /// Obsidian's "source" display of properties.
    @Published var showsPropertiesAsText: Bool {
        didSet {
            HeftDefaults.shared.set(showsPropertiesAsText, forKey: Self.propertiesAsTextKey)
            AppearanceSync.changed()
        }
    }

    /// How the built-in colours and swatches are drawn. A colour picked with
    /// Custom is shown exactly, whichever this is.
    @Published var palette: AppearancePreferences.ColorPalette {
        didSet {
            HeftDefaults.shared.set(palette.rawValue, forKey: Self.paletteKey)
            AppearanceSync.changed()
        }
    }

    /// The swatch picked for a colour, by slot (`link`, `tag`, `code`,
    /// `bold`, `italic`, `heading1`…`heading6`). A slot has a swatch or a
    /// custom colour, never both; choosing one clears the other.
    @Published var swatches: [String: AppearancePreferences.Swatch] = [:] {
        didSet {
            HeftDefaults.shared.set(swatches.mapValues(\.rawValue), forKey: Self.swatchesKey)
            AppearanceSync.changed()
        }
    }

    /// The face headings are set in, synced with the vault like the colours.
    @Published var headingFont: AppearancePreferences.HeadingFont {
        didSet {
            HeftDefaults.shared.set(headingFont.rawValue, forKey: Self.headingFontKey)
            AppearanceSync.changed()
        }
    }

    /// Whether a heading has the bar in its level's colour. Was part of
    /// Colorful Formatting until headings had a setting of their own.
    @Published var headingColor: AppearancePreferences.HeadingColor {
        didSet {
            HeftDefaults.shared.set(headingColor.rawValue, forKey: Self.headingColorKey)
            AppearanceSync.changed()
        }
    }

    /// How consecutive source lines are read, overriding what the vault says.
    ///
    /// Here rather than in General because it is about how a note reads on the
    /// page. Defaults to following the vault, so an upgrade cannot change how
    /// anybody's notes look; the point of the setting is the folder of plain
    /// Markdown that has no `.obsidian` to ask.

    /// Whether a folder row draws a chevron.
    ///
    /// Off by default: the folder icon already fills when the row is open, so
    /// the arrow is a second way of saying the same thing, in a column of its
    /// own down the right-hand edge of the tree. Chrome, which is why it is
    /// here and not in General.
    @Published var showsFolderArrows: Bool {
        didSet { HeftDefaults.shared.set(showsFolderArrows, forKey: Self.folderArrowsKey) }
    }

    /// What the sidebar's Recent list is ordered by.
    ///
    /// Last edited by default: it follows the files' own dates, so a note
    /// changed on another device rises with it, and it is what Notes does.
    /// Last opened is this Mac's own history, kept for the reader who wants
    /// to get back to what they were reading rather than writing.
    @Published var recentOrder: RecentOrder {
        didSet { HeftDefaults.shared.set(recentOrder.rawValue, forKey: Self.recentOrderKey) }
    }

    /// Whether a Recent row is one line, or the name over its date, first
    /// line and folder.
    @Published var recentLayout: RecentLayout {
        didSet { HeftDefaults.shared.set(recentLayout.rawValue, forKey: Self.recentLayoutKey) }
    }

    /// The app's accent everywhere, the interface included: the system's,
    /// a swatch the palette draws, or a custom colour.
    var accentColor: NSColor { accentColor(in: palette) }

    /// Each formatting colour as `palette` would draw it. The properties
    /// below ask for the editor's own; a PDF export may ask for the other.
    func accentColor(in palette: AppearancePreferences.ColorPalette) -> NSColor {
        customAccentColor ?? swatchColor("accent", palette) ?? Self.defaultAccentColor
    }

    /// Links and tags that follow the accent. The system's accent is
    /// softened for text under Muted; one picked here is used as it is,
    /// a swatch having been drawn by the palette already.
    private func accentForText(_ palette: AppearancePreferences.ColorPalette) -> NSColor {
        customAccentColor == nil && swatches["accent"] == nil
            ? Palette.followingAccent(accentColor(in: palette), palette) : accentColor(in: palette)
    }
    var linkColor: NSColor { linkColor(in: palette) }
    var tagColor: NSColor { tagColor(in: palette) }
    var codeColor: NSColor { codeColor(in: palette) }
    var boldColor: NSColor { boldColor(in: palette) }
    var italicColor: NSColor { italicColor(in: palette) }

    func linkColor(in palette: AppearancePreferences.ColorPalette) -> NSColor {
        customLinkColor ?? swatchColor("link", palette) ?? accentForText(palette)
    }
    func tagColor(in palette: AppearancePreferences.ColorPalette) -> NSColor {
        customTagColor ?? swatchColor("tag", palette) ?? accentForText(palette)
    }
    func codeColor(in palette: AppearancePreferences.ColorPalette) -> NSColor {
        Palette.code(palette, chosen: customCodeColor ?? swatchColor("code", palette))
    }
    func boldColor(in palette: AppearancePreferences.ColorPalette) -> NSColor {
        customBoldColor ?? swatchColor("bold", palette) ?? Palette.bold(palette)
    }
    func italicColor(in palette: AppearancePreferences.ColorPalette) -> NSColor {
        customItalicColor ?? swatchColor("italic", palette) ?? Palette.italic(palette)
    }

    /// - Parameter level: 1-based heading level, as written in Markdown (h1…h6+).
    func headingColor(_ level: Int) -> NSColor { headingColor(level, in: palette) }

    func headingColor(_ level: Int, in palette: AppearancePreferences.ColorPalette) -> NSColor {
        let index = min(max(level, 1), 6) - 1
        return customHeadingColors[index]
            ?? swatchColor(Self.headingSlot(index), palette) ?? Palette.heading(level, palette)
    }

    /// The Accent chip of the link and tag rows: what those draw in when
    /// they follow the accent.
    var accentForChip: NSColor { accentForText(palette) }

    private func swatchColor(_ slot: String, _ palette: AppearancePreferences.ColorPalette) -> NSColor? {
        swatches[slot].map { Palette.color($0, palette) }
    }

    static func headingSlot(_ index: Int) -> String { "heading\(index + 1)" }

    var hasCustomHeadingColor: Bool {
        customHeadingColors.contains { $0 != nil } || (0..<6).contains { swatches[Self.headingSlot($0)] != nil }
    }

    func resetHeadingColors() {
        customHeadingColors = Array(repeating: nil, count: 6)
        for index in 0..<6 { swatches[Self.headingSlot(index)] = nil }
    }

    /// Whether any formatting colour was picked with Custom, which Muted
    /// leaves as it is.
    var hasCustomFormattingColor: Bool {
        [customLinkColor, customTagColor, customCodeColor, customBoldColor, customItalicColor]
            .contains { $0 != nil } || customHeadingColors.contains { $0 != nil }
    }

    /// Every formatting colour back to the built-in one, which the palette
    /// draws: what makes Muted reach colours chosen before it existed. The
    /// accent stays, as it is the caret's and the checkboxes'.
    func useBuiltInColors() {
        customLinkColor = nil
        customTagColor = nil
        customCodeColor = nil
        customBoldColor = nil
        customItalicColor = nil
        customHeadingColors = Array(repeating: nil, count: 6)
        swatches = [:]
    }

    private static let folderArrowsKey = "dev.stenglein.Heft.appearance.folderArrows"
    private static let recentOrderKey = "dev.stenglein.Heft.sidebar.recentOrder"
    private static let recentLayoutKey = "dev.stenglein.Heft.sidebar.recentLayout"
    private static let accentKey = "dev.stenglein.Heft.appearance.accentColor"
    private static let linkKey = "dev.stenglein.Heft.appearance.linkColor"
    private static let tagKey = "dev.stenglein.Heft.appearance.tagColor"
    private static let codeKey = "dev.stenglein.Heft.appearance.codeColor"
    private static let boldKey = "dev.stenglein.Heft.appearance.boldColor"
    private static let italicKey = "dev.stenglein.Heft.appearance.italicColor"
    private static let colorfulFormattingKey = "dev.stenglein.Heft.colorfulFormatting"
    private static let propertiesAsTextKey = "dev.stenglein.Heft.propertiesAsText"
    private static let foldsPropertiesKey = "dev.stenglein.Heft.foldsProperties"
    private static let headingFontKey = "dev.stenglein.Heft.appearance.headingFont"
    private static let paletteKey = "dev.stenglein.Heft.appearance.palette"
    private static let swatchesKey = "dev.stenglein.Heft.appearance.swatches"
    private static let headingColorKey = "dev.stenglein.Heft.appearance.headingColor"
    private static func headingKey(_ index: Int) -> String {
        "dev.stenglein.Heft.appearance.headingColor\(index + 1)"
    }

    private init() {
        customAccentColor = Self.load(Self.accentKey)
        customLinkColor = Self.load(Self.linkKey)
        customTagColor = Self.load(Self.tagKey)
        customCodeColor = Self.load(Self.codeKey)
        customBoldColor = Self.load(Self.boldKey)
        customItalicColor = Self.load(Self.italicKey)
        customHeadingColors = (0..<6).map { Self.load(Self.headingKey($0)) }
        // A Mac that opened a vault before these settings keeps the look it
        // had: colourful formatting on unless switched off, vivid colours.
        // A first launch starts calm.
        let launchedBefore = Self.launchedBefore()
        let colorful = HeftDefaults.shared.object(forKey: Self.colorfulFormattingKey) == nil
            ? launchedBefore
            : HeftDefaults.shared.bool(forKey: Self.colorfulFormattingKey)
        colorfulFormattingEnabled = colorful
        showsPropertiesAsText = HeftDefaults.shared.bool(forKey: Self.propertiesAsTextKey)
        foldsProperties = HeftDefaults.shared.bool(forKey: Self.foldsPropertiesKey)
        palette = HeftDefaults.shared.string(forKey: Self.paletteKey)
            .flatMap(AppearancePreferences.ColorPalette.init(rawValue:)) ?? (launchedBefore ? .vivid : .muted)
        swatches = (HeftDefaults.shared.dictionary(forKey: Self.swatchesKey) as? [String: String] ?? [:])
            .compactMapValues(AppearancePreferences.Swatch.init(rawValue:))
        headingFont = HeftDefaults.shared.string(forKey: Self.headingFontKey)
            .flatMap(AppearancePreferences.HeadingFont.init(rawValue:)) ?? .system
        headingColor = HeftDefaults.shared.string(forKey: Self.headingColorKey)
            .flatMap(AppearancePreferences.HeadingColor.init(rawValue:))
            ?? Self.headingColorBeforeTheSetting(colorful: colorful)
        showsFolderArrows = HeftDefaults.shared.bool(forKey: Self.folderArrowsKey)
        recentOrder = RecentOrder(rawValue: HeftDefaults.shared.string(forKey: Self.recentOrderKey) ?? "") ?? .edited
        recentLayout = RecentLayout(rawValue: HeftDefaults.shared.string(forKey: Self.recentLayoutKey) ?? "") ?? .preview
    }

    /// What a Mac without the setting sees: the bar it drew before, when
    /// Heft has opened a vault here and colourful formatting is on; plain on
    /// a first launch.
    static func headingColorBeforeTheSetting(
        colorful: Bool, in defaults: UserDefaults = HeftDefaults.shared
    ) -> AppearancePreferences.HeadingColor {
        launchedBefore(in: defaults) && colorful ? .levelColors : .none
    }

    /// Whether Heft has opened a vault on this Mac before.
    static func launchedBefore(in defaults: UserDefaults = HeftDefaults.shared) -> Bool {
        !(defaults.stringArray(forKey: VaultRegistry.recentVaultsKey) ?? []).isEmpty
    }

    private static func load(_ key: String) -> NSColor? {
        guard let data = HeftDefaults.shared.data(forKey: key) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)
    }

    private static func persist(_ color: NSColor?, key: String) {
        guard let color,
              let data = try? NSKeyedArchiver.archivedData(
                withRootObject: color, requiringSecureCoding: true
              )
        else {
            HeftDefaults.shared.removeObject(forKey: key)
            return
        }
        HeftDefaults.shared.set(data, forKey: key)
    }
}

/// Applies the chosen accent colour to a whole scene.
///
/// SwiftUI resolves `Color.accentColor` and every stock control's highlight
/// from the environment, so tinting once at a scene's root reaches the
/// calendar, the sidebar's selection, Quick Open, search and the rest without
/// each of them having to know the setting exists. Only drawing that bypasses
/// SwiftUI — the AppKit completion panel, the editor's own widgets — has to
/// read `AppearanceSettings` for itself.
/// The accent colour to paint with, for views that draw their own highlight
/// rather than letting a stock control do it.
///
/// `.tint` alone was not enough: it steers stock controls, but SwiftUI's
/// `Color.accentColor` kept resolving to the *system* accent, so the calendar
/// dots and the sidebar's selection ignored the setting. Views that fill a
/// shape themselves read this instead of `Color.accentColor`.
private struct AppAccentKey: EnvironmentKey {
    static let defaultValue = Color(nsColor: AppearanceSettings.defaultAccentColor)
}

extension EnvironmentValues {
    var appAccent: Color {
        get { self[AppAccentKey.self] }
        set { self[AppAccentKey.self] = newValue }
    }
}

/// Whether the file tree draws a chevron beside a folder.
///
/// Through the environment rather than read from the shared settings in each
/// row. A sidebar row is one of hundreds, `AppModel` publishes on every
/// keystroke, and an `@ObservedObject` in a row would open a Combine
/// subscription per row per keystroke to answer a question the whole tree
/// shares. Reading the environment costs nothing and the modifier below
/// observes once, at the scene root.
private struct FolderArrowsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var showsFolderArrows: Bool {
        get { self[FolderArrowsKey.self] }
        set { self[FolderArrowsKey.self] = newValue }
    }
}

private struct AppAccent: ViewModifier {
    @ObservedObject private var appearance = AppearanceSettings.shared

    func body(content: Content) -> some View {
        let accent = Color(nsColor: appearance.accentColor)
        return content
            .tint(accent)
            .environment(\.appAccent, accent)
            .environment(\.showsFolderArrows, appearance.showsFolderArrows)
    }
}

extension View {
    /// Tints this scene with the user's accent colour. Belongs at a scene
    /// root; anywhere deeper and the views above it keep the system accent.
    func appAccentTint() -> some View { modifier(AppAccent()) }
}

enum RecentOrder: String, CaseIterable, Identifiable {
    case edited, opened
    var id: Self { self }
    var title: String {
        switch self {
        case .edited: "Last Edited"
        case .opened: "Last Opened"
        }
    }
}

enum RecentLayout: String, CaseIterable, Identifiable {
    case preview, compact
    var id: Self { self }
    var title: String {
        switch self {
        case .preview: "Preview"
        case .compact: "Compact"
        }
    }
}

/// One row per customisable colour: a picker plus a reset button that only
/// lights up once that colour has actually been changed from its default.
struct AppearanceSettingsView: View {
    @ObservedObject private var appearance = AppearanceSettings.shared

    var body: some View {
        // The preview stays put above the settings, which scroll beneath it:
        // a change is seen where the eye already is, however far down it was
        // made.
        VStack(spacing: 0) {
            AppearancePreview(appearance: appearance)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.background.secondary, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.5)))
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 4)
            settings
        }
        .frame(minHeight: SettingsPane.tallPaneMinHeight, maxHeight: SettingsPane.tallPaneMaxHeight)
    }

    private var settings: some View {
        Form {
            Section {
                Picker(selection: $appearance.palette) {
                    ForEach(AppearancePreferences.ColorPalette.allCases) { Text($0.title).tag($0) }
                } label: {
                    SettingLabel(
                        "Colors",
                        detail: "Muted softens the built-in colors. Colors you pick with Custom "
                            + "are shown exactly as chosen."
                    )
                }
                .defaultMenuTint()
                if appearance.hasCustomFormattingColor {
                    LabeledContent {
                        Button("Use Built-in Colors") { appearance.useBuiltInColors() }
                    } label: {
                        SettingLabel(
                            "Custom Colors",
                            detail: "Some colors were picked with Custom and keep their exact shade. "
                                + "This returns them to the built-in ones, which follow Colors above."
                        )
                    }
                }
            }

            Section {
                swatchRow(
                    "Accent Color",
                    detail: "The caret, checkboxes and Heft's own controls. System follows your "
                        + "macOS accent color.",
                    slot: "accent", custom: \.customAccentColor, current: appearance.accentColor,
                    defaultChip: ("System", Self.defaultAccentColorForChip)
                )
            }

            // Link and Tag default to the accent, so it is one level up
            // from them, not one of them.
            Section {
                swatchRow(
                    "Link Color", detail: "Accent follows the accent color above.",
                    slot: "link", custom: \.customLinkColor, current: appearance.linkColor,
                    defaultChip: ("Accent", appearance.accentForChip)
                )
                swatchRow(
                    "Tag Color", detail: "For #tags and the pill behind them.",
                    slot: "tag", custom: \.customTagColor, current: appearance.tagColor,
                    defaultChip: ("Accent", appearance.accentForChip)
                )
                swatchRow(
                    "Code Color", detail: "For inline `code` spans.",
                    slot: "code", custom: \.customCodeColor, current: appearance.codeColor,
                    defaultSwatch: .graphite
                )
            }

            Section {
                Toggle(isOn: $appearance.colorfulFormattingEnabled) {
                    SettingLabel(
                        "Colorful Formatting",
                        detail: "Gives bold and italic each their own color. Headings have their own section."
                    )
                }
                Group {
                    swatchRow(
                        "Bold Color", detail: "For **bold** text.",
                        slot: "bold", custom: \.customBoldColor, current: appearance.boldColor,
                        defaultSwatch: .red
                    )
                    swatchRow(
                        "Italic Color", detail: "For *italic* text.",
                        slot: "italic", custom: \.customItalicColor, current: appearance.italicColor,
                        defaultSwatch: .orange
                    )
                }
                .disabled(!appearance.colorfulFormattingEnabled)
            }

            Section {
                Picker(selection: $appearance.headingFont) {
                    ForEach(AppearancePreferences.HeadingFont.allCases) { Text($0.title).tag($0) }
                } label: {
                    SettingLabel(
                        "Font",
                        detail: "New York is Apple's serif, for headings that read like a book's."
                    )
                }
                .defaultMenuTint()
                Picker(selection: $appearance.headingColor) {
                    ForEach(AppearancePreferences.HeadingColor.allCases) { Text($0.title).tag($0) }
                } label: {
                    SettingLabel(
                        "Color",
                        detail: "Level Colors draws a bar in each level's color beside the heading."
                    )
                }
                .defaultMenuTint()
                if appearance.headingColor == .levelColors {
                    headingColorsRow()
                }
            } header: {
                SectionHeading("Headings", detail: "Besides their size and weight, how headings stand out from the text.")
            }

            Section {
                Toggle(isOn: $appearance.showsPropertiesAsText) {
                    SettingLabel("Show as Text", detail: "The YAML they are written in, rather than a table.")
                }
                Toggle(isOn: $appearance.foldsProperties) {
                    SettingLabel("Start Folded", detail: "Notes open with their properties folded to the heading.")
                }
            } header: {
                SectionHeading("Properties", detail: "The frontmatter at the top of a note.")
            }

            Section {
                Toggle(isOn: $appearance.showsFolderArrows) {
                    SettingLabel(
                        "Folder Arrows in the Sidebar",
                        detail: "Adds a chevron beside each folder in the file tree."
                    )
                }
                Picker(selection: $appearance.recentOrder) {
                    ForEach(RecentOrder.allCases) { Text($0.title).tag($0) }
                } label: {
                    SettingLabel(
                        "Recent Notes Are Ordered By",
                        detail: "Last edited follows the files' dates, so a note changed "
                            + "elsewhere rises too. Last opened is this Mac's own history."
                    )
                }
                .defaultMenuTint()
                Picker(selection: $appearance.recentLayout) {
                    ForEach(RecentLayout.allCases) { Text($0.title).tag($0) }
                } label: {
                    SettingLabel(
                        "Recent Notes Show",
                        detail: "Preview puts the date, first line and folder under each name."
                    )
                }
                .defaultMenuTint()
            }
        }
        .formStyle(.grouped)
    }

    /// `ColorPicker` can round-trip a dynamic system colour to a concrete
    /// one on its first layout pass and report that back through `set` as if
    /// the user had picked it — which would wrongly mark a still-default row
    /// as customised. Comparing resolved components filters that out while
    /// still passing through any colour a user actually picks.
    private func settableBinding(current: NSColor, set: @escaping (NSColor?) -> Void) -> Binding<Color> {
        Binding(
            get: { Color(nsColor: current) },
            set: { newValue in
                let picked = NSColor(newValue).usingColorSpace(.sRGB)
                let existing = current.usingColorSpace(.sRGB)
                if let picked, let existing,
                   abs(picked.redComponent - existing.redComponent) < 0.004,
                   abs(picked.greenComponent - existing.greenComponent) < 0.004,
                   abs(picked.blueComponent - existing.blueComponent) < 0.004 {
                    return
                }
                set(NSColor(newValue))
            }
        )
    }

    private static let resetWidth: CGFloat = 60
    private static let defaultAccentColorForChip = AppearanceSettings.defaultAccentColor

    /// A colour as a row of swatches, like the accent colour in System
    /// Settings: the palette's eight, Accent where the colour follows it,
    /// then the colour well for an exact colour, then Reset. A swatch is
    /// stored by name and drawn by the palette; the well's colour is shown
    /// exactly.
    @ViewBuilder
    private func swatchRow(
        _ title: String, detail: String, slot: String,
        custom: ReferenceWritableKeyPath<AppearanceSettings, NSColor?>, current: NSColor,
        defaultChip: (label: String, color: NSColor)? = nil,
        defaultSwatch: AppearancePreferences.Swatch? = nil
    ) -> some View {
        let chosen = appearance.swatches[slot]
        let isCustom = appearance[keyPath: custom] != nil
        LabeledContent {
            // 5 apart, not 6: with the well at its real width, 6 pushed the
            // row past the width that keeps Link Color's controls beside
            // its label rather than under it.
            HStack(spacing: 5) {
                if let defaultChip {
                    SwatchChip(
                        color: defaultChip.color,
                        isChosen: chosen == nil && !isCustom, help: defaultChip.label
                    ) {
                        appearance[keyPath: custom] = nil
                        appearance.swatches[slot] = nil
                    }
                    // Apart from the swatches: this one follows something
                    // else, the swatches are fixed hues.
                    Rectangle().fill(.secondary.opacity(0.5)).frame(width: 1, height: 14).padding(.horizontal, 2)
                }
                ForEach(AppearancePreferences.Swatch.allCases) { swatch in
                    SwatchChip(
                        color: Palette.color(swatch, appearance.palette),
                        // The built-in colour is a swatch's own for bold
                        // and italic, and is ringed as that swatch.
                        isChosen: !isCustom && (chosen == swatch || (chosen == nil && defaultSwatch == swatch)),
                        help: swatch.title
                    ) {
                        appearance[keyPath: custom] = nil
                        appearance.swatches[slot] = swatch
                    }
                }
                ColorPicker(
                    "",
                    selection: settableBinding(current: current) { picked in
                        appearance.swatches[slot] = nil
                        appearance[keyPath: custom] = picked
                    },
                    supportsOpacity: false
                )
                .labelsHidden()
                // Its own size rather than a frame: macOS 27 draws the well
                // as a wider capsule, which spilled past a 36pt frame onto
                // Reset, since a frame does not clip a control.
                .fixedSize()
                .overlay(alignment: .bottom) {
                    if isCustom {
                        Text("Custom").font(.system(size: 8)).foregroundStyle(.secondary).offset(y: 10)
                    }
                }
                .help("Custom: exactly this color, whatever Colors says")
                .padding(.leading, 4)
                .padding(.trailing, 2)
                Button("Reset") {
                    appearance[keyPath: custom] = nil
                    appearance.swatches[slot] = nil
                }
                .disabled(!isCustom && chosen == nil)
                .help(defaultChip.map { "Back to \($0.label)" } ?? "Back to the built-in color")
                .frame(width: Self.resetWidth)
            }
        } label: {
            SettingLabel(title, detail: detail)
        }
    }

    /// A heading segment, plus the border around the whole pill, comes to
    /// the same 18pt of colour inside a 3pt band that a single swatch above
    /// draws, so the pill reads as one more control in the same column
    /// rather than a differently built thing of its own kind.
    private static let headingSegmentWidth: CGFloat = 29
    private static let headingSegmentHeight: CGFloat = 18
    private static let headingBorderWidth: CGFloat = 3
    private static let headingSeparatorWidth: CGFloat = 2

    /// A colour well darkens the outermost 1pt of its fill by about 8%, on
    /// all four sides — measured off a screenshot of one, not guessed. The
    /// pill reproduces it so its segments are shaded like every other
    /// swatch in the column instead of looking flatly printed.
    private static let edgeShadingOpacity: Double = 0.08
    private static let edgeShadingWidth: CGFloat = 1

    /// Six full rows for h1–h6 would dwarf everything else in this pane, so
    /// this is one row of small swatches instead, with a single Reset that
    /// clears all six back to the built-in rainbow at once.
    @ViewBuilder
    private func headingColorsRow() -> some View {
        LabeledContent {
          HStack(spacing: 12) {
            // One connected pill — rounded at the two outer ends, square
            // where segments meet — rather than six independent swatches,
            // since h1–h6 read as one sequence, not six unrelated choices.
            // A 1pt gap keeps each segment's click target legible without
            // breaking the pill silhouette. Right-anchored, like the single
            // swatches above, so it sits next to Reset instead of floating
            // at the shared column's left edge.
            HStack(spacing: Self.headingSeparatorWidth) {
                ForEach(1...6, id: \.self) { level in
                    ColorPicker(
                        "",
                        selection: settableBinding(current: appearance.headingColor(level)) { newColor in
                            var colors = appearance.customHeadingColors
                            colors[level - 1] = newColor
                            appearance.customHeadingColors = colors
                        },
                        supportsOpacity: false
                    )
                    .labelsHidden()
                    .frame(width: Self.headingSegmentWidth, height: Self.headingSegmentHeight)
                    // Each picker draws its own bordered pill, which is the
                    // chrome a single swatch above wants and a segment of a
                    // shared pill does not: six of them stacked up as six
                    // borders. At this size the well fills the segment and
                    // the clip takes that chrome off, leaving flat colour
                    // and a control that is still a stock colour well
                    // opening the stock panel.
                    .clipShape(Rectangle())
                    .help("Heading \(level)")
                }
            }
            // The rounded ends are cut from the whole row rather than from
            // its first and last segment: rounding the end segments meant
            // two radii that had to agree, and the row is taller than a
            // 22pt swatch (that native chrome again), so its capsule bowed
            // wider than the segments' own corners and bared a crescent at
            // each end.
            // Divides the segments in the same grey as the border, rather
            // than letting the pane show through, so the pill is one
            // control with rules in it and not six chips that happen to sit
            // in a row. The rules stay a step narrower than the border,
            // which is how a segmented control divides itself.
            // Shades each segment's edge where it meets a separator, in the
            // 1pt of 8% black a colour well darkens its own fill edge by.
            //
            // It has to be drawn from out here, over the whole row, rather
            // than by each segment over itself: a colour well is an AppKit
            // control, and a `.overlay` hung on one composites underneath
            // it, so a segment cannot draw on top of its own fill. An
            // overlay on the row draws above all six. Hence the geometry is
            // restated here instead of just aligning to each segment.
            .overlay {
                HStack(spacing: 0) {
                    ForEach(1...6, id: \.self) { level in
                        HStack(spacing: 0) {
                            Color.black
                                .opacity(level == 1 ? 0 : Self.edgeShadingOpacity)
                                .frame(width: Self.edgeShadingWidth)
                            Spacer(minLength: 0)
                            Color.black
                                .opacity(level == 6 ? 0 : Self.edgeShadingOpacity)
                                .frame(width: Self.edgeShadingWidth)
                        }
                        .frame(width: Self.headingSegmentWidth)

                        if level < 6 {
                            Color.clear.frame(width: Self.headingSeparatorWidth)
                        }
                    }
                }
                .allowsHitTesting(false)
            }
            .background(.separator)
            .frame(height: Self.headingSegmentHeight)
            .clipShape(Capsule())
            // Top, bottom and the two curved ends of the same 1pt shading
            // the segments carry between themselves, so the fill is ringed
            // by it on every side exactly as a colour well's fill is.
            .overlay(
                Capsule().strokeBorder(
                    Color.black.opacity(Self.edgeShadingOpacity),
                    lineWidth: Self.edgeShadingWidth
                )
            )
            // The border goes around the outside of the colours, not over
            // them. `strokeBorder` draws inside its shape, so stroking the
            // capsule the colours are clipped to put the grey straight onto
            // saturated red and purple at the two ends, where it vanished.
            // Padding first strokes a slightly larger capsule (a uniform
            // offset of a capsule is another capsule), so the border sits
            // on the pane's own background the whole way round and never
            // has to out-contrast a fill.
            //
            // The width matches what a colour well actually draws, read off
            // a screenshot rather than guessed: a 3pt band, hard against
            // the fill, in exactly the grey `separator` already resolves
            // to. Padding and line width are equal so the border fills that
            // band entirely, leaving no gap the single swatches don't have.
            .padding(Self.headingBorderWidth)
            .overlay(Capsule().strokeBorder(.separator, lineWidth: Self.headingBorderWidth))
            .alignedWithTitle()

            Button("Reset", action: appearance.resetHeadingColors)
                .disabled(!appearance.hasCustomHeadingColor)
                .help("Reset all six to their default colors")
                .frame(width: Self.resetWidth)
          }
        } label: {
            SettingLabel("Heading Colors", detail: "The stripe beside h1–h6 headings.")
        }
    }
}

/// One swatch in a colour row: a filled circle, ringed when chosen.
private struct SwatchChip: View {
    let color: NSColor
    let isChosen: Bool
    let help: String
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            // Ringed in its own colour with a clear gap, as System Settings
            // marks the accent: a thin grey ring hard against the dot read
            // as one blurred circle at this size, chosen or not.
            Circle()
                .fill(Color(nsColor: color))
                .frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
                .padding(3)
                .overlay(Circle().strokeBorder(isChosen ? Color(nsColor: color) : .clear, lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
