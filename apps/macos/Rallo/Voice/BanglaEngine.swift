import Foundation

enum BanglaEngineError: Error { case notLoaded }

/// tinyasr's Bangla model through the Rust core (0026). An actor so one
/// transcription runs at a time; it blocks its executor for well under a second.
actor BanglaEngine {
    static let shared = BanglaEngine()

    private var recognizer: BanglaRecognizer?
    private var idle: Task<Void, Never>?

    /// `files` come verified from `BanglaModel.locate()`.
    func load(_ files: BanglaModel.Files) throws {
        if recognizer == nil { recognizer = try BanglaRecognizer.load(model: files.model.path, vad: files.vad.path) }
        scheduleUnload()
    }

    /// Bangla only: `language` and `prompt` are ignored.
    func transcribe(samples: [Float], language: String, prompt: String) throws -> String {
        guard let recognizer else { throw BanglaEngineError.notLoaded }
        idle?.cancel()
        defer { scheduleUnload() }
        return try recognizer.transcribe(samples: samples)
    }

    func unload() {
        idle?.cancel()
        recognizer = nil
    }

    /// Let the model go after 10 idle minutes.
    private func scheduleUnload() {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(600))
            guard !Task.isCancelled else { return }
            await self?.unload()
        }
    }
}
