import Foundation

enum MeetingStoreError: LocalizedError {
    case missingNote(UUID)
    case incompatibleNote

    var errorDescription: String? {
        switch self {
        case .incompatibleNote:
            return "Cadence left an incompatible meeting note unchanged."
        case .missingNote:
            return "Cadence could not find that meeting note."
        }
    }
}

struct QuarantinedMeetingFile: Equatable, Sendable {
    var originalFileName: String
    var quarantineFileName: String
    var reason: String
}

struct MeetingStoreLoadResult: Equatable, Sendable {
    var notes: [MeetingNote]
    var quarantinedFiles: [QuarantinedMeetingFile]
    var deferredFileCount = 0
    var pendingSaves: [MeetingStore.PendingSave] = []

    static let empty = MeetingStoreLoadResult(notes: [], quarantinedFiles: [])
}

final class MeetingStore {
    private let directoryURL: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    fileprivate struct FileRevision: Equatable, Sendable {
        let volume: UInt64
        let inode: UInt64
        let bytes: UInt64
        let modified: Date
    }
    private var knownFiles: [UUID: FileRevision] = [:]

    private func revision(of url: URL) throws -> FileRevision {
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let volume = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let bytes = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else {
            throw MeetingStoreError.incompatibleNote
        }
        return FileRevision(volume: volume.uint64Value, inode: inode.uint64Value, bytes: bytes.uint64Value, modified: modified)
    }

    convenience init(directoryURL: URL? = nil, fileManager: FileManager = .default) throws {
        let url = try directoryURL ?? Self.defaultDirectoryURL(fileManager: fileManager)
        self.init(deferredDirectory: url, fileManager: fileManager)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
    }

    init(deferredDirectory: URL, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.directoryURL = deferredDirectory

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    func loadNotes() throws -> [MeetingNote] {
        return try loadNotesWithDiagnostics().notes
    }

    private func isDirectory(_ url: URL) -> Bool {
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType == .typeDirectory
    }

    func loadNotesWithDiagnostics() throws -> MeetingStoreLoadResult {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        guard isDirectory(directoryURL) else { throw MeetingStoreError.incompatibleNote }
        let entries = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        )
        let fileURLs = entries.filter { $0.pathExtension.lowercased() == "json" }

        var notes = [MeetingNote]()
        var quarantinedFiles = [QuarantinedMeetingFile]()

        // Quarantined notes can still own audio on future launches.
        // A crash during a first save can leave a staged note. It may
        // still own audio. Do not delete it or infer that audio is free.
        var deferred = entries.filter { $0.pathExtension == "pending" }.count
        for folder in entries where folder.lastPathComponent.lowercased() == "quarantine" {
            guard isDirectory(folder), let files = try? fileManager.contentsOfDirectory(atPath: folder.path) else {
                deferred += 1
                continue
            }
            deferred += files.filter { $0.lowercased().hasSuffix(".json") }.count
        }
        var seen = Set<UUID>()
        for fileURL in fileURLs {
            guard fileURL.pathExtension == "json", !fileURL.hasDirectoryPath else {
                deferred += 1
                continue
            }
            // Read and write failures are not evidence of corruption. A
            // newer schema may also contain fields this binary cannot decode.
            guard let before = try? revision(of: fileURL),
                  let data = try? Data(contentsOf: fileURL), (try? revision(of: fileURL)) == before else {
                deferred += 1
                continue
            }
            let decoded: MeetingNote
            do {
                let header = try decoder.decode(Version.self, from: data)
                guard header.hasKnownFields, header.hasSupportedVersion else {
                    deferred += 1
                    continue
                }
                // A valid header may precede enum cases or nested fields
                // introduced by another build. Leave the file in place.
                guard let note = try? decoder.decode(MeetingNote.self, from: data) else {
                    deferred += 1
                    continue
                }
                decoded = note
            } catch {
                if (try? revision(of: fileURL)) == before,
                   let moved = try? self.quarantine(fileURL: fileURL, reason: "Invalid meeting note data") {
                    quarantinedFiles.append(moved)
                } else { deferred += 1 }
                continue
            }
            guard fileURL.lastPathComponent == self.fileURL(for: decoded.id).lastPathComponent,
                  seen.insert(decoded.id).inserted else {
                deferred += 1
                continue
            }
            knownFiles[decoded.id] = before
            let note = migrated(decoded)
            notes.append(note)
            if note.schemaVersion != decoded.schemaVersion {
                do { try save(note) } catch { deferred += 1 }
            }
        }

        let sortedNotes = notes.sorted { lhs, rhs in
            if lhs.updatedAt == rhs.updatedAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.updatedAt > rhs.updatedAt
        }

        return MeetingStoreLoadResult(notes: sortedNotes, quarantinedFiles: quarantinedFiles, deferredFileCount: deferred,
                                      pendingSaves: pendingSaves(in: entries))
    }

    struct PendingSave: Equatable, Sendable, Identifiable {
        let id: UUID
        let noteID: UUID
        let title: String
        fileprivate let revision: FileRevision
    }

    private struct SavedIdentity: Decodable {
        let id: UUID
        let schemaVersion: Int
    }

    private func pendingSaves(in entries: [URL]) -> [PendingSave] {
        let candidates = entries.compactMap { file -> PendingSave? in
            let name = file.lastPathComponent
            guard name.hasSuffix(".pending"),
                  let id = UUID(uuidString: String(name.dropFirst().dropLast(8))),
                  name == ".\(id.uuidString).pending",
                  let before = try? revision(of: file),
                  let data = try? Data(contentsOf: file),
                  (try? revision(of: file)) == before,
                  let version = try? decoder.decode(Version.self, from: data), version.hasKnownFields,
                  let header = try? decoder.decode(SavedIdentity.self, from: data),
                  header.schemaVersion == MeetingNote.currentSchemaVersion,
                  knownFiles[header.id] == nil,
                  !fileManager.fileExists(atPath: fileURL(for: header.id).path),
                  let note = try? decoder.decode(MeetingNote.self, from: data), note.id == header.id
            else { return nil }
            return PendingSave(id: id, noteID: note.id, title: note.title, revision: before)
        }
        let groups = Dictionary(grouping: candidates, by: \.noteID)
        return candidates.filter { groups[$0.noteID]?.count == 1 }
            .sorted { $0.revision.modified > $1.revision.modified }
    }

    // Leave the live write and audio inventories unchanged until the next launch.
    func restorePending(_ save: PendingSave) throws {
        guard isDirectory(directoryURL) else { throw MeetingStoreError.incompatibleNote }
        let entries = try fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)
        let staged = directoryURL.appendingPathComponent(".\(save.id.uuidString).pending")
        guard pendingSaves(in: entries).contains(save), try revision(of: staged) == save.revision
        else { throw MeetingStoreError.incompatibleNote }
        try fileManager.moveItem(at: staged, to: fileURL(for: save.noteID))
    }

    private struct Version: Decodable {
        private struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }

        // Use the same keys as the actual encoders. A successful decode
        // alone would silently drop additions made by a newer client.
        private struct KnownObject<Keys: CodingKey>: Decodable {
            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: Key.self)
                for key in fields.allKeys {
                    guard Keys(stringValue: key.stringValue) != nil else {
                        throw MeetingStoreError.incompatibleNote
                    }
                    switch key.stringValue {
                    case "audioWindows":
                        _ = try fields.decodeIfPresent([KnownObject<TranscriptAudioWindow.CodingKeys>].self, forKey: key)
                    case "actionItems":
                        _ = try fields.decodeIfPresent([KnownObject<MeetingActionItem.CodingKeys>].self, forKey: key)
                    default: break
                    }
                }
            }
        }

        private static func inspectChildren(_ header: KeyedDecodingContainer<MeetingNote.CodingKeys>) throws {
            typealias Segment = KnownObject<TranscriptSegment.CodingKeys>
            _ = try header.decodeIfPresent([Segment].self, forKey: .transcriptSegments)
            _ = try header.decodeIfPresent([String: [Segment]].self, forKey: .retainedLiveDraftByRecording)
            _ = try header.decodeIfPresent(KnownObject<MeetingSummary.CodingKeys>.self, forKey: .summary)
            _ = try header.decodeIfPresent([KnownObject<MeetingAudioRecordingMetadata.CodingKeys>].self, forKey: .audioRecordings)
            _ = try header.decodeIfPresent([KnownObject<MeetingSpeakerIdentity.CodingKeys>].self, forKey: .speakers)
        }

        let hasKnownFields: Bool
        let hasSupportedVersion: Bool

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            let knownRoot = fields.allKeys.allSatisfy { MeetingNote.CodingKeys(rawValue: $0.stringValue) != nil }
            let header = try decoder.container(keyedBy: MeetingNote.CodingKeys.self)
            let supported: Bool
            if header.contains(.schemaVersion) {
                let version = try? header.decode(Int.self, forKey: .schemaVersion)
                supported = version.map { (0...MeetingNote.currentSchemaVersion).contains($0) } ?? false
            } else {
                supported = true
            }
            hasSupportedVersion = supported
            // Unknown children are deferred in place, never quarantined.
            hasKnownFields = supported && knownRoot && (try? Self.inspectChildren(header)) != nil
        }
    }

    /// Read-only preflight before removing audio. Do not reload, migrate,
    /// quarantine or refresh write baselines as a side effect of this check.
    func inventoryIsCurrent() -> Bool {
        guard isDirectory(directoryURL), let files = try? fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)
        else { return false }
        let notes = files.filter { $0.pathExtension.lowercased() == "json" }
        guard notes.count == knownFiles.count,
              !files.contains(where: { $0.pathExtension == "pending" }) else { return false }
        for file in notes {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  file.lastPathComponent == fileURL(for: id).lastPathComponent,
                  let known = knownFiles[id], (try? revision(of: file)) == known else { return false }
        }
        for quarantine in files where quarantine.lastPathComponent.lowercased() == "quarantine" {
            guard isDirectory(quarantine), let entries = try? fileManager.contentsOfDirectory(atPath: quarantine.path),
                  !entries.contains(where: { $0.lowercased().hasSuffix(".json") }) else { return false }
        }
        return true
    }

    private func checkExistingFile(_ url: URL, id: UUID) throws {
        guard isDirectory(directoryURL), let known = knownFiles[id], try revision(of: url) == known else {
            throw MeetingStoreError.incompatibleNote
        }
    }

    func save(_ note: MeetingNote) throws {
        guard (0...MeetingNote.currentSchemaVersion).contains(note.schemaVersion) else { throw MeetingStoreError.incompatibleNote }
        var noteToSave = note
        noteToSave.schemaVersion = MeetingNote.currentSchemaVersion
        let data = try encoder.encode(noteToSave)
        let url = fileURL(for: note.id)
        if knownFiles[note.id] != nil {
            try checkExistingFile(url, id: note.id)
            try data.write(to: url, options: [.atomic])
        } else {
            // A matching header alone never authorizes replacing a file.
            // Stage the complete first save beside its destination. Moving
            // it into place must fail if another writer already created it.
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            guard isDirectory(directoryURL) else { throw MeetingStoreError.incompatibleNote }
            let staged = directoryURL.appendingPathComponent(".\(UUID().uuidString).pending")
            try data.write(to: staged, options: .atomic)
            defer { try? fileManager.removeItem(at: staged) }
            try fileManager.moveItem(at: staged, to: url)
        }
        knownFiles[note.id] = try revision(of: url)
    }

    func delete(id: UUID) throws {
        let url = fileURL(for: id)
        guard fileManager.fileExists(atPath: url.path) else {
            throw MeetingStoreError.missingNote(id)
        }
        try checkExistingFile(url, id: id)
        try fileManager.removeItem(at: url)
        knownFiles.removeValue(forKey: id)
    }

    func search(_ notes: [MeetingNote], query: String) -> [MeetingNote] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedQuery.isEmpty else { return notes }

        let overlap = normalizedQuery.contains(" ") ? normalizedQuery.count : 0
        return notes.filter { note in
            // Every local recap derives from these passages. Avoid joining a
            // whole meeting on each keystroke or matching removed summary text.
            if note.title.localizedCaseInsensitiveContains(normalizedQuery)
                || note.userNotes.localizedCaseInsensitiveContains(normalizedQuery) { return true }
            var boundary = ""
            for segment in note.transcriptSegments {
                if segment.text.localizedCaseInsensitiveContains(normalizedQuery) { return true }
                guard overlap > 0 else { continue }
                // Preserve phrase matches across any number of short blocks.
                // Carry at most one query length, never a second transcript.
                if !boundary.isEmpty {
                    let bridge = boundary + " " + String(segment.text.prefix(overlap))
                    if bridge.localizedCaseInsensitiveContains(normalizedQuery) { return true }
                    let suffix = segment.text.suffix(overlap)
                    boundary = suffix.startIndex == segment.text.startIndex ? String(bridge.suffix(overlap)) : String(suffix)
                } else {
                    boundary = String(segment.text.suffix(overlap))
                }
            }
            return false
        }
    }

    private func fileURL(for id: UUID) -> URL {
        directoryURL.appendingPathComponent(id.uuidString, isDirectory: false).appendingPathExtension("json")
    }

    private func migrated(_ note: MeetingNote) -> MeetingNote {
        var migratedNote = note
        if migratedNote.schemaVersion < 1 {
            migratedNote.schemaVersion = MeetingNote.currentSchemaVersion
        }
        return migratedNote
    }

    private func quarantine(fileURL: URL, reason: String) throws -> QuarantinedMeetingFile {
        let quarantineDirectory = directoryURL.appendingPathComponent("Quarantine", isDirectory: true)
        try fileManager.createDirectory(at: quarantineDirectory, withIntermediateDirectories: true)

        guard isDirectory(quarantineDirectory) else { throw MeetingStoreError.incompatibleNote }
        let originalFileName = fileURL.lastPathComponent
        let quarantineFileName = "\(fileURL.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).json"
        let quarantineURL = quarantineDirectory.appendingPathComponent(quarantineFileName, isDirectory: false)
        try fileManager.moveItem(at: fileURL, to: quarantineURL)

        return QuarantinedMeetingFile(
            originalFileName: originalFileName,
            quarantineFileName: quarantineFileName,
            reason: reason
        )
    }

    private static func defaultDirectoryURL(fileManager: FileManager) throws -> URL {
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )

        return applicationSupport
            .appendingPathComponent("Cadence", isDirectory: true)
            .appendingPathComponent("MeetingNotes", isDirectory: true)
    }
}
