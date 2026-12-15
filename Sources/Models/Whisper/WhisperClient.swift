// ABOUTME: App-side client for the AtelierWhisper XPC service: prepare and transcribe with deadlines.
// ABOUTME: Every call resolves exactly once — reply, connection error or deadline, whichever is first.

import Foundation

protocol WhisperTranscribing: Sendable {
    func prepare(modelPath: String, tokenizerFolder: String) async throws
    /// `partial`: a live transcription the service may drop for a final.
    func transcribe(_ samples: [Float], partial: Bool) async throws -> String
    /// Drops the partial the service is executing now, if any; queued
    /// partials, loads and finals are untouched. Fire and forget: nothing
    /// waits on a partial being given up.
    func cancelPartials()
}

extension Whisper {
    enum ClientError: Error, Equatable {
        case service(String)
        case interrupted
        case deadlineExceeded
    }

    static func encode(_ samples: [Float]) -> Data {
        WhisperWire.encode(samples)
    }

    static func decode(_ data: Data) -> [Float]? {
        WhisperWire.decode(data)
    }

    final class XPCClient: WhisperTranscribing {
        private let makeProxy: @Sendable (_ onError: @escaping @Sendable (any Error) -> Void) -> WhisperServiceProtocol?
        private let invalidate: @Sendable () -> Void
        private let prepareDeadline: Duration
        private let transcribeDeadline: Duration

        convenience init() {
            let link = Link(serviceName: Bundle.main.bundleIdentifier! + ".whisper")
            self.init(makeProxy: { link.proxy(onError: $0) }, invalidate: { link.invalidate() })
        }

        init(
            makeProxy: @escaping @Sendable (_ onError: @escaping @Sendable (any Error) -> Void) -> WhisperServiceProtocol?,
            invalidate: @escaping @Sendable () -> Void,
            prepareDeadline: Duration = .seconds(600),
            transcribeDeadline: Duration = .seconds(60)
        ) {
            self.makeProxy = makeProxy
            self.invalidate = invalidate
            self.prepareDeadline = prepareDeadline
            self.transcribeDeadline = transcribeDeadline
        }

        func prepare(modelPath: String, tokenizerFolder: String) async throws {
            try await call(deadline: prepareDeadline) { (proxy, finish: @escaping @Sendable (Result<Void, ClientError>) -> Void) in
                proxy.prepare(modelPath: modelPath, tokenizerFolder: tokenizerFolder) { error in
                    finish(error.map { .failure(.service($0)) } ?? .success(()))
                }
            }
        }

        func transcribe(_ samples: [Float], partial: Bool) async throws -> String {
            let data = Whisper.encode(samples)
            return try await call(deadline: transcribeDeadline) { proxy, finish in
                proxy.transcribe(samples: data, partial: partial) { text, error in
                    if let error {
                        finish(.failure(.service(error)))
                    } else {
                        finish(.success(text ?? ""))
                    }
                }
            }
        }

        /// Best effort, on a proxy whose errors go nowhere, like `recover`'s
        /// shutdown: a cancel that does not arrive costs only the wait it
        /// was meant to save.
        func cancelPartials() {
            makeProxy { _ in }?.cancelPartials()
        }

        private func call<T: Sendable>(
            deadline: Duration,
            _ send: (WhisperServiceProtocol, @escaping @Sendable (Result<T, ClientError>) -> Void) -> Void
        ) async throws -> T {
            try await withCheckedThrowingContinuation { continuation in
                let once = Once(continuation)
                guard let proxy = makeProxy({ _ in once.resume(.failure(.interrupted)) }) else {
                    once.resume(.failure(.interrupted))
                    return
                }
                let timer = Task { [self] in
                    guard await (try? Task.sleep(for: deadline)) != nil else { return }
                    // Claim before acting, so a reply racing the deadline cannot also resume,
                    // and finish the recovery before the caller sees the error.
                    once.resume(.failure(.deadlineExceeded)) { self.recover() }
                }
                once.onResolve { timer.cancel() }
                send(proxy) { once.resume($0) }
            }
        }

        /// A missed deadline means the service is stuck behind a hung WhisperKit call. Ask it
        /// to exit (best effort, on a proxy whose errors go nowhere), then drop the connection
        /// so the next call reconnects and launchd starts a fresh process.
        private func recover() {
            makeProxy { _ in }?.shutdown()
            invalidate()
        }
    }
}

extension Whisper.XPCClient {
    /// Resumes a continuation at most once; later replies, errors and deadlines are dropped.
    private final class Once<T: Sendable>: @unchecked Sendable {
        // @unchecked: every stored property is read and written only under `lock`.
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, any Error>?
        private var resolved: (@Sendable () -> Void)?

        init(_ continuation: CheckedContinuation<T, any Error>) {
            self.continuation = continuation
        }

        func onResolve(_ action: @escaping @Sendable () -> Void) {
            let fireNow = lock.withLock {
                guard continuation != nil else { return true }
                resolved = action
                return false
            }
            if fireNow {
                action()
            }
        }

        func resume(_ result: Result<T, Whisper.ClientError>, before: () -> Void = {}) {
            let claimed = lock.withLock {
                let taken = (continuation, resolved)
                continuation = nil
                resolved = nil
                return taken
            }
            guard let continuation = claimed.0 else { return }
            claimed.1?()
            before()
            continuation.resume(with: result.mapError { $0 as any Error })
        }
    }

    /// The live connection. Created lazily and dropped on invalidation, so a call after a
    /// deadline or a service crash reconnects instead of reusing a dead connection.
    private final class Link: @unchecked Sendable {
        // @unchecked: NSXPCConnection is not Sendable, and `connection` is read and replaced
        // only under `lock`. The connection's own methods are thread-safe.
        private let lock = NSLock()
        private let serviceName: String
        private var connection: NSXPCConnection?

        init(serviceName: String) {
            self.serviceName = serviceName
        }

        func proxy(onError: @escaping @Sendable (any Error) -> Void) -> WhisperServiceProtocol? {
            current().remoteObjectProxyWithErrorHandler(onError) as? WhisperServiceProtocol
        }

        func invalidate() {
            guard let old = lock.withLock({ () -> NSXPCConnection? in
                defer { connection = nil }
                return connection
            }) else { return }
            // Let anything already queued — the shutdown request in particular — go out first.
            old.scheduleSendBarrierBlock { old.invalidate() }
        }

        private func current() -> NSXPCConnection {
            lock.withLock {
                if let connection {
                    return connection
                }
                let fresh = NSXPCConnection(serviceName: serviceName)
                fresh.remoteObjectInterface = NSXPCInterface(with: WhisperServiceProtocol.self)
                fresh.invalidationHandler = { [weak self] in self?.forget(fresh) }
                fresh.resume()
                connection = fresh
                return fresh
            }
        }

        private func forget(_ dead: NSXPCConnection) {
            lock.withLock {
                if connection === dead {
                    connection = nil
                }
            }
        }
    }
}
