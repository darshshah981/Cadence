import Foundation

struct ScribeHTTPResponse: Sendable {
    let data: Data
    let response: HTTPURLResponse
}

enum ScribeHTTPTransportError: Error, Equatable, Sendable {
    case cancelled
    case timedOut
    case redirected
    case bodyTooLarge
    case invalidResponse
    case url(URLError.Code)
}

/// One monotonic budget for the selected action, including model discovery,
/// eligibility queries and the synthetic compatibility check.
enum ScribeValidationBudget {
    static let duration: Duration = .seconds(15)
    @TaskLocal static var deadline: ContinuousClock.Instant?

    static func remaining() throws -> Duration {
        try Task.checkCancellation()
        guard let deadline else { return duration }
        let left = ContinuousClock().now.duration(to: deadline)
        guard left > .zero else { throw ScribeHTTPTransportError.timedOut }
        return min(duration, left)
    }

    /// A setup action still needs to unwind URLSession, report errors and
    /// update its form after the last byte. Reserve that time once across all
    /// discovery and validation requests owned by the same setup action.
    static func networkTimeRemaining() throws -> Duration {
        let left = try remaining()
        guard deadline != nil else { return left }
        let network = left - .milliseconds(250)
        guard network > .zero else { throw ScribeHTTPTransportError.timedOut }
        return network
    }
}

protocol ScribeHTTPTransporting: Sendable {
    func send(_ request: URLRequest, deadline: Duration) async throws -> ScribeHTTPResponse
}

final class ScribeHTTPTransport: ScribeHTTPTransporting, @unchecked Sendable {
    static let maximumResponseBytes = 1_024 * 1_024

    private let delegate: ScribeHTTPTransportDelegate
    private let configuration: URLSessionConfiguration
    private let sessionLock = NSLock()
    private var retainedSession: URLSession?

    private var session: URLSession {
        sessionLock.withLock {
            if let retainedSession { return retainedSession }
            let created = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            retainedSession = created
            return created
        }
    }

    init(
        configuration: URLSessionConfiguration = ScribeHTTPTransport.ephemeralConfiguration(),
        maximumResponseBytes: Int = ScribeHTTPTransport.maximumResponseBytes
    ) {
        self.configuration = configuration
        self.delegate = ScribeHTTPTransportDelegate(maximumResponseBytes: maximumResponseBytes)
    }

    deinit { retainedSession?.invalidateAndCancel() }

    func send(_ request: URLRequest, deadline: Duration) async throws -> ScribeHTTPResponse {
        // The caller sees the same cancellation whether it arrives before
        // registration, while the request is in flight or just before return.
        guard !Task.isCancelled else { throw ScribeHTTPTransportError.cancelled }
        guard deadline > .zero else { throw ScribeHTTPTransportError.timedOut }
        let expires = ContinuousClock().now.advanced(by: deadline)
        let task = session.dataTask(with: request)
        let response: ScribeHTTPResponse = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.register(task: task, expires: expires, continuation: continuation)
            }
        } onCancel: {
            self.delegate.cancel(task: task, error: .cancelled)
        }
        guard !Task.isCancelled else { throw ScribeHTTPTransportError.cancelled }
        guard ContinuousClock().now < expires else { throw ScribeHTTPTransportError.timedOut }
        return response
    }

    static func ephemeralConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        return configuration
    }
}

private final class ScribeHTTPTransportDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private final class Pending {
        var data = Data()
        var response: HTTPURLResponse?
        let continuation: CheckedContinuation<ScribeHTTPResponse, Error>
        var deadlineTask: Task<Void, Never>?

        init(continuation: CheckedContinuation<ScribeHTTPResponse, Error>) {
            self.continuation = continuation
        }
    }

    private let maximumResponseBytes: Int
    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]

    init(maximumResponseBytes: Int) {
        self.maximumResponseBytes = maximumResponseBytes
    }

    func register(
        task: URLSessionDataTask,
        expires: ContinuousClock.Instant,
        continuation: CheckedContinuation<ScribeHTTPResponse, Error>
    ) {
        let item = Pending(continuation: continuation)
        // Install the timeout and the continuation together. If cancellation
        // ran before registration, the task must never be resumed.
        let rejection: ScribeHTTPTransportError? = lock.withLock {
            guard !Task.isCancelled else { return .cancelled }
            guard ContinuousClock().now < expires else { return .timedOut }
            item.deadlineTask = Task { [weak self, weak task] in
                do { try await ContinuousClock().sleep(until: expires, tolerance: .zero) }
                catch { return }
                guard let self, let task else { return }
                self.cancel(task: task, error: .timedOut)
            }
            pending[task.taskIdentifier] = item
            return nil
        }
        if let rejection {
            task.cancel()
            continuation.resume(throwing: rejection)
        } else if Task.isCancelled {
            cancel(task: task, error: .cancelled)
        } else {
            task.resume()
        }
    }

    func cancel(task: URLSessionTask, error: ScribeHTTPTransportError) {
        let item = take(taskIdentifier: task.taskIdentifier)
        task.cancel()
        item?.deadlineTask?.cancel()
        item?.continuation.resume(throwing: error)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
        cancel(task: task, error: .redirected)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let response = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            cancel(task: dataTask, error: .invalidResponse)
            return
        }
        guard response.expectedContentLength <= Int64(maximumResponseBytes) else {
            cancel(task: dataTask, error: .bodyTooLarge)
            completionHandler(.cancel)
            return
        }
        let accepted = lock.withLock {
            guard let item = pending[dataTask.taskIdentifier] else { return false }
            item.response = response
            return true
        }
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var overflowed = false
        lock.withLock {
            guard let item = pending[dataTask.taskIdentifier] else { return }
            if item.data.count + data.count > maximumResponseBytes {
                overflowed = true
            } else {
                item.data.append(data)
            }
        }
        if overflowed {
            cancel(task: dataTask, error: .bodyTooLarge)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let item = take(taskIdentifier: task.taskIdentifier) else { return }
        item.deadlineTask?.cancel()
        if let error {
            let code = (error as? URLError)?.code ?? URLError.Code(rawValue: (error as NSError).code)
            let transportError: ScribeHTTPTransportError = code == .cancelled
                ? .cancelled
                : .url(code)
            item.continuation.resume(throwing: transportError)
            return
        }
        guard let response = item.response else {
            item.continuation.resume(throwing: ScribeHTTPTransportError.invalidResponse)
            return
        }
        item.continuation.resume(returning: ScribeHTTPResponse(data: item.data, response: response))
    }

    private func take(taskIdentifier: Int) -> Pending? {
        lock.withLock { pending.removeValue(forKey: taskIdentifier) }
    }
}
