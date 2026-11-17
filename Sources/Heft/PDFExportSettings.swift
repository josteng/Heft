import AppKit
import HeftCore
import SwiftUI

/// Remembered export options.
///
/// App-wide rather than per-vault, like the other settings singletons: page
/// size and scale are a property of the paper someone prints on, not of the
/// notes they keep.
final class PDFExportSettings: ObservableObject {
    static let shared = PDFExportSettings()

    @Published var options: PDFExportOptions { didSet { persist() } }

    /// Where the last export was saved, if that folder is still there.
    ///
    /// Checked on read rather than trusted: an export often goes somewhere
    /// temporary, and a save panel opening on a folder that no longer exists
    /// silently falls back to somewhere unhelpful.
    var lastDirectory: URL? {
        get {
            guard let path = HeftDefaults.shared.string(forKey: Self.directoryKey) else {
                return nil
            }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder),
                  isFolder.boolValue else { return nil }
            return URL(fileURLWithPath: path)
        }
        set {
            HeftDefaults.shared.set(newValue?.path, forKey: Self.directoryKey)
        }
    }

    private static let key = "dev.stenglein.Heft.export.pdf"
    private static let directoryKey = "dev.stenglein.Heft.export.lastDirectory"

    private init() {
        options = PDFExportOptions(decoding: HeftDefaults.shared.data(forKey: Self.key))
    }

    private func persist() {
        HeftDefaults.shared.set(options.encoded, forKey: Self.key)
    }
}

/// The options shown inside the save panel.
///
/// An accessory view rather than a separate sheet: choosing where the file
/// goes and choosing what it looks like are one decision, and Obsidian's
/// two-step (settings dialog, then a save panel) asks twice for one export.
///
/// AppKit controls, not SwiftUI. The save panel runs out of process and
/// shows the accessory through a bridge that forwards events to real
/// `NSControl`s; SwiftUI draws its pickers and slider itself, so through
/// the bridge no menu opened and the slider jumped to its end on a click.
@MainActor
final class PDFExportAccessoryView: NSView {
    private let settings = PDFExportSettings.shared
    private var targets: [ActionTarget] = []
    private let sizeLabel = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        let options = settings.options

        let paper = popUp(PDFExportOptions.Paper.allCases, options.paper, \.label) {
            $0.options.paper = $1
        }
        let landscape = checkbox("Landscape", options.isLandscape) { $0.options.isLandscape = $1 }
        let colours = popUp(PDFExportOptions.Colours.allCases, options.colours, \.label) {
            $0.options.colours = $1
        }
        let palette = popUp(PDFExportOptions.PaletteChoice.allCases, options.palette, \.label) {
            $0.options.palette = $1
        }
        let headingFont = popUp(
            PDFExportOptions.HeadingFontChoice.allCases, options.headingFont, \.label
        ) { $0.options.headingFont = $1 }
        let margin = popUp(PDFExportOptions.Margin.allCases, options.margin, \.label) {
            $0.options.margin = $1
        }

        let range = PDFExportOptions.bodySizeRange
        let slider = NSSlider(
            value: options.bodyPointSize, minValue: range.lowerBound, maxValue: range.upperBound,
            target: nil, action: nil
        )
        // Half-point steps, as the setting is stored.
        slider.numberOfTickMarks = Int((range.upperBound - range.lowerBound) / 0.5) + 1
        slider.allowsTickMarkValuesOnly = true
        slider.widthAnchor.constraint(equalToConstant: 190).isActive = true
        bind(slider) { [weak self] control in
            self?.settings.options.bodyPointSize = (control as! NSSlider).doubleValue
            self?.showSize()
        }
        sizeLabel.textColor = .secondaryLabelColor
        sizeLabel.alignment = .right
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        sizeLabel.widthAnchor.constraint(equalToConstant: 48).isActive = true
        showSize()

        let caption = NSTextField(wrappingLabelWithString:
            "The size body text is printed at. Headings, code and tables "
            + "keep their proportions to it.")
        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caption.textColor = .secondaryLabelColor
        caption.preferredMaxLayoutWidth = 250
        caption.widthAnchor.constraint(equalToConstant: 250).isActive = true

        let title = checkbox("Put the note's name at the top", options.includesTitle) {
            $0.options.includesTitle = $1
        }

        func row(_ views: NSView...) -> NSView {
            let stack = NSStackView(views: views)
            stack.spacing = 10
            return stack
        }
        let grid = NSGridView(views: [
            [label("Page size"), row(paper, landscape)],
            [label("Colors"), colours],
            [label("Palette"), palette],
            [label("Heading font"), headingFont],
            [label("Margin"), margin],
            [label("Text size"), row(slider, sizeLabel)],
            [NSGridCell.emptyContentView, caption],
            [NSGridCell.emptyContentView, title],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 12
        grid.xPlacement = .leading
        grid.rowAlignment = .firstBaseline
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        // The grid keeps its own width and sits in the middle. The panel
        // stretches its accessory to the panel's width, and a grid pinned to
        // both edges gave all of that to the label column.
        let natural = grid.fittingSize
        NSLayoutConstraint.activate([
            grid.widthAnchor.constraint(equalToConstant: natural.width),
            grid.centerXAnchor.constraint(equalTo: centerXAnchor),
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            grid.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
        // The panel lays the accessory out at its frame and clips the rest.
        setFrameSize(NSSize(width: natural.width + 40, height: natural.height + 28))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func showSize() {
        sizeLabel.stringValue = settings.options.bodyPointSize
            .formatted(.number.precision(.fractionLength(0...1))) + " pt"
    }

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    private func popUp<Choice: Equatable>(
        _ choices: [Choice], _ current: Choice, _ title: KeyPath<Choice, String>,
        set: @escaping (PDFExportSettings, Choice) -> Void
    ) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.addItems(withTitles: choices.map { $0[keyPath: title] })
        button.selectItem(at: choices.firstIndex(of: current) ?? 0)
        bind(button) { [weak self] control in
            guard let self else { return }
            let index = (control as! NSPopUpButton).indexOfSelectedItem
            guard choices.indices.contains(index) else { return }
            set(settings, choices[index])
        }
        return button
    }

    private func checkbox(
        _ title: String, _ isOn: Bool, set: @escaping (PDFExportSettings, Bool) -> Void
    ) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        button.state = isOn ? .on : .off
        bind(button) { [weak self] control in
            guard let self else { return }
            set(settings, (control as! NSButton).state == .on)
        }
        return button
    }

    private func bind(_ control: NSControl, _ action: @escaping (NSControl) -> Void) {
        let target = ActionTarget(action)
        targets.append(target)
        control.target = target
        control.action = #selector(ActionTarget.fire(_:))
    }

    private final class ActionTarget: NSObject {
        let action: (NSControl) -> Void
        init(_ action: @escaping (NSControl) -> Void) { self.action = action }
        @objc func fire(_ sender: NSControl) { action(sender) }
    }
}
