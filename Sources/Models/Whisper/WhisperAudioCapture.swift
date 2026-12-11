// ABOUTME: Microphone adapter for dictation: an AVAudioEngine input tap converted to 16 kHz mono Float32.
// ABOUTME: Conversion and RMS level run on the audio thread; only the result hops to the main actor.

import Accelerate
import AVFoundation

protocol WhisperAudioCapturing: AnyObject {
    /// Readies the engine without starting it, so the microphone indicator stays off.
    func prepare() throws
    /// Starts the microphone. `onSamples` receives 16 kHz mono samples and an RMS level in 0…1.
    func start(onSamples: @escaping @MainActor (_ samples: [Float], _ level: Float) -> Void) throws
    /// Removes the tap and stops the engine. Safe to call when not started.
    func stop()
}

extension Whisper {
    enum AudioCaptureError: Error {
        case unsupportedInputFormat
    }

    /// A thin hardware adapter with no unit test by design: everything that can
    /// be decided without a microphone lives in `Whisper.Session`.
    final class AudioCapture: WhisperAudioCapturing {
        static let sampleRate: Double = 16_000

        private let engine = AVAudioEngine()
        private var tapInstalled = false

        func prepare() throws {
            // Touching inputNode creates it; prepare() allocates resources. Neither starts capture.
            _ = engine.inputNode
            engine.prepare()
        }

        func start(onSamples: @escaping @MainActor (_ samples: [Float], _ level: Float) -> Void) throws {
            stop()
            let input = engine.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            guard
                inputFormat.sampleRate > 0,
                let outputFormat = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: Self.sampleRate,
                    channels: 1,
                    interleaved: false
                ),
                let converter = AVAudioConverter(from: inputFormat, to: outputFormat)
            else {
                throw AudioCaptureError.unsupportedInputFormat
            }
            converter.downmix = true
            let resampler = Resampler(converter: converter, outputFormat: outputFormat)

            input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
                guard let samples = resampler.convert(buffer), !samples.isEmpty else { return }
                let level = Self.rmsLevel(samples)
                Task { @MainActor in onSamples(samples, level) }
            }
            tapInstalled = true
            do {
                try engine.start()
            } catch {
                stop()
                throw error
            }
        }

        func stop() {
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            if engine.isRunning {
                engine.stop()
            }
        }

        static func rmsLevel(_ samples: [Float]) -> Float {
            var rms: Float = 0
            vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
            return min(max(rms, 0), 1)
        }
    }

    /// Converts tap buffers to the output format. Used only from the tap callback,
    /// which AVAudioEngine invokes serially on its audio thread — hence unchecked.
    private final class Resampler: @unchecked Sendable {
        private let converter: AVAudioConverter
        private let outputFormat: AVAudioFormat

        init(converter: AVAudioConverter, outputFormat: AVAudioFormat) {
            self.converter = converter
            self.outputFormat = outputFormat
        }

        func convert(_ buffer: AVAudioPCMBuffer) -> [Float]? {
            let ratio = outputFormat.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                return nil
            }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                if supplied {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                inputStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, let channel = output.floatChannelData?[0] else { return nil }
            return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        }
    }
}
