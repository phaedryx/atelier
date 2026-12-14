// ABOUTME: Speech detection with Apple's on-device SoundAnalysis classifier.
// ABOUTME: Feeds a clip through the built-in sound classifier and reports its top voice confidence.

import AVFoundation
import CoreMedia
import Foundation
import os
import SoundAnalysis

extension Whisper {
    /// The classifier built into macOS (`SNClassifierIdentifier.version1`),
    /// so nothing is downloaded and audio never leaves the Mac. It labels
    /// one-second windows, half overlapping; the clip's confidence is the highest any window
    /// gave any voice label, so a word anywhere in a long hold counts.
    final class SoundAnalysisSpeechDetector: WhisperSpeechDetecting {
        /// The classifier's labels for a human voice. Intersected with what
        /// it actually knows, so a renamed label drops out rather than
        /// failing the request.
        static let voiceLabels: Set<String> = [
            "speech", "whispering", "conversation", "narration_monologue",
            "shout", "yell", "babbling",
        ]

        /// One window: a shorter clip is padded with silence to this so a
        /// quick "yes" is still classified.
        private static let minimumSamples = 16000

        private static let log = Logger(subsystem: "atelier", category: "whisper")

        func speechConfidence(in samples: [Float]) async -> Float {
            // Off the caller's actor: classification is synchronous work.
            await Task.detached(priority: .userInitiated) {
                Self.classify(samples)
            }.value
        }

        private static func classify(_ samples: [Float]) -> Float {
            guard !samples.isEmpty,
                  let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)
            else { return 0 }
            var padded = samples
            if padded.count < minimumSamples {
                padded += [Float](repeating: 0, count: minimumSamples - padded.count)
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(padded.count)),
                  let channel = buffer.floatChannelData?[0]
            else { return 0 }
            buffer.frameLength = AVAudioFrameCount(padded.count)
            padded.withUnsafeBufferPointer { source in
                channel.update(from: source.baseAddress!, count: padded.count)
            }

            do {
                let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
                // The default window is three seconds on macOS 26, and a clip
                // shorter than one window produces no result at all — every
                // short hold read as silence. One second (the classifier
                // accepts 0.5…15) catches a single word.
                request.windowDuration = CMTime(seconds: 1, preferredTimescale: 16000)
                request.overlapFactor = 0.5
                let labels = voiceLabels.intersection(request.knownClassifications)
                let observer = Observer(labels: labels)
                let analyzer = SNAudioStreamAnalyzer(format: format)
                try analyzer.add(request, withObserver: observer)
                analyzer.analyze(buffer, atAudioFramePosition: 0)
                analyzer.completeAnalysis()
                return observer.confidence
            } catch {
                // Fail open: with no classifier, transcribe as before rather
                // than silently drop every hold.
                log.error("Speech classifier unavailable: \(error.localizedDescription, privacy: .public)")
                return 1
            }
        }

        private final class Observer: NSObject, SNResultsObserving, @unchecked Sendable {
            private let labels: Set<String>
            private let lock = NSLock()
            private var best: Float = 0

            init(labels: Set<String>) {
                self.labels = labels
            }

            var confidence: Float {
                lock.withLock { best }
            }

            func request(_: any SNRequest, didProduce result: any SNResult) {
                guard let result = result as? SNClassificationResult else { return }
                let top = labels.compactMap { result.classification(forIdentifier: $0)?.confidence }.max() ?? 0
                lock.withLock { best = max(best, Float(top)) }
            }
        }
    }
}
