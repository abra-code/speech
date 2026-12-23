import Foundation
import Testing

@testable import SpeechCore

/// A stub origin server. `URLProtocol` is the seam that makes the transfer
/// itself testable without a socket, which matters because the resume path is
/// where the one genuinely dangerous bug in this file lived: a download that
/// resumed across a changed upstream object produced a file of exactly the
/// right length, with the right magic bytes, made of two different revisions.
final class StubOrigin: URLProtocol, @unchecked Sendable {
    struct Response: Sendable {
        var body: Data
        /// Serve `200` with the whole body even when a `Range` was asked for,
        /// which is what a server without range support does.
        var ignoreRange = false
        var status: Int?
        /// Sent with the response, as Hugging Face sends `X-Error-Code`.
        var headers: [String: String] = [:]
        /// Answer a request for any other URL with a 302 to this one, as
        /// Hugging Face sends a download to its storage hosts.
        var redirectTo: URL? = nil
        /// Send no Content-Length, as a server that streams its answer does.
        var omitLength = false
        /// Send `body` with a forced `status`, which otherwise has none.
        var bodyWithStatus = false
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var response = Response(body: Data())
    nonisolated(unsafe) private static var requests: [URLRequest] = []

    static func serve(_ response: Response) {
        lock.withLock {
            self.response = response
            requests = []
        }
    }

    static var recorded: [URLRequest] { lock.withLock { requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (response, _) = Self.lock.withLock {
            Self.requests.append(self.request)
            return (Self.response, ())
        }
        if let target = response.redirectTo, request.url != target {
            let redirect = HTTPURLResponse(
                url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                headerFields: ["Location": target.absoluteString])!
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: redirect)
            return
        }
        let rangeHeader = request.value(forHTTPHeaderField: "Range")
        var start = 0
        if let rangeHeader, rangeHeader.hasPrefix("bytes="),
           let parsed = Int(rangeHeader.dropFirst("bytes=".count).dropLast()) {
            start = parsed
        }

        var status = response.status ?? 200
        var headers = response.headers
        var body = response.body

        if let forced = response.status {
            status = forced
            if !response.bodyWithStatus { body = Data() }
        } else if start > 0, !response.ignoreRange {
            guard start < response.body.count else {
                send(status: 416, headers: [:], body: Data())
                return
            }
            body = response.body.suffix(from: start)
            status = 206
            headers["Content-Range"] =
                "bytes \(start)-\(response.body.count - 1)/\(response.body.count)"
        }
        if !response.omitLength {
            headers["Content-Length"] = String(body.count)
        }
        send(status: status, headers: headers, body: body)
    }

    private func send(status: Int, headers: [String: String], body: Data) {
        let http = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubOrigin.self]
        return config
    }
}

@Suite("Resumable download", .serialized)
struct ResumableDownloadTests {
    static func makeBody(_ marker: UInt8, count: Int) -> Data {
        var data = Data("GGUF".utf8)
        data.append(Data(repeating: marker, count: count - 4))
        return data
    }

    static func withScratch(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    @Test("a whole file downloads and lands at the destination")
    func plainDownload() async throws {
        try await Self.withScratch { directory in
            let body = Self.makeBody(0xAA, count: 4096)
            StubOrigin.serve(.init(body: body))
            let destination = directory.appendingPathComponent("model.gguf")
            try await HuggingFace.download(
                repo: "org/repo", file: "model-Q8_0.gguf", to: destination,
                expectedSize: Int64(body.count), oid: "sha256:one",
                configuration: StubOrigin.configuration()) { _ in }

            #expect(try Data(contentsOf: destination) == body)
            // Neither the temp file nor the revision marker outlives the
            // transfer; a stray one would be the only non-model file in the row.
            #expect(!FileManager.default.fileExists(
                atPath: destination.appendingPathExtension("download").path))
            #expect(!FileManager.default.fileExists(
                atPath: destination.appendingPathExtension("download.oid").path))
        }
    }

    @Test("an interrupted transfer resumes from where it stopped")
    func resumesSameRevision() async throws {
        try await Self.withScratch { directory in
            let body = Self.makeBody(0xBB, count: 8192)
            let destination = directory.appendingPathComponent("model.gguf")
            // What a killed attempt leaves: the first 3000 bytes plus the marker
            // naming the revision they came from.
            try body.prefix(3000).write(to: destination.appendingPathExtension("download"))
            try Data("sha256:same".utf8).write(
                to: destination.appendingPathExtension("download.oid"))

            StubOrigin.serve(.init(body: body))
            try await HuggingFace.download(
                repo: "org/repo", file: "model-Q8_0.gguf", to: destination,
                expectedSize: Int64(body.count), oid: "sha256:same",
                configuration: StubOrigin.configuration()) { _ in }

            #expect(try Data(contentsOf: destination) == body)
            let sent = StubOrigin.recorded.first?.value(forHTTPHeaderField: "Range")
            #expect(sent == "bytes=3000-", "should have asked to resume, not restarted")
        }
    }

    /// The bug this whole mechanism exists for. Length, `Content-Range`, the
    /// final size check and the GGUF magic all pass on a file spliced from two
    /// revisions, because the header comes from the old one and the tail from
    /// the new one. Only the object id catches it.
    @Test("a changed upstream object restarts instead of splicing")
    func changedRevisionRestarts() async throws {
        try await Self.withScratch { directory in
            let old = Self.makeBody(0x11, count: 6000)
            let new = Self.makeBody(0x22, count: 8192)
            let destination = directory.appendingPathComponent("model.gguf")
            try old.prefix(3000).write(to: destination.appendingPathExtension("download"))
            try Data("sha256:old".utf8).write(
                to: destination.appendingPathExtension("download.oid"))

            StubOrigin.serve(.init(body: new))
            try await HuggingFace.download(
                repo: "org/repo", file: "model-Q8_0.gguf", to: destination,
                expectedSize: Int64(new.count), oid: "sha256:new",
                configuration: StubOrigin.configuration()) { _ in }

            let landed = try Data(contentsOf: destination)
            #expect(landed == new, "must be the new revision end to end")
            #expect(!landed.contains(0x11), "no byte of the old revision may survive")
            #expect(StubOrigin.recorded.first?.value(forHTTPHeaderField: "Range") == nil,
                    "a changed object must be fetched from the start")
        }
    }

    /// Without the object id there is nothing to pin bytes to, so a leftover
    /// partial must never be resumed onto.
    @Test("an unknown object id restarts rather than trusting the partial")
    func noOidRestarts() async throws {
        try await Self.withScratch { directory in
            let body = Self.makeBody(0xCC, count: 5000)
            let destination = directory.appendingPathComponent("model.gguf")
            try body.prefix(2000).write(to: destination.appendingPathExtension("download"))

            StubOrigin.serve(.init(body: body))
            try await HuggingFace.download(
                repo: "org/repo", file: "model-Q8_0.gguf", to: destination,
                expectedSize: Int64(body.count), oid: nil,
                configuration: StubOrigin.configuration()) { _ in }

            #expect(try Data(contentsOf: destination) == body)
            #expect(StubOrigin.recorded.first?.value(forHTTPHeaderField: "Range") == nil)
        }
    }

    /// A `200` to a ranged request means the server ignored `Range` and this
    /// body is the whole file. Appending is how a resume ends up exactly
    /// `resumeFrom` bytes too long.
    @Test("a server that ignores Range makes the download start over")
    func ignoredRangeTruncates() async throws {
        try await Self.withScratch { directory in
            let body = Self.makeBody(0xDD, count: 7000)
            let destination = directory.appendingPathComponent("model.gguf")
            try body.prefix(2500).write(to: destination.appendingPathExtension("download"))
            try Data("sha256:same".utf8).write(
                to: destination.appendingPathExtension("download.oid"))

            StubOrigin.serve(.init(body: body, ignoreRange: true))
            try await HuggingFace.download(
                repo: "org/repo", file: "model-Q8_0.gguf", to: destination,
                expectedSize: Int64(body.count), oid: "sha256:same",
                configuration: StubOrigin.configuration()) { _ in }

            let landed = try Data(contentsOf: destination)
            #expect(landed.count == body.count, "not 2500 bytes too long")
            #expect(landed == body)
        }
    }

    @Test("a body of the wrong length is refused and kept for a retry")
    func lengthMismatchIsRefused() async throws {
        try await Self.withScratch { directory in
            let body = Self.makeBody(0xEE, count: 4000)
            StubOrigin.serve(.init(body: body))
            let destination = directory.appendingPathComponent("model.gguf")
            await #expect(throws: SpeechError.self) {
                try await HuggingFace.download(
                    repo: "org/repo", file: "model-Q8_0.gguf", to: destination,
                    expectedSize: 999_999, oid: "sha256:one",
                    configuration: StubOrigin.configuration()) { _ in }
            }
            #expect(!FileManager.default.fileExists(atPath: destination.path),
                    "a rejected download must not be presented as the model")
        }
    }

    @Test("an HTTP error is reported and nothing is installed")
    func httpErrorIsReported() async throws {
        try await Self.withScratch { directory in
            StubOrigin.serve(.init(body: Data(), status: 404))
            let destination = directory.appendingPathComponent("model.gguf")
            let error = await #expect(throws: SpeechError.self) {
                try await HuggingFace.download(
                    repo: "org/repo", file: "model-Q8_0.gguf", to: destination,
                    expectedSize: 100, oid: "sha256:one",
                    configuration: StubOrigin.configuration()) { _ in }
            }
            #expect(error?.message == HuggingFace.refusal(status: 404, repo: "org/repo", file: "model-Q8_0.gguf"))
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    /// A gated repository lists its files, so `models add` gets as far as the
    /// download, which Hugging Face refuses with the same 401 as a missing
    /// repository. Only its error code says the terms were not accepted.
    @Test("a download refused for a gated repository says so")
    func gatedDownloadIsDescribed() async throws {
        try await Self.withScratch { directory in
            StubOrigin.serve(.init(body: Data(), status: 401, headers: ["X-Error-Code": "GatedRepo"]))
            let destination = directory.appendingPathComponent("model.gguf")
            let error = await #expect(throws: SpeechError.self) {
                try await HuggingFace.download(
                    repo: "org/gated", file: "model-Q8_0.gguf", to: destination,
                    configuration: StubOrigin.configuration()) { _ in }
            }
            #expect(error?.message == HuggingFace.refusal(
                status: 401, repo: "org/gated", file: "model-Q8_0.gguf", errorCode: "GatedRepo"))
            #expect(error?.message.hasPrefix("'org/gated' on Hugging Face asks people to accept its terms") == true)
        }
    }

    @Test("a repository listing Hugging Face refuses is described in plain words")
    func treeRefusalIsDescribed() async throws {
        try await Self.withScratch { _ in
            StubOrigin.serve(.init(body: Data(), status: 401))
            let session = URLSession(configuration: StubOrigin.configuration())
            let error = await #expect(throws: SpeechError.self) {
                _ = try await HuggingFace.tree(repo: "someone/no-such-model", session: session)
            }
            #expect(error?.message == HuggingFace.refusal(status: 401, repo: "someone/no-such-model"))
        }
    }

    @Test("a traversal component in a repo or file name is refused")
    func rejectsTraversal() async throws {
        try await Self.withScratch { directory in
            let destination = directory.appendingPathComponent("model.gguf")
            for (repo, file) in [("org/../../evil", "m.gguf"), ("org/repo", "../../evil")] {
                await #expect(throws: SpeechError.self) {
                    try await HuggingFace.download(
                        repo: repo, file: file, to: destination,
                        configuration: StubOrigin.configuration()) { _ in }
                }
            }
        }
    }

    @Test("a download follows a redirect to https")
    func followsHTTPSRedirect() async throws {
        try await Self.withScratch { directory in
            let body = Self.makeBody(0xCC, count: 2048)
            StubOrigin.serve(.init(body: body, redirectTo: URL(string: "https://cdn.example.com/blob")!))
            let destination = directory.appendingPathComponent("model.gguf")
            try await HuggingFace.download(
                repo: "org/repo", file: "model-Q8_0.gguf", to: destination,
                expectedSize: Int64(body.count), oid: "sha256:one",
                configuration: StubOrigin.configuration()) { _ in }
            #expect(try Data(contentsOf: destination) == body)
        }
    }

    @Test("a download refuses a redirect to plain http")
    func refusesHTTPRedirect() async throws {
        try await Self.withScratch { directory in
            let body = Self.makeBody(0xDD, count: 2048)
            StubOrigin.serve(.init(body: body, redirectTo: URL(string: "http://cdn.example.com/blob")!))
            let destination = directory.appendingPathComponent("model.gguf")
            let error = await #expect(throws: SpeechError.self) {
                try await HuggingFace.download(
                    repo: "org/repo", file: "model-Q8_0.gguf", to: destination,
                    expectedSize: Int64(body.count), oid: "sha256:one",
                    configuration: StubOrigin.configuration()) { _ in }
            }
            #expect(error?.message.contains("which is not https") == true)
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            #expect(!StubOrigin.recorded.contains { $0.url?.scheme == "http" })
        }
    }

    @Test("a repository listing past the size limit is refused, with or without a declared length")
    func treeSizeLimit() async throws {
        try await Self.withScratch { _ in
            let session = URLSession(configuration: StubOrigin.configuration())
            let entry = #"{"type":"file","path":"model.gguf","size":7}"#
            // JSON allows spaces before the closing bracket, so padding reaches an exact size.
            func listing(of count: Int) -> Data {
                Data(("[" + entry + String(repeating: " ", count: count - entry.utf8.count - 2) + "]").utf8)
            }
            let limit = HuggingFace.maximumListingBytes
            for omitLength in [false, true] {
                StubOrigin.serve(.init(body: listing(of: limit), omitLength: omitLength))
                let files = try await HuggingFace.tree(repo: "org/repo", session: session)
                #expect(files.map(\.path) == ["model.gguf"])

                StubOrigin.serve(.init(body: listing(of: limit + 1), omitLength: omitLength))
                let error = await #expect(throws: SpeechError.self) {
                    _ = try await HuggingFace.tree(repo: "org/repo", session: session)
                }
                #expect(error?.message.contains("more than \(limit) bytes") == true)
            }
        }
    }

    @Test("a refused listing is described by its status even when its body is past the size limit")
    func treeRefusalWithLargeBody() async throws {
        try await Self.withScratch { _ in
            let session = URLSession(configuration: StubOrigin.configuration())
            let body = Data(count: HuggingFace.maximumListingBytes + 1)
            for omitLength in [false, true] {
                StubOrigin.serve(.init(body: body, status: 503, omitLength: omitLength, bodyWithStatus: true))
                let error = await #expect(throws: SpeechError.self) {
                    _ = try await HuggingFace.tree(repo: "org/repo", session: session)
                }
                #expect(error?.message == HuggingFace.refusal(status: 503, repo: "org/repo"))
            }
        }
    }

    /// A cancel can end the reply's stream early, with no error or with an
    /// unknown one. When it does depends on timing, hence the repeats.
    @Test("a canceled listing is reported as canceled, not as a bad reply")
    func treeCancel() async throws {
        try await Self.withScratch { _ in
            let session = URLSession(configuration: StubOrigin.configuration())
            let listing = Data(("[" + String(repeating: " ", count: 60_000) + "]").utf8)
            StubOrigin.serve(.init(body: listing))
            for attempt in 0..<500 {
                let task = Task { try await HuggingFace.tree(repo: "org/repo", session: session) }
                try await Task.sleep(for: .microseconds(attempt * 7))
                task.cancel()
                do {
                    _ = try await task.value
                } catch is CancellationError {
                } catch {
                    Issue.record("\(error)")
                }
            }
        }
    }

    @Test("a repository listing refuses a redirect to plain http")
    func treeRefusesHTTPRedirect() async throws {
        try await Self.withScratch { _ in
            StubOrigin.serve(.init(body: Data("[]".utf8), redirectTo: URL(string: "http://mirror.example.com/tree")!))
            let session = URLSession(configuration: StubOrigin.configuration())
            let error = await #expect(throws: SpeechError.self) {
                _ = try await HuggingFace.tree(repo: "org/repo", session: session)
            }
            #expect(error?.message.contains("which is not https") == true)
        }
    }

    @Test("redirects keep the endpoint rule")
    func redirectRule() {
        let hub = URL(string: "https://huggingface.co/org/repo/resolve/main/m.gguf")!
        let local = URL(string: "http://127.0.0.1:8080/org/repo/resolve/main/m.gguf")!
        #expect(HuggingFace.isAcceptableRedirect(from: hub, to: URL(string: "https://cdn-lfs.hf.co/x")!))
        #expect(!HuggingFace.isAcceptableRedirect(from: hub, to: URL(string: "http://cdn-lfs.hf.co/x")!))
        #expect(!HuggingFace.isAcceptableRedirect(from: hub, to: URL(string: "http://localhost/x")!))
        #expect(HuggingFace.isAcceptableRedirect(from: local, to: URL(string: "http://localhost:9000/x")!))
        #expect(!HuggingFace.isAcceptableRedirect(from: local, to: URL(string: "http://example.com/x")!))
        #expect(!HuggingFace.isAcceptableRedirect(from: hub, to: URL(string: "file:///etc/passwd")!))
    }

    @Test("a link at the partial file's name is not written through")
    func partialFileLinkIsRefused() async throws {
        try await Self.withScratch { directory in
            let outside = directory.appendingPathComponent("outside.txt")
            try Data("keep".utf8).write(to: outside)
            let destination = directory.appendingPathComponent("model.gguf")
            try FileManager.default.createSymbolicLink(
                at: destination.appendingPathExtension("download"), withDestinationURL: outside)
            // With a matching revision marker the partial file is kept for a
            // resume, so the open itself is what must refuse the link. (Without
            // one, the stale partial - link and all - is removed first.)
            try Data("sha256:one".utf8).write(
                to: destination.appendingPathExtension("download.oid"))
            StubOrigin.serve(.init(body: Self.makeBody(0xEE, count: 1024)))
            await #expect(throws: SpeechError.self) {
                try await HuggingFace.download(
                    repo: "org/repo", file: "model-Q8_0.gguf", to: destination,
                    expectedSize: 1024, oid: "sha256:one",
                    configuration: StubOrigin.configuration()) { _ in }
            }
            #expect(try Data(contentsOf: outside) == Data("keep".utf8))
        }
    }

    @Test("only TLS endpoints are accepted, with loopback the exception")
    func endpointScheme() {
        #expect(HuggingFace.isAcceptableEndpoint(URL(string: "https://huggingface.co")!))
        #expect(HuggingFace.isAcceptableEndpoint(URL(string: "http://localhost:8080")!))
        #expect(HuggingFace.isAcceptableEndpoint(URL(string: "http://127.0.0.1:8080")!))
        // A 2 GB weights fetch has no signature over it beyond length and object
        // id, so cleartext to an arbitrary host is not a supported mirror.
        #expect(!HuggingFace.isAcceptableEndpoint(URL(string: "http://example.com")!))
        #expect(!HuggingFace.isAcceptableEndpoint(URL(string: "file:///tmp")!))
        #expect(!HuggingFace.isAcceptableEndpoint(URL(string: "ftp://example.com")!))
    }
}
