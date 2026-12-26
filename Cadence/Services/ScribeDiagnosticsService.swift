import Darwin
import Foundation

protocol ScribeDiagnosticsPersisting: Sendable {
    func load() async throws -> Data?
    func save(_ data: Data) async throws
    func clear() async throws
}

actor FileScribeDiagnosticsStorage: ScribeDiagnosticsPersisting {
    private let fileURL: URL

    init(fileURL: URL = FileScribeDiagnosticsStorage.defaultFileURL()) {
        self.fileURL = fileURL
    }

    func load() async throws -> Data? {
        do {
            let values = try fileURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true,
                  let size = values.fileSize, size <= 1_048_576 else { throw CocoaError(.fileReadCorruptFile) }
            return try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    func save(_ data: Data) async throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let staged = directory.appendingPathComponent(".\(UUID().uuidString).pending")
        let descriptor = Darwin.open(staged.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { _ = Darwin.unlink(staged.path) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
        guard Darwin.rename(staged.path, fileURL.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func clear() async throws {
        // An unexpected directory at the file path must never be removed recursively.
        if Darwin.unlink(fileURL.path) != 0 && errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
    }

    nonisolated private static func defaultFileURL() -> URL {
        let root = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return root
            .appendingPathComponent("Cadence", isDirectory: true)
            .appendingPathComponent("ScribeDiagnostics", isDirectory: true)
            .appendingPathComponent("events.json", isDirectory: false)
    }
}

actor ScribeDiagnosticsService {
    static let maximumEventCount = 200
    static let maximumAge: TimeInterval = 7 * 24 * 60 * 60

    private let storage: any ScribeDiagnosticsPersisting
    private let now: @Sendable () -> Date
    private var ring: [ScribeDiagnosticEvent] = []
    private var pendingRead: (id: UUID, task: Task<Data?, Error>)?
    private var recordedDuringRead: [ScribeDiagnosticEvent] = []
    private var pendingWrite: (canCoalesce: Bool, task: Task<Bool, Never>)?
    private var clearRevision = UUID()
    private var canPersist = true

    init(
        storage: any ScribeDiagnosticsPersisting = FileScribeDiagnosticsStorage(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storage = storage
        self.now = now
    }

    func load() async {
        if pendingRead == nil {
            let prior = pendingWrite?.task
            let task = Task { [storage] in
                _ = await prior?.value
                try Task.checkCancellation()
                return try await storage.load()
            }
            pendingRead = (UUID(), task)
        }
        guard let read = pendingRead else { return }
        let result = await read.task.result
        // A storage reader can finish even after cancellation. Clear retires
        // the snapshot before waiting for any prior disk operations.
        guard pendingRead?.id == read.id else { return }
        pendingRead = nil
        let additions = recordedDuringRead
        recordedDuringRead.removeAll()
        let previous: [ScribeDiagnosticEvent]
        switch result {
        case .success(nil):
            previous = []
        case .success(let data?):
            guard let envelope = try? JSONDecoder().decode(ScribeDiagnosticRingEnvelope.self, from: data),
                  envelope.schemaVersion == ScribeDiagnosticRingEnvelope.currentSchemaVersion else {
                canPersist = false
                return
            }
            previous = envelope.events
        case .failure:
            // Never replace an unreadable or newer file with a partial ring.
            canPersist = false
            return
        }
        canPersist = true
        ring = Self.retained(previous + additions, at: now())
        if ring != previous { _ = await scheduleWrite()?.value }
    }

    func record(_ event: ScribeDiagnosticEvent) {
        let date = now()
        let item = event.timestamped(Self.roundedToMinute(date))
        ring.append(item)
        prune(at: date)
        if pendingRead != nil {
            recordedDuringRead.append(item)
            if recordedDuringRead.count > Self.maximumEventCount { recordedDuringRead.removeFirst() }
        } else {
            scheduleWrite()
        }
    }

    func events() -> [ScribeDiagnosticEvent] {
        let count = ring.count
        prune(at: now())
        if count != ring.count { scheduleWrite() }
        return ring
    }

    @discardableResult
    func clear() async -> Bool {
        clearRevision = UUID()
        pendingRead?.task.cancel()
        pendingRead = nil
        recordedDuringRead.removeAll()
        ring.removeAll()
        canPersist = true
        return await enqueue(nil).value
    }

    func flush() async {
        let revision = clearRevision
        if pendingRead != nil { await load() }
        guard revision == clearRevision else { return }
        prune(at: now())
        _ = await scheduleWrite()?.value
    }

    func replaceForTesting(_ events: [ScribeDiagnosticEvent]) {
        ring = events
    }

    static func retained(_ events: [ScribeDiagnosticEvent], at date: Date) -> [ScribeDiagnosticEvent] {
        let oldest = date.addingTimeInterval(-maximumAge)
        let valid = events.compactMap { event -> ScribeDiagnosticEvent? in
            let stamp = roundedToMinute(event.timestamp)
            guard stamp >= oldest, event.timestamp <= date else { return nil }
            return event.timestamped(stamp)
        }
        return Array(valid.suffix(maximumEventCount))
    }

    private func prune(at date: Date) {
        let oldest = date.addingTimeInterval(-Self.maximumAge)
        ring.removeAll { $0.timestamp < oldest || $0.timestamp > date }
        if ring.count > Self.maximumEventCount { ring.removeFirst(ring.count - Self.maximumEventCount) }
    }

    @discardableResult
    private func scheduleWrite() -> Task<Bool, Never>? {
        guard canPersist, pendingRead == nil,
              let data = try? JSONEncoder().encode(ScribeDiagnosticRingEnvelope(events: ring)) else { return nil }
        return enqueue(data)
    }

    // Only a pending save can be superseded. A clear stays in the chain even
    // if a new record arrives while the file is being removed.
    private func enqueue(_ data: Data?) -> Task<Bool, Never> {
        let prior = pendingWrite
        if prior?.canCoalesce == true { prior?.task.cancel() }
        let job = Task { [storage] in
            _ = await prior?.task.value
            do {
                if let data {
                    try Task.checkCancellation()
                    try await storage.save(data)
                } else {
                    try await storage.clear()
                }
                return true
            } catch { return false }
        }
        pendingWrite = (data != nil, job)
        return job
    }

    static func roundedToMinute(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 60) * 60)
    }
}
