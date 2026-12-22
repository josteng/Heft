import Foundation

/// The versions of notes iCloud set aside, brought into the review.
///
/// When two devices write to one note without having seen each other's
/// version, iCloud makes one of them the file and keeps the other out of
/// sight, reachable only through `NSFileVersion`. Nothing in the folder says
/// so: a day's log was simply shorter. Each such version becomes a proposal
/// to add what only it holds, so it is read and decided where an agent's
/// changes are, on whichever device; the vault carries it to the others.
///
/// A version is marked resolved once its lines are safely in a proposal, not
/// when that is answered: iCloud passes the mark on, and a device that still
/// saw the version would otherwise ask again about something answered on
/// another one.
public enum SyncConflicts {

    /// One set-aside version of a note.
    public struct Version {
        public let text: String
        /// The device that saved it, as iCloud names it.
        public let device: String
        public let savedAt: Date
        /// Tells iCloud the version has been dealt with.
        let resolve: () throws -> Void

        init(text: String, device: String, savedAt: Date, resolve: @escaping () throws -> Void) {
            self.text = text
            self.device = device
            self.savedAt = savedAt
            self.resolve = resolve
        }
    }

    /// A note and what its set-aside versions would add to it.
    public struct Found {
        public let path: String
        public let current: String
        /// The note with everything only the other versions hold.
        public let combined: String
        public let versions: [Version]
    }

    /// The unresolved versions of the note at `url`, oldest first. Nil when
    /// there are some that cannot be read yet, or the note itself is older
    /// than what iCloud holds: comparing with that would ask about lines the
    /// newer note has.
    static func versions(of url: URL) -> [Version]? {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let keys: Set<URLResourceKey> = [.ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? fresh.resourceValues(forKeys: keys),
              values.ubiquitousItemHasUnresolvedConflicts == true
        else { return [] }
        guard values.ubiquitousItemDownloadingStatus == .current else { return nil }
        var result: [Version] = []
        for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
            guard let text = read(version) else { return nil }
            result.append(Version(
                text: text,
                device: version.localizedNameOfSavingComputer ?? "Another device",
                savedAt: version.modificationDate ?? .distantPast,
                resolve: {
                    version.isResolved = true
                }
            ))
        }
        return result.sorted { $0.savedAt < $1.savedAt }
    }

    /// Coordinated, which brings down a version iCloud has not yet.
    private static func read(_ version: NSFileVersion) -> String? {
        var text: String?
        NSFileCoordinator().coordinate(readingItemAt: version.url, options: [], error: nil) { url in
            text = NoteEncoding.read(url)
        }
        return text
    }

    /// What the versions of one note add up to; nil when there are none to
    /// deal with, or none that can be yet.
    static func found(
        at path: String, in root: URL, versions: (URL) -> [Version]? = SyncConflicts.versions
    ) -> Found? {
        let url = root.appendingPathComponent(path)
        guard let versions = versions(url), !versions.isEmpty,
              let current = NoteEncoding.read(url) else { return nil }
        let combined = versions.reduce(current) { ConflictMerge.combine(current: $0, other: $1.text) }
        return Found(path: path, current: current, combined: combined, versions: versions)
    }

    /// Every note in `paths` with versions set aside. Reads only.
    public static func all(among paths: [String], in root: URL) -> [Found] {
        paths.compactMap { found(at: $0, in: root) }
    }

    /// Files a proposal for each note in `paths` whose set-aside versions
    /// hold something it lacks, and marks the versions dealt with. Returns
    /// the paths to look at again: those with a version that is still
    /// arriving, or with an agent's proposal waiting, since one note holds
    /// one proposal.
    @discardableResult
    public static func collect(among paths: [String], in root: URL) -> Set<String> {
        collect(among: paths, in: root, versions: versions)
    }

    static func collect(
        among paths: [String], in root: URL, versions: (URL) -> [Version]?
    ) -> Set<String> {
        var later = Set<String>()
        for path in paths {
            var pending = false
            let found = found(at: path, in: root) { url in
                let list = versions(url)
                pending = list == nil
                return list
            }
            guard let found else {
                if pending { later.insert(path) }
                continue
            }
            do {
                guard try file(found, in: root) else {
                    later.insert(path)
                    continue
                }
                for version in found.versions { try version.resolve() }
            } catch {
                later.insert(path)
            }
        }
        return later
    }

    /// True once everything only the versions hold is in the note or in a
    /// proposal on disk.
    private static func file(_ found: Found, in root: URL) throws -> Bool {
        guard found.combined != found.current else { return true }
        let waiting = ProposalStore.all(in: root)
        let earlier = ProposalStore.conflict(forNote: found.path, among: waiting)
        if let earlier, !earlier.isSyncConflict { return false }

        var body = found.combined
        if let earlier {
            // Another version of a note still being decided about joins the
            // one waiting, so nothing already rejected there is asked again.
            body = found.versions.reduce(earlier.proposedText(for: found.current)) {
                ConflictMerge.combine(current: $0, other: $1.text)
            }
        }
        var devices: [String] = []
        for device in (earlier.map { [$0.agent] } ?? []) + found.versions.map(\.device)
        where !devices.contains(device) {
            devices.append(device)
        }
        let device = devices.count == 1 ? devices[0] : "Other devices"
        let name = (found.path as NSString).lastPathComponent
        let proposal = Proposal(
            id: earlier?.id ?? ProposalStore.identifier(
                summary: "icloud \((name as NSString).deletingPathExtension)", noteName: name,
                taken: Set(waiting.map(\.id))),
            notePath: found.path,
            base: found.current,
            body: body,
            agent: device,
            summary: devices.count == 1 ? "Lines only on \(device)" : "Lines only on other devices",
            createdAt: earlier?.createdAt ?? Date(),
            isSyncConflict: true
        )
        let url = try ProposalStore.write(proposal, in: root)
        // Read back before the versions are let go: after that this file is
        // the only place their lines are.
        return ProposalStore.read(url)?.body == body
    }

    /// Which notes to ask about on a scan. Asking costs about a millisecond a
    /// note and a scan follows every save, so only the notes whose file
    /// changed are asked about, and all of them now and then. Not enough on
    /// its own: on the device whose version won, the file does not change at
    /// all when the other arrives, so each app also asks about every note on
    /// a clock of its own, `everything` here or `collect(paths:)` for those
    /// iCloud has already flagged.
    ///
    /// An actor, so two scans close together do not both file the same version.
    public actor Watch {
        private var seen: [String: FileFingerprint] = [:]
        private var later = Set<String>()
        private var lastFull: Date?
        private static let fullEvery: TimeInterval = 300

        public init() {}

        func due(_ notes: [(path: String, fingerprint: FileFingerprint?)], now: Date = Date()) -> [String] {
            let full = lastFull.map { now.timeIntervalSince($0) >= Self.fullEvery } ?? true
            if full { lastFull = now }
            let due = notes.filter { full || later.contains($0.path) || seen[$0.path] != $0.fingerprint }
            seen = Dictionary(notes.compactMap { note in note.fingerprint.map { (note.path, $0) } },
                              uniquingKeysWith: { first, _ in first })
            return due.map(\.path)
        }

        /// Collects what the scan that found `tree` gives reason to look at;
        /// true when it looked at something.
        @discardableResult
        public func collect(from tree: VaultItem, in root: URL, everything: Bool = false) -> Bool {
            let notes = tree.flattened().filter { $0.isMarkdown && !$0.needsDownload }
            if everything { lastFull = nil }
            return collect(paths: due(notes.map { ($0.relativePath, $0.fingerprint) }), in: root)
        }

        /// Asks about these notes, vault-relative, whatever their files say.
        @discardableResult
        public func collect(paths: [String], in root: URL) -> Bool {
            let paths = Array(Set(paths).union(later))
            guard !paths.isEmpty else { return false }
            later = SyncConflicts.collect(among: paths, in: root)
            return true
        }

        /// Whether iCloud has set a version of the file at `url` aside, in
        /// values read with `flagKey` among their keys.
        public static let flagKey = URLResourceKey.ubiquitousItemHasUnresolvedConflictsKey
        public static func isFlagged(_ values: URLResourceValues?) -> Bool {
            values?.ubiquitousItemHasUnresolvedConflicts == true
        }
    }
}
