import Darwin
import Foundation
import MachO
@testable import Cadence

// Terminate this disposable process precisely after the first save is complete
// and protected, before FileManager promotes its staged note. No app is killed.
private final class StopBeforePromotion: FileManager, @unchecked Sendable {
    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        guard srcURL.pathExtension == "pending", dstURL.pathExtension == "json",
              srcURL.deletingLastPathComponent() == dstURL.deletingLastPathComponent(),
              dstURL.lastPathComponent == StorageFaults.pending.uuidString + ".json" else {
            throw StorageFaults.Refusal.boundary
        }
        _exit(77)
    }
}

@main
private enum StorageFaults {
    enum Refusal: Error { case scope, boundary, damaged, migration, space, retry, recovery, deletion }
    static let original = UUID(uuidString: "7512F86F-83DF-4D10-B087-493ADD805916")!
    static let pending = UUID(uuidString: "0614121C-5208-4884-96F6-98BC9DAC3B8A")!
    static let fresh = UUID(uuidString: "1D703961-F369-4762-A818-361476A33074")!
    static let migrated = UUID(uuidString: "625F79EA-E957-4B96-A8D2-E3B07B6C11A6")!
    static let future = UUID(uuidString: "42E6A1E3-CECC-4000-9280-B4D651AA212B")!
    static let bad = UUID(uuidString: "89EE10E1-7376-4896-B1F9-1D7363A8CF85")!
    static let small = "A saved example."
    static let large = String(repeating: "1234567890abcdef", count: 131_072)

    static func main() {
        do { try run() }
        catch let fault as Refusal { print("storage check refused", fault); exit(1) }
        catch { print("storage check error", (error as NSError).domain, (error as NSError).code); exit(1) }
    }

    static func run() throws {
        let args = CommandLine.arguments
        let manager = FileManager.default
        let root = URL(fileURLWithPath: manager.currentDirectoryPath, isDirectory: true).resolvingSymlinksInPath()
        guard args.count == 4, let nonce = UUID(uuidString: args[2]),
              root.lastPathComponent == "case-" + nonce.uuidString,
              try Data(contentsOf: root.appendingPathComponent(".fixture")) == Data(nonce.uuidString.utf8),
              let capacity = try manager.attributesOfFileSystem(forPath: root.path)[.systemSize] as? NSNumber,
              (8_388_608...67_108_864).contains(capacity.intValue) else { throw Refusal.scope }
        let actual = (0..<_dyld_image_count()).compactMap { index -> String? in
            guard let name = _dyld_get_image_name(index) else { return nil }
            let url = URL(fileURLWithPath: String(cString: name)).resolvingSymlinksInPath()
            return url.lastPathComponent == "Cadence Debug.debug.dylib" ? url.path : nil
        }
        guard actual == [URL(fileURLWithPath: args[3]).resolvingSymlinksInPath().path] else { throw Refusal.scope }
        let notes = root.appendingPathComponent("notes", isDirectory: true)
        func file(_ id: UUID) -> URL { notes.appendingPathComponent(id.uuidString + ".json") }
        func open() throws -> MeetingStore { try MeetingStore(directoryURL: notes) }
        func history(_ id: UUID, bytes: String) -> MeetingNote {
            MeetingNote(id: id, title: "Synthetic storage check", userNotes: bytes)
        }
        func snapshot(_ id: UUID) throws -> Data { try Data(contentsOf: file(id)) }
        func lowSpace(_ action: () throws -> Void) throws {
            do { try action() } catch {
                let error = error as NSError
                if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError { return }
                if error.domain == NSPOSIXErrorDomain && error.code == ENOSPC { return }
                throw error
            }
            throw Refusal.space
        }

        switch args[1] {
        case "stage":
            let store = try MeetingStore(directoryURL: notes, fileManager: StopBeforePromotion())
            try store.save(history(pending, bytes: small))
            throw Refusal.boundary
        case "recover":
            let store = try open()
            let loaded = try store.loadNotesWithDiagnostics()
            guard loaded.notes.isEmpty, loaded.pendingSaves.count == 1, loaded.deferredFileCount == 1,
                  let save = loaded.pendingSaves.first, save.noteID == pending else { throw Refusal.recovery }
            try store.restorePending(save)
            do { try store.restorePending(save); throw Refusal.recovery }
            catch MeetingStoreError.incompatibleNote {}
            let reopened = try open().loadNotesWithDiagnostics()
            guard reopened.notes.map(\.id) == [pending], reopened.notes.first?.userNotes == small,
                  reopened.pendingSaves.isEmpty, reopened.deferredFileCount == 0 else { throw Refusal.recovery }
            try store.save(history(original, bytes: small))
        case "pressure":
            let store = try open()
            guard try store.loadNotes().count == 2 else { throw Refusal.space }
            let previous = try snapshot(original)
            try lowSpace { try store.save(history(original, bytes: large)) }
            try lowSpace { try store.save(history(fresh, bytes: large)) }
            let checked = try open().loadNotesWithDiagnostics()
            guard try snapshot(original) == previous, checked.notes.count == 2, checked.pendingSaves.isEmpty,
                  checked.quarantinedFiles.isEmpty, checked.deferredFileCount == 0,
                  !manager.fileExists(atPath: file(fresh).path) else { throw Refusal.space }
        case "retry":
            let store = try open()
            guard try store.loadNotes().count == 2 else { throw Refusal.retry }
            try store.save(history(original, bytes: large))
            try store.save(history(fresh, bytes: large))
            let loaded = try open().loadNotesWithDiagnostics()
            guard loaded.notes.count == 3, loaded.notes.filter({ $0.userNotes == large }).count == 2,
                  loaded.notes.first(where: { $0.id == pending })?.userNotes == small else { throw Refusal.retry }
            let keep = try snapshot(original)
            try store.delete(id: fresh)
            guard try snapshot(original) == keep, !manager.fileExists(atPath: file(fresh).path),
                  try open().loadNotes().count == 2 else { throw Refusal.deletion }
        case "damaged":
            let before = try snapshot(original)
            let broken = Data("{\"schemaVersion\":1,\"id\":".utf8)
            let unknown = Data("{\"schemaVersion\":100,\"id\":\"\(future)\"}".utf8)
            let legacy = Data("{\"schemaVersion\":0,\"id\":\"\(migrated)\",\"userNotes\":\"Preserve me\"}".utf8)
            for (id, data) in [(bad, broken), (future, unknown), (migrated, legacy)] {
                try data.write(to: file(id), options: .withoutOverwriting)
            }
            let loaded = try open().loadNotesWithDiagnostics()
            guard loaded.quarantinedFiles.count == 1, let quarantined = loaded.quarantinedFiles.first,
                  quarantined.originalFileName == file(bad).lastPathComponent,
                  try Data(contentsOf: notes.appendingPathComponent("Quarantine")
                    .appendingPathComponent(quarantined.quarantineFileName)) == broken,
                  try snapshot(future) == unknown, try snapshot(original) == before,
                  loaded.notes.count == 3 else { throw Refusal.damaged }
            let second = try open().loadNotesWithDiagnostics()
            guard second.quarantinedFiles.isEmpty, second.deferredFileCount == 2,
                  try snapshot(future) == unknown, try snapshot(migrated) != legacy,
                  let note = second.notes.first(where: { $0.id == migrated }),
                  note.schemaVersion == MeetingNote.currentSchemaVersion,
                  note.userNotes == "Preserve me" else { throw Refusal.migration }
        default: throw Refusal.scope
        }
        print("storage phase passed", args[1])
    }
}
