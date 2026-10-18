import Foundation

/// One HTTP request to a local app backend. The response head arrives first and the body follows
/// in the chunks the backend writes, so endless responses (audio, video) can be relayed as they come.
final class DeliveryUpstream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var head: CheckedContinuation<HTTPURLResponse, Error>?
    private var body: AsyncThrowingStream<Data, Error>.Continuation?

    static func open(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        try await DeliveryUpstream().start(request)
    }

    private func start(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            continuation.onTermination = { [weak self] _ in self?.cancel() }
            lock.withLock { body = continuation }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.dataTask(with: request)
        lock.withLock {
            self.session = session
            self.task = task
        }
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { head = continuation }
                task.resume()
            }
        } onCancel: {
            cancel()
        }
        return (response, stream)
    }

    private func cancel() {
        let (task, session) = lock.withLock { (self.task, self.session) }
        task?.cancel()
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let pending = lock.withLock { () -> CheckedContinuation<HTTPURLResponse, Error>? in
            defer { head = nil }
            return head
        }
        if let http = response as? HTTPURLResponse {
            pending?.resume(returning: http)
            completionHandler(.allow)
        } else {
            pending?.resume(throwing: URLError(.badServerResponse))
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let continuation = lock.withLock { body }
        continuation?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (pending, continuation) = lock.withLock { () -> (CheckedContinuation<HTTPURLResponse, Error>?, AsyncThrowingStream<Data, Error>.Continuation?) in
            defer { head = nil; body = nil }
            return (head, body)
        }
        pending?.resume(throwing: error ?? URLError(.badServerResponse))
        if let error, (error as? URLError)?.code != .cancelled {
            continuation?.finish(throwing: error)
        } else {
            continuation?.finish()
        }
        session.finishTasksAndInvalidate()
    }
}
