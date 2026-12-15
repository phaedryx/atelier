// ABOUTME: AtelierWhisper XPC service entry point.
// ABOUTME: Exports WhisperServiceProtocol and bridges each call to the WhisperEngine actor.

import Foundation

// WhisperKit must never reach the network (`download: false` covers only the
// model). Its tokenizer load falls back to a Hub download whenever the local
// tokenizer fails to load, and the vendored HubApi takes its host from
// HF_ENDPOINT (`HubApi.hfEndpointfromEnv`, read each time a HubApi is made) and
// has no HF_HUB_OFFLINE switch. A scheme URLSession does not support fails such
// a request at once, before any socket or DNS lookup; it must still parse,
// because HubApi force-unwraps `URL(string: endpoint)`. Set before anything
// else runs, so no HubApi can be made without it.
setenv("HF_ENDPOINT", "atelier-offline://huggingface.invalid", 1)

final class WhisperService: NSObject, WhisperServiceProtocol {
    private let engine = WhisperEngine.shared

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

    func transcribe(samples: Data, partial: Bool, reply: @escaping @Sendable (String?, String?) -> Void) {
        let engine = engine
        guard let floats = WhisperWire.decode(samples) else {
            reply(nil, "Malformed audio: \(samples.count) bytes is not a whole number of samples.")
            return
        }
        Task {
            do {
                try await reply(engine.transcribe(floats, partial: partial), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func cancelPartials() {
        let engine = engine
        Task {
            await engine.cancelPartials()
        }
    }

    /// Not routed through the engine: its serial chain is what a hung call blocks.
    /// launchd relaunches the service on the next connection.
    func shutdown() {
        exit(0)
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
