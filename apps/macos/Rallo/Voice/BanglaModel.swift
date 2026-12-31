import Foundation

/// Finds, downloads and deletes tinyasr's Bangla model (0026). Nothing leaves
/// the Mac except the download the user asks for.
struct BanglaModel {
    /// One gzipped file of the pinned tinyasr commit, and what it unpacks to.
    struct File: Equatable, Sendable {
        let name: String
        let gzipSize: Int64
        let gzipSHA256: String
        let size: Int64
        let sha256: String
    }

    /// The verified files on disk.
    struct Files: Equatable, Sendable {
        let model: URL
        let vad: URL
    }

    static let commit = "c2e03f26442ab2e4b9e14c3919a85eede2f86d84"
    static let sizeLabel = "38 MB"
    static let recognizer = File(name: "bn.tzf", gzipSize: 35_834_382,
                                 gzipSHA256: "acf676cdf33b97072f83224a5af7af105f1a4d86d7e448b6a4afc5d387cba791",
                                 size: 40_115_488, sha256: "4ffebaba81f6b29ea4a17e36c7027469b582ef53bd813c640176db3418bb8d04")
    static let voiceActivity = File(name: "silero_vad.onnx", gzipSize: 1_936_861,
                                    gzipSHA256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13",
                                    size: 2_204_103, sha256: "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31")

    static func url(for file: File) -> URL {
        URL(string: "https://raw.githubusercontent.com/dkaraush/tinyasr/\(commit)/models/\(file.name).gz")!
    }

    let folder: URL
    private let model: File
    private let vad: File
    private let fetch: ParakeetModel.Fetch

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         model: File = Self.recognizer, vad: File = Self.voiceActivity,
         fetch: @escaping ParakeetModel.Fetch = { try await ModelDownloader.fetch(from: $0, to: $1, written: $2) }) {
        folder = home.appendingPathComponent(".cache/tinyasr/\(Self.commit)")
        self.model = model
        self.vad = vad
        self.fetch = fetch
    }

    func path(_ file: File) -> URL { folder.appendingPathComponent(file.name) }

    private func isVerified(_ file: File) -> Bool {
        WhisperModel.verified(path(file), size: file.size, sha256: file.sha256)
    }

    /// Both files, if installed and intact. Hashing, when needed, runs off the main thread.
    func locate() async -> Files? {
        let this = self
        return await Task.detached {
            this.isVerified(this.model) && this.isVerified(this.vad) ? Files(model: this.path(this.model), vad: this.path(this.vad)) : nil
        }.value
    }

    /// Downloads, verifies, unpacks and installs what isn't already intact;
    /// cancelling the calling task cancels the transfer. Each file appears
    /// under its name only once its unpacked bytes match the pin.
    func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let this = self
        let todo = await Task.detached { [this.model, this.vad].filter { !this.isVerified($0) } }.value
        let total = Double(todo.reduce(0) { $0 + $1.gzipSize })
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var done: Int64 = 0
        for file in todo {
            let partial = folder.appendingPathComponent("\(file.name).gz.rallo-download")
            defer { try? fm.removeItem(at: partial) }
            let base = done
            try await fetch(Self.url(for: file), partial) { progress(min(1, Double(base + $0) / total)) }
            try Task.checkCancellation()
            try await Task.detached {
                guard try WhisperModel.sha256(of: partial) == file.gzipSHA256 else { throw WhisperModelError.hashMismatch }
                let unpacked = this.folder.appendingPathComponent("\(file.name).rallo-download")
                defer { try? FileManager.default.removeItem(at: unpacked) }
                guard let data = Self.gunzip(try Data(contentsOf: partial)) else { throw WhisperModelError.hashMismatch }
                try data.write(to: unpacked)
                guard try WhisperModel.sha256(of: unpacked) == file.sha256 else { throw WhisperModelError.hashMismatch }
                let destination = this.path(file)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: unpacked, to: destination)
            }.value
            done += file.gzipSize
        }
    }

    /// Unpacks gzip whose header has at most a file name, as the pinned files do.
    /// Foundation inflates raw deflate only, so the header and the 8-byte trailer come off.
    static func gunzip(_ data: Data) -> Data? {
        let bytes = Data(data)  // indices from 0
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8, bytes[3] & ~0x08 == 0 else { return nil }
        var start = 10
        if bytes[3] & 0x08 != 0 {
            guard let end = bytes[start...].firstIndex(of: 0) else { return nil }
            start = end + 1
        }
        guard start < bytes.count - 8 else { return nil }
        return try? (bytes[start..<(bytes.count - 8)] as NSData).decompressed(using: .zlib) as Data
    }

    /// Removes the model's folder; it holds nothing else.
    func delete() { try? FileManager.default.removeItem(at: folder) }
}
