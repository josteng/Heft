import AppKit
import Combine
import Foundation
import HeftCore

/// Restorable identity for one workspace window. The UUID deliberately makes
/// two windows with the same vault and scope distinct SwiftUI windows.
struct WorkspaceDescriptor: Codable, Hashable {
    var id = UUID()
    var vaultPath: String? = nil
    var scopePath: String? = nil
    var notePath: String? = nil
    var calendarVisible: Bool? = nil
}

/// Vault-wide state shared by every window attached to the same root.
///
/// A vault gets exactly one scanner, index and FSEvents stream. Editor buffers,
/// navigation and chrome remain on `AppModel`, which is created once per window.
@MainActor
final class VaultSession: ObservableObject {
    let root: URL
    @Published private(set) var settings: ObsidianSettings
    @Published private(set) var tree: VaultItem?
    @Published private(set) var index = VaultIndex.empty
    private var donationTask: Task<Void, Never>?
    /// The newest build, whether or not it was worth publishing. A reload
    /// starts from this one, so a note re-read for a save that changed no
    /// answer is not re-read again on every event after it.
    private(set) var latestIndex = VaultIndex.empty
    /// Every note, the one written most recently first, from the newest
    /// build. Sorted once per reload, off the main thread, rather than on
    /// every draw of a sidebar that redraws on each keystroke.
    private(set) var recentlyEdited: [NoteRef] = []
    /// Fires after a reload that read a note or moved the tree: something
    /// `latestIndex` says about a note's text or date is new. A subject for
    /// the reason `diskChanges` is one, and because a prose save publishes
    /// nothing else; the Recent list alone listens.
    let contentChanges = PassthroughSubject<Void, Never>()
    @Published private(set) var recentPaths: [String] = []
    /// Fires on every interesting disk event, before the reload it schedules.
    ///
    /// A subject rather than a published counter: `objectWillChange` is
    /// forwarded to every window's model, so a published property here
    /// re-renders every window on every event, and an iCloud vault raises
    /// several per save that change nothing the windows show.
    let diskChanges = PassthroughSubject<Void, Never>()

    private var watcher: VaultWatcher?
    private var reloadTask: Task<Void, Never>?
    private var contentChangeObserver: NSObjectProtocol?
    /// Keeps `.heft/typing.json` in step with the Typing settings.
    private var typingWatch: AnyCancellable?

    /// Where the parse cache lives; a test passes its own.
    private let cache: IndexCache

    init(root: URL, cache: IndexCache = .shared) {
        self.root = root.standardizedFileURL
        self.cache = cache
        settings = ObsidianSettings.load(vaultRoot: self.root)
        recentPaths = HeftDefaults.shared.stringArray(forKey: recentsKey) ?? []
        openedAt = (HeftDefaults.shared.dictionary(forKey: openedAtKey) as? [String: Double] ?? [:])
            .mapValues(Date.init(timeIntervalSince1970:))
        reload()
        conflictPoll = pollConflicts()
        // The replacements and pairing, shared with Heft on the iPhone and
        // iPad: what was changed there while the Mac was off first.
        takeTypingEdits()
        publishTyping()
        typingWatch = TypingSettings.shared.objectWillChange
            .debounce(for: .milliseconds(600), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.publishTyping() }
        watcher = VaultWatcher(root: self.root) { [weak self] in
            self?.vaultDidChangeOnDisk()
        }
        let rootPath = self.root.path
        contentChangeObserver = DistributedNotificationCenter.default().addObserver(
            forName: VaultContentChangeNotification.name,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard notification.object as? String == rootPath else { return }
            Task { @MainActor [weak self] in
                self?.vaultDidChangeOnDisk()
            }
        }
    }

    private func publishTyping() {
        let setup = TypingSettings.shared.sharedSetup
        try? setup.write(to: root)
        if let data = try? JSONEncoder().encode(setup) { HeftDefaults.shared.set(data, forKey: publishedTypingKey) }
    }

    /// The vault's typing setup taken into the Mac's settings when it is
    /// neither the Mac's own nor what the Mac last wrote there: then an
    /// iPhone or iPad changed it. Before anything was written there is
    /// nothing to tell an edit from the Mac's own, and the Mac's wins.
    private func takeTypingEdits() {
        let written = HeftDefaults.shared.data(forKey: publishedTypingKey)
            .flatMap { try? JSONDecoder().decode(SharedTypingSetup.self, from: $0) }
        guard let there = SharedTypingSetup.edit(
            inVault: SharedTypingSetup.read(from: root), mine: TypingSettings.shared.sharedSetup, lastWritten: written
        ) else { return }
        TypingSettings.shared.apply(there)
        if let data = try? JSONEncoder().encode(there) { HeftDefaults.shared.set(data, forKey: publishedTypingKey) }
    }

    private var publishedTypingKey: String { "dev.stenglein.Heft.typing.published.\(root.path)" }

    deinit {
        conflictPoll?.cancel()
        reloadTask?.cancel()
        watcher?.stop()
        if let contentChangeObserver {
            DistributedNotificationCenter.default().removeObserver(contentChangeObserver)
        }
    }

    /// Kept in HeftCore, so `heft files --sort recent` reads the same list.
    private var recentsKey: String {
        VaultUse.recentsKey(forVaultAt: root.path)
    }

    private var openedAtKey: String {
        "dev.stenglein.Heft.recentOpenedAt.\(root.path)"
    }

    /// When each note in `recentPaths` was last opened here.
    ///
    /// The order alone was kept until the Recent list started grouping by
    /// day, which an opening had no date to answer. A note opened before
    /// this was recorded has none and falls under no heading, which is the
    /// truth about it rather than a guess from the file's own date.
    private var openedAt: [String: Date] = [:]

    private var recentScopesKey: String {
        "dev.stenglein.Heft.recentScopes.\(root.path)"
    }

    static let recentScopeLimit = 6

    /// Folders a window of this vault was focused on, the latest first.
    ///
    /// Not published: the scope menu reads it when it opens, and a focus
    /// change must not redraw every window of the vault.
    private(set) lazy var recentScopes: [String] =
        HeftDefaults.shared.stringArray(forKey: recentScopesKey) ?? []

    func recordScope(_ relativePath: String) {
        recentScopes.removeAll { $0 == relativePath }
        recentScopes.insert(relativePath, at: 0)
        recentScopes = Array(recentScopes.prefix(Self.recentScopeLimit))
        HeftDefaults.shared.set(recentScopes, forKey: recentScopesKey)
    }

    /// `recentScopes` less the folders no longer there. A renamed folder's
    /// old path drops out here rather than being rewritten on every move.
    func existingRecentScopes() -> [String] {
        recentScopes.filter { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(
                atPath: root.appendingPathComponent(path).path, isDirectory: &isDirectory
            ) && isDirectory.boolValue
        }
    }

    /// When `relativePath` was last opened here, if that was recorded.
    func lastOpened(_ relativePath: String) -> Date? { openedAt[relativePath] }

    /// How often each note is opened, discounted by how long ago.
    ///
    /// Kept alongside `recentPaths` rather than replacing it: the two answer
    /// different questions. The sidebar's Recent list is a history and has to
    /// stay in the order things happened; this is a ranking, and a note opened
    /// every morning should outrank one opened once by accident an hour ago.
    private(set) lazy var noteFrecency = FrecencyStore.notes(forVaultAt: root.path)

    /// How many openings the history keeps.
    ///
    /// Longer than it was, now that the list is grouped by day: forty was a
    /// sensible length for a flat list one scrolls, and a short one for a
    /// list where a reader looks for "that note from last week".
    static let recentLimit = 100

    func recordRecent(_ relativePath: String, at now: Date = Date()) {
        recentPaths.removeAll { $0 == relativePath }
        recentPaths.insert(relativePath, at: 0)
        if recentPaths.count > Self.recentLimit {
            recentPaths.removeLast(recentPaths.count - Self.recentLimit)
        }
        openedAt[relativePath] = now
        // Only what the list still holds, so the dates cannot outlive it.
        openedAt = openedAt.filter { recentPaths.contains($0.key) }
        HeftDefaults.shared.set(recentPaths, forKey: recentsKey)
        saveOpeningDates()
        noteFrecency.record(relativePath)
    }

    private func saveOpeningDates() {
        HeftDefaults.shared.set(
            openedAt.mapValues(\.timeIntervalSince1970), forKey: openedAtKey
        )
    }

    /// Reviewing an agent's proposal for a note, which is attention too.
    ///
    /// Only the ranking, not the Recent list: that is a history of what was
    /// *opened*, and a review is not an opening — the note is already on
    /// screen and already in it. Deciding a hunk is a stronger signal than
    /// opening a note and looking away, and until now it counted for nothing,
    /// so a note worked through change by change sat below one glanced at.
    ///
    /// Reachable only from the review panel, which is the second door into the
    /// reader's index and has to stay one a person alone can walk through. An
    /// agent's own activity is recorded in a separate store for the reason
    /// this one exists: `heft propose` over thirty notes must not displace
    /// weeks of the reader's own signal.
    func recordReview(_ relativePath: String) {
        noteFrecency.record(relativePath)
    }

    /// A file moved: the Recent list, the reader's ranking and the agent's
    /// all follow it, since each is about the note and not the path.
    /// What the reader pinned in this vault. Read again whenever the search
    /// bar opens, since another Mac may have pinned something since.
    private(set) var pins = Pins()

    func reloadPins() {
        pins = Pins.load(from: root)
    }

    /// Pins `pin`, or unpins it, and writes the vault's pins at once.
    @discardableResult
    func togglePin(_ pin: Pins.Pin) -> Bool {
        reloadPins()
        let pinned = pins.toggle(pin)
        try? pins.save(to: root)
        return pinned
    }

    func replaceRecentPath(_ oldPath: String, with newPath: String) {
        reloadPins()
        if pins.values(of: .note).contains(oldPath) {
            pins.move(.note, from: oldPath, to: newPath)
            try? pins.save(to: root)
        }
        recentPaths = recentPaths.map { $0 == oldPath ? newPath : $0 }
        if let opened = openedAt.removeValue(forKey: oldPath) { openedAt[newPath] = opened }
        HeftDefaults.shared.set(recentPaths, forKey: recentsKey)
        saveOpeningDates()
        noteFrecency.move(oldPath, to: newPath)
        FrecencyStore.agentNotes(forVaultAt: root.path).move(oldPath, to: newPath)
    }

    /// Coalesced because iCloud and atomic saves arrive as event bursts.
    ///
    /// Two things keep this cheap enough to run on every event. The build
    /// starts from the previous index, so only notes whose file changed are
    /// read again; and nothing is published unless what the windows would see
    /// differs, because each published property reaches every window through
    /// `objectWillChange` and a redraw of the whole chrome costs more than the
    /// scan does. On an iCloud vault the daemon follows every save with a
    /// clone and an attribute rewrite of the same file, and those reloads now
    /// read nothing and publish nothing; the save itself re-reads one note
    /// and publishes only if a link, tag or attachment mention changed.
    func reload(immediately: Bool = false) {
        reloadTask?.cancel()
        let root = root
        let previous = latestIndex
        let cache = cache
        reloadTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            let scanned = await Task.detached(priority: .userInitiated) { () -> (VaultItem, VaultIndex, ObsidianSettings, [NoteRef], AppearancePreferences?) in
                let tree = VaultScanner.scan(root: root)
                // The first build of a process starts from what the last one
                // left on disk, so a cold start reads only what changed since.
                let base = previous.notes.isEmpty ? cache.load(vault: root) ?? previous : previous
                let index = VaultIndex.build(root: tree, reusing: base)
                if index.notesRead > 0 { cache.save(index, vault: root) }
                return (tree, index, ObsidianSettings.load(vaultRoot: root), index.notesByLastEdit,
                        AppearancePreferences.load(fromVault: root))
            }.value
            guard !Task.isCancelled, let self else { return }
            latestIndex = scanned.1
            let treeChanged = tree != scanned.0
            if treeChanged || scanned.1.notesRead > 0 {
                recentlyEdited = scanned.3
                contentChanges.send()
            }
            if treeChanged { tree = scanned.0 }
            if treeChanged || !scanned.1.answersMatch(index) { index = scanned.1 }
            if settings != scanned.2 { settings = scanned.2 }
            // Colours chosen on the phone arrive with the scan their file
            // change caused.
            AppearanceSync.read(scanned.4, in: root)
            // What makes a note findable by Siri rather than merely nameable
            // in a Heft action. Only when the tree moved: the notes Spotlight
            // is told about are the files that exist, and editing one changes
            // nothing about that.
            if treeChanged { donateToSpotlight(scanned.1, of: root) }
            // What it files lands in the vault, and the watcher brings it to
            // the review like any proposal.
            Task.detached(priority: .utility) { [conflictWatch] in
                await conflictWatch.collect(from: scanned.0, in: root)
            }
        }
    }

    private let conflictWatch = SyncConflicts.Watch()

    /// Every note asked about now and then, for the conflict whose file
    /// never changed here because this Mac's version won. About half a
    /// second for a vault of seven hundred notes, so not after every save.
    private func pollConflicts() -> Task<Void, Never> {
        Task { [weak self, conflictWatch] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard let self, let tree = self.tree else { continue }
                let root = self.root
                await Task.detached(priority: .utility) {
                    await conflictWatch.collect(from: tree, in: root, everything: true)
                }.value
            }
        }
    }
    private var conflictPoll: Task<Void, Never>?

    /// Hands the vault to Spotlight, off the reload's path.
    ///
    /// Detached and unawaited: indexing is an improvement, and a vault that
    /// cannot be donated still opens, searches and captures. Coalesced,
    /// because a folder being moved reports many changes and each one would
    /// otherwise re-donate every note in the vault.
    private func donateToSpotlight(_ index: VaultIndex, of root: URL) {
        donationTask?.cancel()
        donationTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await NoteIndexing.donate(index.notes, in: root, vaultIndex: index)
        }
    }

    /// Waits until no reload is pending, including one that replaced the one
    /// running when this was called. For tests; the app never waits on it.
    func awaitReload() async {
        while let task = reloadTask {
            await task.value
            if reloadTask == task { break }
        }
    }

    private func vaultDidChangeOnDisk() {
        // A figure exported again changes no note, so nothing else here would
        // redraw it. Published only when one did, for the reason above.
        if ImageCache.refreshChanged() { objectWillChange.send() }
        diskChanges.send()
        takeTypingEdits()
        reload()
    }
}

/// Owns shared vault sessions and exclusive editor leases.
@MainActor
final class VaultRegistry: ObservableObject {
    @Published var presentationModel: AppModel?
    private final class WeakSession {
        weak var value: VaultSession?
        init(_ value: VaultSession) { self.value = value }
    }

    private final class WeakWindow {
        weak var value: NSWindow?
        init(_ value: NSWindow) { self.value = value }
    }

    private final class WeakModel {
        weak var value: AppModel?
        init(_ value: AppModel) { self.value = value }
    }

    private var sessions: [String: WeakSession] = [:]
    private var documentOwners: [String: UUID] = [:]
    private var focusedFolders: [UUID: String] = [:]
    private var workspaceWindows: [UUID: WeakWindow] = [:]
    private var workspaceModels: [UUID: WeakModel] = [:]

    /// Whether any workspace window is open now. A window built while none
    /// is, after the first of the process, is a reopen.
    var hasOpenWorkspace: Bool {
        workspaceModels.values.contains { $0.value != nil }
    }
    private var windowOpeners: [UUID: (WorkspaceDescriptor) -> Void] = [:]
    /// For a launch with nothing to restore: the vault chosen in Settings ▸
    /// Startup, else the one opened last. Not the vault chosen for captures:
    /// that answers where a Spotlight capture goes, and choosing it must not
    /// also change what opens.
    var launchVaultURL: URL? {
        LaunchVaultPreference.url
    }

    nonisolated static let recentVaultsKey = "dev.stenglein.Heft.recentVaults"

    /// Every vault opened, most recent first. Stored as written; what is
    /// still *there* is decided at read time by `recentVaults`.
    @Published private(set) var recentVaultPaths: [String] =
        HeftDefaults.shared.stringArray(forKey: VaultRegistry.recentVaultsKey) ?? []

    /// The recents that can actually be opened right now.
    ///
    /// A vault in iCloud Drive can be evicted, moved or renamed between
    /// sessions, and a menu entry that errors when clicked is worse than one
    /// that is not offered. The stored list is left alone, so a vault on a
    /// volume that comes back is not forgotten for having been away.
    var recentVaults: [(url: URL, label: String)] {
        let live = recentVaultPaths.filter {
            FileManager.default.fileExists(atPath: $0)
        }
        return zip(live, RecentVaults.labels(for: live)).map {
            (URL(fileURLWithPath: $0, isDirectory: true), $1)
        }
    }

    func clearRecentVaults() {
        recentVaultPaths = []
        HeftDefaults.shared.removeObject(forKey: Self.recentVaultsKey)
    }

    func session(for url: URL) -> VaultSession {
        let root = url.standardizedFileURL
        // Recorded before the early return: reopening a vault that is already
        // running has to promote it too, or the pair being switched between
        // never reorders.
        recordRecentVault(root.path)
        if let existing = sessions[root.path]?.value { return existing }
        AppearanceSync.openVaults = { [weak self] in
            MainActor.assumeIsolated { self?.sessions.values.compactMap { $0.value?.root } ?? [] }
        }
        let session = VaultSession(root: root)
        sessions[root.path] = WeakSession(session)
        HeftDefaults.shared.set(root.path, forKey: CaptureVaultPreference.defaultsKey)
        // Flushed rather than left to be written whenever the system decides.
        //
        // This is where Spotlight capture files things, and it is read by a
        // *separate process* — the App Intent, or the `heft` command. Left in
        // cfprefsd's cache it survives a normal quit and not a crash or a
        // battery running out, and the capture then goes to whichever vault
        // was open before that.
        HeftDefaults.shared.synchronize()
        return session
    }

    private func recordRecentVault(_ path: String) {
        let updated = RecentVaults.recording(path, in: recentVaultPaths)
        guard updated != recentVaultPaths else { return }
        recentVaultPaths = updated
        HeftDefaults.shared.set(updated, forKey: Self.recentVaultsKey)
    }

    /// The model of the window in front, for panes that have to say something
    /// about the vault actually open rather than about settings in the abstract.
    ///
    /// Settings is its own scene and owns no vault, so without this a pane can
    /// only describe rules; with it, it can show what those rules would do to
    /// the note being looked at.
    var frontmostModel: AppModel? {
        // `NSApplication.shared` rather than `NSApp`: the latter is an
        // implicitly unwrapped optional and is nil until an application
        // instance exists, which crashes anything asking this outside the app —
        // a snapshot harness, say.
        for window in NSApplication.shared.orderedWindows where window.isVisible {
            guard let owner = workspaceWindows.first(where: { $0.value.value === window })?.key,
                  let model = workspaceModels[owner]?.value
            else { continue }
            return model
        }
        return workspaceModels.values.compactMap(\.value).first
    }

    func activeSession(containing url: URL) -> VaultSession? {
        let path = url.standardizedFileURL.path
        return sessions.values.compactMap(\.value)
            .filter { path == $0.root.path || path.hasPrefix($0.root.path + "/") }
            .max { $0.root.path.count < $1.root.path.count }
    }

    func activeSession(nestedInside url: URL) -> VaultSession? {
        let path = url.standardizedFileURL.path
        return sessions.values.compactMap(\.value).first {
            $0.root.path.hasPrefix(path + "/")
        }
    }

    enum VaultOpenResolution {
        case open(WorkspaceDescriptor)
        case overlapping(vaultName: String)
    }

    /// Shared by every "open this folder as a vault" entry point (the File
    /// menu's Open Vault in New Window, and the toolbar scope picker falling
    /// back to it for a folder outside the current vault) so they agree on
    /// reusing an already-open containing vault versus refusing a nested one.
    func resolveOpen(for url: URL) -> VaultOpenResolution {
        let chosen = url.standardizedFileURL
        if let containing = activeSession(containing: chosen) {
            let root = containing.root.path
            let scope = chosen.path == root ? nil : String(chosen.path.dropFirst(root.count + 1))
            return .open(WorkspaceDescriptor(vaultPath: root, scopePath: scope))
        }
        if let nested = activeSession(nestedInside: chosen) {
            return .overlapping(vaultName: nested.root.lastPathComponent)
        }
        return .open(WorkspaceDescriptor(vaultPath: chosen.path))
    }

    /// Opens whatever `path` names, for the `heft` command line tool.
    ///
    /// The rule is `resolveOpen`'s, so a path means the same thing here as it
    /// does everywhere else in the app: inside a vault that is already open it
    /// focuses a window on that folder, and otherwise the folder becomes a
    /// vault of its own. A window already showing that vault and folder is
    /// raised rather than duplicated, because `heft .` twice in a terminal
    /// should not leave two identical windows.
    ///
    /// Returns false when there is nothing to open or no window to open it
    /// with, which is what tells `IntentNavigation` to hold the request until
    /// a workspace exists.
    @discardableResult
    func openPath(_ path: String) -> Bool {
        guard let normalized = PathInput.normalize(path) else { return false }
        let url = URL(fileURLWithPath: normalized).standardizedFileURL

        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
            return false
        }

        // A note in a vault that is already open belongs in one of its
        // windows, which is exactly what the App Intent route works out.
        if !isFolder.boolValue, let session = activeSession(containing: url),
           openFromIntent(url, in: session.root) {
            return true
        }

        let folder = isFolder.boolValue ? url : url.deletingLastPathComponent()
        guard case .open(var descriptor) = resolveOpen(for: folder) else { return false }
        if !isFolder.boolValue {
            let root = descriptor.vaultPath ?? folder.path
            descriptor.notePath = url.path.hasPrefix(root + "/")
                ? String(url.path.dropFirst(root.count + 1))
                : url.lastPathComponent
        }

        if descriptor.notePath == nil, let owner = window(showing: descriptor) {
            focusWindow(owner: owner)
            return true
        }
        guard let opener = preferredWindowOpener() else { return false }
        opener(descriptor)
        return true
    }

    /// An open window already on the same vault and focused folder.
    private func window(showing descriptor: WorkspaceDescriptor) -> UUID? {
        workspaceModels.first { _, weakModel in
            guard let model = weakModel.value else { return false }
            return model.vaultRoot?.standardizedFileURL.path == descriptor.vaultPath
                && model.scopePath == descriptor.scopePath
        }?.key
    }

    func claim(_ url: URL, for owner: UUID) -> Bool {
        let path = url.standardizedFileURL.path
        if let current = documentOwners[path], current != owner { return false }
        documentOwners[path] = owner
        return true
    }

    func release(_ url: URL, for owner: UUID) {
        let path = url.standardizedFileURL.path
        if documentOwners[path] == owner { documentOwners.removeValue(forKey: path) }
    }

    func releaseAll(for owner: UUID) {
        documentOwners = documentOwners.filter { $0.value != owner }
        focusedFolders.removeValue(forKey: owner)
        workspaceWindows.removeValue(forKey: owner)
        workspaceModels.removeValue(forKey: owner)
        windowOpeners.removeValue(forKey: owner)
    }

    func register(
        model: AppModel,
        openWindow: @escaping (WorkspaceDescriptor) -> Void
    ) {
        workspaceModels[model.workspaceID] = WeakModel(model)
        windowOpeners[model.workspaceID] = openWindow
    }

    func register(window: NSWindow, for owner: UUID) {
        workspaceWindows[owner] = WeakWindow(window)
        // The window may arrive while a save is already blocked, and it
        // arrives after the note it is showing was opened, so it is told
        // about both rather than waiting for the next change.
        let model = workspaceModels[owner]?.value
        window.isDocumentEdited = model?.saveIsBlocked ?? false
        window.showDocumentIcon(for: model?.current?.url)
        MacHandoff.offer(model?.current, in: model?.vaultRoot, on: window)
    }

    /// A note open on another device: the same path in an open vault,
    /// preferring the one whose folder has the same name.
    func continueHandoff(_ note: HandoffNote) -> Bool {
        let roots = workspaceModels.values.compactMap { $0.value?.vaultRoot?.standardizedFileURL }
        let ordered = roots.filter { $0.lastPathComponent == note.vault }
            + roots.filter { $0.lastPathComponent != note.vault }
        for root in ordered {
            let url = root.appendingPathComponent(note.path)
            if FileManager.default.fileExists(atPath: url.path), openFromIntent(url, in: root) {
                return true
            }
        }
        return false
    }

    func window(for owner: UUID) -> NSWindow? {
        workspaceWindows[owner]?.value
    }

    /// Brings forward the window that already owns the note's writable buffer.
    /// Returns false only when a stale lease has outlived its window.
    func focusWindowEditing(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        guard let owner = documentOwners[path] else { return false }
        guard let window = workspaceWindows[owner]?.value else {
            documentOwners.removeValue(forKey: path)
            workspaceWindows.removeValue(forKey: owner)
            return false
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return true
    }

    /// Opens an intent target in the best existing workspace. A focused-folder
    /// window is eligible only when the target lies inside its scope; otherwise
    /// the action creates a new full-vault window instead of changing that
    /// window's browsing boundary behind the user's back.
    func openFromIntent(_ url: URL, in vaultRoot: URL) -> Bool {
        let target = url.standardizedFileURL
        let root = vaultRoot.standardizedFileURL
        guard target.path.hasPrefix(root.path + "/") else { return false }

        if documentOwners[target.path] != nil, focusWindowEditing(target) {
            return true
        }

        guard let targetRef = NoteRef(url: target, vaultRoot: root) else { return false }
        let relativePath = String(target.path.dropFirst(root.path.count + 1))
        let eligible = workspaceModels.compactMap { owner, weakModel -> (UUID, AppModel)? in
            guard let model = weakModel.value,
                  model.vaultRoot?.standardizedFileURL == root,
                  model.isInScope(targetRef) else { return nil }
            return (owner, model)
        }

        let ordered = eligible.sorted { lhs, rhs in
            intentWindowScore(owner: lhs.0) > intentWindowScore(owner: rhs.0)
        }
        for (owner, model) in ordered {
            model.open(targetRef)
            guard model.current?.url.standardizedFileURL == target else { continue }
            focusWindow(owner: owner)
            return true
        }

        guard let opener = preferredWindowOpener() else { return false }
        opener(WorkspaceDescriptor(vaultPath: root.path, notePath: relativePath))
        return true
    }

    private func intentWindowScore(owner: UUID) -> Int {
        guard let window = workspaceWindows[owner]?.value else { return 0 }
        if window.isKeyWindow { return 2 }
        if window.isMainWindow { return 1 }
        return 0
    }

    private func preferredWindowOpener() -> ((WorkspaceDescriptor) -> Void)? {
        if let keyOwner = workspaceWindows.first(where: { $0.value.value?.isKeyWindow == true })?.key,
           let opener = windowOpeners[keyOwner] {
            return opener
        }
        return windowOpeners.values.first
    }

    private func focusWindow(owner: UUID) {
        guard let window = workspaceWindows[owner]?.value else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func updateFocus(root: URL, scopePath: String?, for owner: UUID) {
        guard let scopePath else {
            focusedFolders.removeValue(forKey: owner)
            return
        }
        focusedFolders[owner] = root.appendingPathComponent(scopePath).standardizedFileURL.path
    }

    func isFocusedByAnotherWindow(_ folder: URL, excluding owner: UUID) -> Bool {
        let path = folder.standardizedFileURL.path
        return focusedFolders.contains { candidateOwner, candidate in
            candidateOwner != owner && (candidate == path || candidate.hasPrefix(path + "/"))
        }
    }

    func isClaimedByAnotherWindow(_ url: URL, excluding owner: UUID, includingDescendants: Bool = false) -> Bool {
        let path = url.standardizedFileURL.path
        return documentOwners.contains { candidate, candidateOwner in
            guard candidateOwner != owner else { return false }
            return candidate == path || (includingDescendants && candidate.hasPrefix(path + "/"))
        }
    }
}

extension NSWindow {
    /// Puts the note's file behind the window title, as its document icon.
    ///
    /// The icon is what a reader drags into a terminal or the Finder to get
    /// at the note itself, and ⌘-clicking the title walks up the folders it
    /// sits in. Shown rather than left to appear on hover, which is what a
    /// title bar does by default since Big Sur: a handle nobody knows is
    /// there is not a handle.
    func showDocumentIcon(for url: URL?) {
        representedURL = url
        standardWindowButton(.documentIconButton)?.isHidden = url == nil
    }
}
