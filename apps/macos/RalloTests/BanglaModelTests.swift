import CryptoKit
import XCTest

final class BanglaModelTests: XCTestCase {
    private var home: URL!
    /// `printf 'bangla-model' | gzip`, once with a stored file name (as the pinned files have) and once without.
    private static let plain = Data("bangla-model".utf8)
    private static let gzip = Data(base64Encoded: "H4sICAAAAAAC/2JuAEtKzEvPSdTNzU9JzQEAJ8TK2QwAAAA=")!
    private static let gzipNoName = Data(base64Encoded: "H4sIAAAAAAAC/0tKzEvPSdTNzU9JzQEAJ8TK2QwAAAA=")!

    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private static func file(_ name: String, unpacked: String? = nil) -> BanglaModel.File {
        BanglaModel.File(name: name, gzipSize: Int64(gzip.count), gzipSHA256: hash(gzip),
                         size: Int64(plain.count), sha256: unpacked ?? hash(plain))
    }

    override func setUp() { home = FileManager.default.temporaryDirectory.appendingPathComponent("bangla-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func model(serving data: Data = gzip, unpacked: String? = nil, failOn failing: String? = nil) -> BanglaModel {
        BanglaModel(home: home, model: Self.file("bn.tzf", unpacked: unpacked), vad: Self.file("vad.onnx")) { url, destination, written in
            if let failing, url.path.hasSuffix(failing) { throw URLError(.cancelled) }
            try data.write(to: destination)
            written(Int64(data.count))
        }
    }

    private func contents(_ model: BanglaModel) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: model.folder.path)) ?? []).sorted()
    }

    func testPins() {
        XCTAssertEqual(BanglaModel.url(for: BanglaModel.recognizer).absoluteString,
                       "https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models/bn.tzf.gz")
        for file in [BanglaModel.recognizer, BanglaModel.voiceActivity] {
            XCTAssertEqual(file.sha256.count, 64)
            XCTAssertEqual(file.gzipSHA256.count, 64)
        }
    }

    func testGunzip() {
        XCTAssertEqual(BanglaModel.gunzip(Self.gzip), Self.plain)
        XCTAssertEqual(BanglaModel.gunzip(Self.gzipNoName), Self.plain)
        XCTAssertNil(BanglaModel.gunzip(Data()))
        XCTAssertNil(BanglaModel.gunzip(Data(repeating: 0x41, count: 64)))
    }

    func testDownloadInstallsLocatesAndDeletes() async throws {
        let model = model()
        let before = await model.locate()
        XCTAssertNil(before)
        try await model.download { _ in }
        let files = await model.locate()
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files).model), Self.plain)
        XCTAssertEqual(contents(model), ["bn.tzf", "vad.onnx"])
        model.delete()
        let after = await model.locate()
        XCTAssertNil(after)
    }

    func testWrongBytesAreRejectedPackedAndUnpacked() async {
        for bad in [model(serving: Data(repeating: 0, count: Self.gzip.count)), model(unpacked: String(repeating: "0", count: 64))] {
            do {
                try await bad.download { _ in }
                XCTFail("expected throw")
            } catch { XCTAssertTrue(error is WhisperModelError) }
            XCTAssertEqual(contents(bad), [])
        }
    }

    func testCancelledDownloadLeavesNoPartialFile() async {
        let model = model(failOn: "vad.onnx.gz")
        do {
            try await model.download { _ in }
            XCTFail("expected throw")
        } catch {}
        XCTAssertEqual(contents(model), ["bn.tzf"])  // finished and verified, so a retry skips it
        let files = await model.locate()
        XCTAssertNil(files)
    }

    // Needs the real model; skipped when it isn't installed.
    func testSilenceGivesNoText() async throws {
        guard let files = await BanglaModel().locate() else { throw XCTSkip("Bangla model not installed") }
        try await BanglaEngine.shared.load(files)
        for count in [0, 100, 16_000] {
            let text = try await BanglaEngine.shared.transcribe(samples: [Float](repeating: 0, count: count), language: "bn", prompt: "")
            XCTAssertEqual(text, "")
        }
    }
}
