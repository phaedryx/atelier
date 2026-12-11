// ABOUTME: AtelierWhisper XPC service entry point.
// ABOUTME: Exports WhisperServiceProtocol and bridges each call to the WhisperEngine actor.

import Foundation

final class WhisperService: NSObject, WhisperServiceProtocol {
    private let engine = WhisperEngine()

    func prepare(modelPath: String, tokenizerFolder: String, reply: @escaping @Sendable (String?) -> Void) {
        let engine = engine
        Task {
            do {
                try await engine.prepare(modelPath: modelPath, tokenizerFolder: tokenizerFolder)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func transcribe(samples: Data, reply: @escaping @Sendable (String?, String?) -> Void) {
        let engine = engine
        let floats = samples.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        Task {
            do {
                try await reply(engine.transcribe(floats), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }
}

final class ServiceDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: WhisperServiceProtocol.self)
        connection.exportedObject = WhisperService()
        connection.resume()
        return true
    }
}

let delegate = ServiceDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
