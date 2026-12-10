import Foundation
import TembraFluidAudio

enum SpeakerDiarizationEvent: Sendable {
    case stage(DiarizationStage)
    case progress(Double)
}

protocol SpeakerDiarizing: Sendable {
    func diarize(
        url: URL,
        receive: @escaping @Sendable (SpeakerDiarizationEvent) async throws -> Void
    ) async throws -> [SpeakerTurn]
}

actor FluidAudioDiarizationEngine: SpeakerDiarizing {
    func diarize(
        url: URL,
        receive: @escaping @Sendable (SpeakerDiarizationEvent) async throws -> Void
    ) async throws -> [SpeakerTurn] {
        try Task.checkCancellation()
        try await receive(.stage(.preparingModels))
        // From one voice: a dictated note or a monologue must not be split between two
        // invented speakers just to reach a minimum.
        let config = OfflineDiarizerConfig.default.withSpeakers(min: 1, max: 4)
        let manager = OfflineDiarizerManager(config: config)
        try await manager.prepareModels()
        try Task.checkCancellation()
        try await receive(.stage(.processing))
        let (progressStream, progressContinuation) = AsyncStream<Double>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        let progressTask = Task {
            for await value in progressStream {
                try Task.checkCancellation()
                try await receive(.progress(value))
            }
        }
        let result: DiarizationResult
        do {
            result = try await manager.process(url) { completed, total in
                guard total > 0 else { return }
                let value = min(1, max(0, Double(completed) / Double(total)))
                progressContinuation.yield(value)
            }
            progressContinuation.finish()
            try await progressTask.value
        } catch {
            progressContinuation.finish()
            progressTask.cancel()
            throw error
        }
        try Task.checkCancellation()
        return result.segments.map { segment in
            SpeakerTurn(
                engineSpeakerID: segment.speakerId,
                start: Double(segment.startTimeSeconds),
                end: Double(segment.endTimeSeconds),
                confidence: Double(segment.qualityScore)
            )
        }
    }
}
