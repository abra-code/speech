// ModelStoreTests.swift - the store decides what "installed" means, and every
// download, delete and transcribe in the product trusts that answer.
//
// The cases that matter are the dishonest ones: a directory that satisfies an
// engine's file check but was never finished, and a catalog id that tries to
// name a directory outside the store. Both are silent failures in production -
// one wastes a three-minute download and fails at transcribe time, the other
// hands `models delete` a path it does not own.

import Foundation
import Testing
@testable import SpeechCore

@Suite("Model store")
struct ModelStoreTests {
    /// A stand-in for an engine's file check: the row is usable when its
    /// marker file is present, which is what a real `modelsExist(at:)` reduces
    /// to from the store's point of view.
    private static let looksComplete: ModelCompletenessCheck = { directory in
        FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("weights.mlmodelc").path)
    }

    private func makeStore() throws -> (ModelStore, URL) {
        let root = try Fixtures.makeDirectory()
        return (ModelStore(root: root), root)
    }

    private func spec(_ id: String, _ root: URL) throws -> EngineSpec {
        try EngineSpec.parse(catalogID: id, modelsDirectory: root)
    }

    private func writeWeights(in directory: URL, bytes: Int = 2048) throws {
        try Data(repeating: 0x41, count: bytes)
            .write(to: directory.appendingPathComponent("weights.mlmodelc"))
    }

    @Test("a row nobody has downloaded is missing, not empty")
    func missingRow() throws {
        let (store, root) = try makeStore()
        defer { Fixtures.cleanUp(root) }

        let entry = try store.entry(for: try spec("fluid.parakeet-v3@int8", root),
                                    isComplete: Self.looksComplete)
        #expect(entry.state == .missing)
        #expect(entry.bytes == 0)
        #expect(entry.modified == nil)
        #expect(entry.directory.lastPathComponent == "parakeet-v3@int8")
    }

    @Test("an interrupted download reports partial even when the file check passes")
    func partialOutranksFileCheck() throws {
        let (store, root) = try makeStore()
        defer { Fixtures.cleanUp(root) }
        let spec = try spec("fluid.parakeet-v3@int8", root)

        // The exact shape of a download killed after the last model file
        // landed: every file an engine looks for is present, but the install
        // never completed. Trusting the file check here is what turns a
        // resumable download into a runtime failure much later.
        let directory = try store.beginInstall(spec)
        try writeWeights(in: directory)
        #expect(Self.looksComplete(directory))
        #expect(try store.state(of: spec, isComplete: Self.looksComplete) == .partial)

        // Bytes are still reported while partial, so a UI can show progress
        // against the expected download size.
        let entry = try store.entry(for: spec, isComplete: Self.looksComplete)
        #expect(entry.bytes == 2048)
        #expect(entry.modified != nil)

        try store.finishInstall(spec, isComplete: Self.looksComplete)
        #expect(try store.state(of: spec, isComplete: Self.looksComplete) == .installed)
    }

    @Test("finishing an incomplete download fails and keeps the row marked partial")
    func finishRefusesIncomplete() throws {
        let (store, root) = try makeStore()
        defer { Fixtures.cleanUp(root) }
        let spec = try spec("fluid.canary-1b-v2@int4", root)

        let directory = try store.beginInstall(spec)
        try Data(repeating: 0x42, count: 16)
            .write(to: directory.appendingPathComponent("half-a-tokenizer.json"))

        #expect(throws: SpeechError.self) {
            try store.finishInstall(spec, isComplete: Self.looksComplete)
        }
        // Still partial, so the next run resumes rather than trusting the
        // directory.
        #expect(try store.state(of: spec, isComplete: Self.looksComplete) == .partial)
    }

    @Test("a directory with the wrong files is missing, not installed")
    func incompleteWithoutMarkerIsMissing() throws {
        let (store, root) = try makeStore()
        defer { Fixtures.cleanUp(root) }
        let spec = try spec("fluid.parakeet-v3@int4", root)

        let directory = try store.beginInstall(spec)
        try FileManager.default.removeItem(at: store.marker(in: directory))
        try Data(repeating: 0x43, count: 8)
            .write(to: directory.appendingPathComponent("stray.txt"))

        #expect(try store.state(of: spec, isComplete: Self.looksComplete) == .missing)
    }

    @Test("delete removes the row and reports whether there was anything to remove")
    func deleteRow() throws {
        let (store, root) = try makeStore()
        defer { Fixtures.cleanUp(root) }
        let spec = try spec("fluid.parakeet-v3@int8", root)

        #expect(try store.delete(spec) == false)

        let directory = try store.beginInstall(spec)
        try writeWeights(in: directory)
        try store.finishInstall(spec, isComplete: Self.looksComplete)

        #expect(try store.delete(spec) == true)
        #expect(FileManager.default.fileExists(atPath: directory.path) == false)
        // The engine directory above it survives, so a second row of the same
        // family is untouched.
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("fluid").path))
    }

    @Test("a catalog id cannot name a directory outside the store")
    func rejectsPathTraversal() throws {
        let (_, root) = try makeStore()
        defer { Fixtures.cleanUp(root) }

        // Each of these parses into a syntactically valid <engine>.<model>
        // whose model part would escape the models directory once it became a
        // path component. `models delete` runs rm -rf on that path.
        for id in ["fluid.../../../Documents", "fluid...", "../evil.model", "fluid./etc/passwd"] {
            #expect(throws: SpeechError.self, "'\(id)' should be rejected") {
                _ = try EngineSpec.parse(catalogID: id, modelsDirectory: root)
            }
        }

        // A dot inside a name is legitimate and must keep working - the
        // catalog has rows like ggml.nemotron-3.5-asr.
        let ok = try EngineSpec.parse(catalogID: "ggml.nemotron-3.5-asr@q8_0", modelsDirectory: root)
        #expect(ok.model == "nemotron-3.5-asr")
        #expect(ok.variant == "q8_0")
    }

    @Test("a symlinked models directory is not mistaken for an escape")
    func symlinkedRootIsAllowed() throws {
        let base = try Fixtures.makeDirectory()
        defer { Fixtures.cleanUp(base) }
        let real = base.appendingPathComponent("real", isDirectory: true)
        let link = base.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        // Pointing --models-dir at a symlink is ordinary - an external volume
        // for half-gigabyte rows, or anything under /tmp, which is
        // /private/tmp. Canonicalizing the root but not an absent row made
        // every subcommand fail here with "resolves outside the models
        // directory", which was both wrong and a lie about the path.
        let store = ModelStore(root: link)
        let spec = try spec("fluid.parakeet-v3@int8", link)
        #expect(try store.state(of: spec, isComplete: Self.looksComplete) == .missing)
        #expect(try store.delete(spec) == false)

        let directory = try store.beginInstall(spec)
        try writeWeights(in: directory)
        try store.finishInstall(spec, isComplete: Self.looksComplete)
        #expect(try store.delete(spec) == true)
    }

    @Test("a symlink out of the store is refused before anything is created")
    func symlinkedRowIsRefused() throws {
        let base = try Fixtures.makeDirectory()
        defer { Fixtures.cleanUp(base) }
        let root = base.appendingPathComponent("store", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        // The engine directory is a symlink pointing out of the store.
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("fluid"), withDestinationURL: outside)

        let store = ModelStore(root: root)
        let spec = try spec("fluid.parakeet-v3@int8", root)

        // The row does not exist yet, which is the case that matters: checking
        // only already-existing paths let `beginInstall` follow the symlink and
        // write half a gigabyte outside the store, where `delete` - now that
        // the path did resolve out - refused to touch it ever again.
        #expect(throws: SpeechError.self) { _ = try store.beginInstall(spec) }
        #expect(throws: SpeechError.self) { _ = try store.delete(spec) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test("an unreadable subdirectory makes the size a lower bound, not a lie")
    func unreadableSubdirectory() throws {
        let (store, root) = try makeStore()
        defer { Fixtures.cleanUp(root) }
        let spec = try spec("fluid.parakeet-v3@int8", root)

        let directory = try store.beginInstall(spec)
        try writeWeights(in: directory, bytes: 1000)
        let hidden = directory.appendingPathComponent("hidden", isDirectory: true)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try Data(repeating: 0x45, count: 50_000).write(to: hidden.appendingPathComponent("big.bin"))
        try store.finishInstall(spec, isComplete: Self.looksComplete)

        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hidden.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: hidden.path)

        // Silently returning 1000 here is worse than saying "at least 1000":
        // this is the number a user is shown when deciding whether deleting the
        // row is worth it.
        let entry = try store.entry(for: spec, isComplete: Self.looksComplete)
        #expect(entry.bytes == 1000)
        #expect(entry.bytesAreLowerBound == true)

        // The same signal has to survive the path that has no engine to ask,
        // which is where it was being dropped.
        let measured = store.measure(directory)
        #expect(measured.bytes == 1000)
        #expect(measured.isLowerBound == true)
    }

    @Test("deleting by walked directory removes the row that was found")
    func deleteUsesTheWalkedDirectory() throws {
        let (store, root) = try makeStore()
        defer { Fixtures.cleanUp(root) }

        // Two directories that produce the same catalog id, because both an
        // engine name and a model name may contain dots. Re-deriving a path
        // from the id picks one of them arbitrarily; the walked directory does
        // not. This tool never creates such a layout, but surfacing rows it did
        // not create is exactly what `models list` is for.
        let a = root.appendingPathComponent("my.engine/row", isDirectory: true)
        let b = root.appendingPathComponent("my/engine.row", isDirectory: true)
        for directory in [a, b] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data(repeating: 0x41, count: 5000).write(to: a.appendingPathComponent("a.bin"))
        try Data(repeating: 0x42, count: 70).write(to: b.appendingPathComponent("b.bin"))

        let rows = store.installedRows()
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.id == "my.engine.row" })
        // Each row reports its own size rather than one of them twice.
        #expect(Set(rows.map { store.measure($0.directory).bytes }) == [5000, 70])

        #expect(try store.delete(at: a, describedAs: "my.engine.row") == true)
        #expect(FileManager.default.fileExists(atPath: a.path) == false)
        #expect(FileManager.default.fileExists(atPath: b.path) == true)
    }

    @Test("installed rows are listed back as catalog ids")
    func enumerateInstalled() throws {
        let (store, root) = try makeStore()
        defer { Fixtures.cleanUp(root) }

        for id in ["fluid.parakeet-v3@int8", "fluid.canary-1b-v2@int4", "ggml.qwen3-asr-1.7b@q4_k_m"] {
            let spec = try spec(id, root)
            let directory = try store.beginInstall(spec)
            try writeWeights(in: directory, bytes: 32)
            try store.finishInstall(spec, isComplete: Self.looksComplete)
        }

        #expect(store.installedRows().map(\.id) == [
            "fluid.canary-1b-v2@int4",
            "fluid.parakeet-v3@int8",
            "ggml.qwen3-asr-1.7b@q4_k_m",
        ])
        // The directory comes from the walk, so a dotted model name survives -
        // rebuilding it by splitting the id on every dot does not.
        let dotted = try spec("ggml.nemotron-3.5-asr@q8_0", root)
        let directory = try store.beginInstall(dotted)
        try writeWeights(in: directory, bytes: 64)
        try store.finishInstall(dotted, isComplete: Self.looksComplete)
        let found = store.installedRows().first { $0.id == "ggml.nemotron-3.5-asr@q8_0" }
        #expect(found?.directory.lastPathComponent == "nemotron-3.5-asr@q8_0")
    }

    @Test("size walks the row and does not follow symlinks out of it")
    func sizeIgnoresSymlinks() throws {
        let (store, root) = try makeStore()
        defer { Fixtures.cleanUp(root) }
        let spec = try spec("fluid.parakeet-v3@int8", root)

        let outside = try Fixtures.makeDirectory()
        defer { Fixtures.cleanUp(outside) }
        let big = outside.appendingPathComponent("elsewhere.bin")
        try Data(repeating: 0x44, count: 100_000).write(to: big)

        let directory = try store.beginInstall(spec)
        try writeWeights(in: directory, bytes: 1000)
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("link.bin"), withDestinationURL: big)
        try store.finishInstall(spec, isComplete: Self.looksComplete)

        // 1000, not 101000: the store reports the bytes it owns and would
        // delete, not bytes reachable through a link.
        let entry = try store.entry(for: spec, isComplete: Self.looksComplete)
        #expect(entry.bytes == 1000)
    }

    @Test("byte counts read the way a model card reports them")
    func byteFormatting() {
        #expect(formatBytes(0) == "0 B")
        #expect(formatBytes(999) == "999 B")
        #expect(formatBytes(1000) == "1.0 kB")
        #expect(formatBytes(2_400_000_000) == "2.4 GB")
        #expect(formatBytes(15_000_000) == "15 MB")
    }

    // MARK: - Adoption

    /// A download some other component wrote outside the store, plus whatever
    /// else happens to share its directory.
    private func makeCache(_ entries: [String]) throws -> URL {
        let cache = try Fixtures.makeDirectory()
        for name in entries {
            let url = cache.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0x42, count: 16).write(to: url)
        }
        return cache
    }

    @Test("adoption moves what was downloaded and leaves what was already there")
    func adoptMovesOnlyWhatWeFetched() throws {
        let (store, root) = try makeStore()
        let cache = try makeCache(["weights.mlmodelc", "vocab.json", "someone-elses.mlmodelc"])
        defer { Fixtures.cleanUp(root); Fixtures.cleanUp(cache) }
        let spec = try spec("fluid.canary-1b-v2@int4", root)
        let fm = FileManager.default

        _ = try store.beginInstall(spec)
        // vocab.json was in the cache before this program ran: it may be
        // another application's, or a shared file the downloader saw no reason
        // to re-fetch. Either way it is copied, never taken.
        try store.adopt(
            spec, from: cache,
            wanted: ["weights.mlmodelc", "vocab.json"],
            leaving: ["vocab.json", "someone-elses.mlmodelc"])

        let row = try store.directory(for: spec)
        #expect(fm.fileExists(atPath: row.appendingPathComponent("weights.mlmodelc").path))
        #expect(fm.fileExists(atPath: row.appendingPathComponent("vocab.json").path))
        // Never named by the engine, so never adopted. This is the case that
        // would otherwise drag another application's model into this row, where
        // `models delete` would later remove it.
        #expect(!fm.fileExists(atPath: row.appendingPathComponent("someone-elses.mlmodelc").path))

        #expect(!fm.fileExists(atPath: cache.appendingPathComponent("weights.mlmodelc").path))
        #expect(fm.fileExists(atPath: cache.appendingPathComponent("vocab.json").path))
        #expect(fm.fileExists(atPath: cache.appendingPathComponent("someone-elses.mlmodelc").path))
    }

    @Test("adoption removes the source only when it emptied it")
    func adoptCleansUpOnlyItsOwnMess() throws {
        let (store, root) = try makeStore()
        let ours = try makeCache(["weights.mlmodelc"])
        let shared = try makeCache(["weights.mlmodelc", "someone-elses.mlmodelc"])
        defer {
            Fixtures.cleanUp(root); Fixtures.cleanUp(ours); Fixtures.cleanUp(shared)
        }
        let fm = FileManager.default

        let mine = try spec("fluid.canary-1b-v2@int4", root)
        _ = try store.beginInstall(mine)
        try store.adopt(mine, from: ours, wanted: ["weights.mlmodelc"], leaving: [])
        #expect(!fm.fileExists(atPath: ours.path))

        let other = try spec("fluid.parakeet-v3@int8", root)
        _ = try store.beginInstall(other)
        try store.adopt(other, from: shared, wanted: ["weights.mlmodelc"], leaving: [])
        // Emptying is the test, not the snapshot: something of someone else's
        // is still in there, so the directory stays.
        #expect(fm.fileExists(atPath: shared.path))
        #expect(fm.fileExists(atPath: shared.appendingPathComponent("someone-elses.mlmodelc").path))
    }

    @Test("adoption leaves the partial marker intact")
    func adoptPreservesTheMarker() throws {
        let (store, root) = try makeStore()
        // A source that carries a file with the marker's name. The marker is
        // the one file in a row whose loss changes the row's *state*, so an
        // interruption part-way through adoption must still read as partial.
        let cache = try makeCache(["weights.mlmodelc", ModelStore.partialMarkerName])
        defer { Fixtures.cleanUp(root); Fixtures.cleanUp(cache) }
        let spec = try spec("fluid.canary-1b-v2@int4", root)

        let row = try store.beginInstall(spec)
        try store.adopt(spec, from: cache, wanted: ["weights.mlmodelc"], leaving: [])
        #expect(try store.state(of: spec, isComplete: Self.looksComplete) == .partial)
        #expect(FileManager.default.fileExists(
            atPath: row.appendingPathComponent(ModelStore.partialMarkerName).path))
    }

    @Test("a retried adoption replaces what the last attempt left")
    func adoptReplacesStaleFiles() throws {
        let (store, root) = try makeStore()
        let cache = try makeCache(["weights.mlmodelc"])
        defer { Fixtures.cleanUp(root); Fixtures.cleanUp(cache) }
        let spec = try spec("fluid.canary-1b-v2@int4", root)

        let row = try store.beginInstall(spec)
        // What a previous interrupted attempt left behind. `moveItem` onto an
        // existing path fails rather than merging, so without the replace this
        // is an install that can never be retried.
        try Data(repeating: 0x00, count: 4).write(to: row.appendingPathComponent("weights.mlmodelc"))
        try store.adopt(spec, from: cache, wanted: ["weights.mlmodelc"], leaving: [])

        let landed = try Data(contentsOf: row.appendingPathComponent("weights.mlmodelc"))
        #expect(landed == Data(repeating: 0x42, count: 16))
    }

    @Test("a retried adoption replaces a folder that is not empty, and a file with a folder")
    func adoptReplacesFolders() throws {
        let (store, root) = try makeStore()
        // A compiled model is a folder; so are both entries here.
        let cache = try makeCache(["weights.mlmodelc/model.bin", "vocab.mlmodelc/words.bin"])
        defer { Fixtures.cleanUp(root); Fixtures.cleanUp(cache) }
        let spec = try spec("fluid.canary-1b-v2@int4", root)
        let fm = FileManager.default

        let row = try store.beginInstall(spec)
        // The last attempt left a folder with another file in it, and a plain
        // file where a folder belongs. rename(2) refuses both.
        let staleFolder = row.appendingPathComponent("weights.mlmodelc")
        try fm.createDirectory(at: staleFolder, withIntermediateDirectories: true)
        try Data(repeating: 0x00, count: 4).write(to: staleFolder.appendingPathComponent("stale.bin"))
        try Data(repeating: 0x00, count: 4).write(to: row.appendingPathComponent("vocab.mlmodelc"))

        try store.adopt(
            spec, from: cache, wanted: ["weights.mlmodelc", "vocab.mlmodelc"],
            leaving: ["vocab.mlmodelc"])

        #expect(try Data(contentsOf: staleFolder.appendingPathComponent("model.bin"))
            == Data(repeating: 0x42, count: 16))
        #expect(!fm.fileExists(atPath: staleFolder.appendingPathComponent("stale.bin").path))
        #expect(try Data(contentsOf: row.appendingPathComponent("vocab.mlmodelc/words.bin"))
            == Data(repeating: 0x42, count: 16))
        // Moved out of the cache, with nothing of the stale entry left there;
        // the entry that predates the download is still in place.
        #expect(!fm.fileExists(atPath: cache.appendingPathComponent("weights.mlmodelc").path))
        #expect(fm.fileExists(atPath: cache.appendingPathComponent("vocab.mlmodelc/words.bin").path))
        // No staged copy is left in the row.
        let staged = try fm.contentsOfDirectory(atPath: row.path)
            .filter { $0.hasPrefix(ModelStore.adoptionStagingPrefix) }
        #expect(staged.isEmpty)
    }

    @Test("a replaced folder that cannot be removed is not left in the cache")
    func adoptKeepsTheOldEntryOutOfTheCache() throws {
        let (store, root) = try makeStore()
        let cache = try makeCache(["weights.mlmodelc/model.bin"])
        let spec = try spec("fluid.canary-1b-v2@int4", root)
        let fm = FileManager.default

        let row = try store.beginInstall(spec)
        // A folder without write permission keeps its content, so the removal
        // of the old entry stops half way, as an interruption would.
        let entry = row.appendingPathComponent("weights.mlmodelc")
        let locked = entry.appendingPathComponent("locked")
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data(repeating: 0x00, count: 4).write(to: locked.appendingPathComponent("stale.bin"))
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            for parent in [row, cache] {
                for name in (try? fm.contentsOfDirectory(atPath: parent.path)) ?? [] {
                    try? fm.setAttributes(
                        [.posixPermissions: 0o755],
                        ofItemAtPath: parent.appendingPathComponent(name + "/locked").path)
                }
            }
            Fixtures.cleanUp(root); Fixtures.cleanUp(cache)
        }

        #expect(throws: SpeechError.self) {
            try store.adopt(spec, from: cache, wanted: ["weights.mlmodelc"], leaving: [])
        }
        // The new entry is in place. In the cache the old one would be taken
        // for a download by the next attempt, and copied over the new one.
        #expect(fm.fileExists(atPath: entry.appendingPathComponent("model.bin").path))
        #expect(!fm.fileExists(atPath: cache.appendingPathComponent("weights.mlmodelc").path))
    }

    @Test("adoption clears a copy staged by an attempt that did not finish")
    func adoptClearsStagedLeftovers() throws {
        let (store, root) = try makeStore()
        let cache = try makeCache(["weights.mlmodelc"])
        defer { Fixtures.cleanUp(root); Fixtures.cleanUp(cache) }
        let spec = try spec("fluid.canary-1b-v2@int4", root)
        let fm = FileManager.default

        let row = try store.beginInstall(spec)
        let leftover = row.appendingPathComponent(ModelStore.adoptionStagingPrefix + "interrupted")
        try Data(repeating: 0x00, count: 4).write(to: leftover)
        try store.adopt(spec, from: cache, wanted: ["weights.mlmodelc"], leaving: [])
        #expect(!fm.fileExists(atPath: leftover.path))
        #expect(fm.fileExists(atPath: row.appendingPathComponent("weights.mlmodelc").path))
    }

    @Test("replacing in one step: file or folder over file, folder or nothing")
    func replaceItemAtomicallyCases() throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("replace-\(UUID().uuidString)")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { Fixtures.cleanUp(scratch) }
        func file(_ name: String, _ byte: UInt8) throws -> URL {
            let url = scratch.appendingPathComponent(name)
            try Data(repeating: byte, count: 8).write(to: url)
            return url
        }
        func folder(_ name: String, _ byte: UInt8) throws -> URL {
            let url = scratch.appendingPathComponent(name)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(repeating: byte, count: 8).write(to: url.appendingPathComponent("inside"))
            return url
        }
        func byte(_ url: URL) -> UInt8? {
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isFolder) else { return nil }
            let data = try? Data(contentsOf: isFolder.boolValue ? url.appendingPathComponent("inside") : url)
            return data?.first
        }

        // Nothing there yet
        var source = try file("s0", 1)
        var destination = scratch.appendingPathComponent("d0")
        try replaceItemAtomically(at: destination, with: source)
        #expect(byte(destination) == 1 && !fm.fileExists(atPath: source.path))
        // File over file
        source = try file("s1", 2)
        destination = try file("d1", 9)
        try replaceItemAtomically(at: destination, with: source)
        #expect(byte(destination) == 2 && !fm.fileExists(atPath: source.path))
        // Folder over a folder that is not empty
        source = try folder("s2", 3)
        destination = try folder("d2", 9)
        try Data().write(to: destination.appendingPathComponent("extra"))
        try replaceItemAtomically(at: destination, with: source)
        #expect(byte(destination) == 3 && !fm.fileExists(atPath: source.path))
        #expect(!fm.fileExists(atPath: destination.appendingPathComponent("extra").path))
        // Folder over file, and file over folder
        source = try folder("s3", 4)
        destination = try file("d3", 9)
        try replaceItemAtomically(at: destination, with: source)
        #expect(byte(destination) == 4 && !fm.fileExists(atPath: source.path))
        source = try file("s4", 5)
        destination = try folder("d4", 9)
        try replaceItemAtomically(at: destination, with: source)
        #expect(byte(destination) == 5 && !fm.fileExists(atPath: source.path))
        // A folder over a link to a folder: the link goes, its target stays
        source = try folder("s6", 6)
        let target = try folder("t6", 9)
        destination = scratch.appendingPathComponent("d6")
        try fm.createSymbolicLink(at: destination, withDestinationURL: target)
        try replaceItemAtomically(at: destination, with: source)
        #expect(byte(destination) == 6 && byte(target) == 9 && !fm.fileExists(atPath: source.path))
        // A source that is not there fails and leaves the destination alone
        destination = try file("d5", 9)
        #expect(throws: (any Error).self) {
            try replaceItemAtomically(at: destination, with: scratch.appendingPathComponent("missing"))
        }
        #expect(byte(destination) == 9)
    }

    @Test("adoption refuses a source inside the store")
    func adoptRefusesSelfAdoption() throws {
        let (store, root) = try makeStore()
        defer { Fixtures.cleanUp(root) }
        let canary = try spec("fluid.canary-1b-v2@int4", root)
        let row = try store.beginInstall(canary)
        try writeWeights(in: row)

        // A row adopting from itself would move its contents into itself and
        // then remove the source - deleting a model the user still has listed.
        #expect(throws: SpeechError.self) {
            try store.adopt(canary, from: row, wanted: ["weights.mlmodelc"], leaving: [])
        }
        let other = try spec("fluid.parakeet-v3@int8", root)
        _ = try store.beginInstall(other)
        #expect(throws: SpeechError.self) {
            try store.adopt(other, from: row, wanted: ["weights.mlmodelc"], leaving: [])
        }
        #expect(FileManager.default.fileExists(
            atPath: row.appendingPathComponent("weights.mlmodelc").path))
    }

    @Test("an entry the downloader never wrote is skipped, not an error")
    func adoptToleratesMissingEntries() throws {
        let (store, root) = try makeStore()
        let cache = try makeCache(["weights.mlmodelc"])
        defer { Fixtures.cleanUp(root); Fixtures.cleanUp(cache) }
        let spec = try spec("fluid.canary-1b-v2@int4", root)

        _ = try store.beginInstall(spec)
        // Completeness is `finishInstall`'s job, not adoption's: reporting a
        // missing file here would say "cannot move" about a file that was never
        // downloaded, which points at the wrong problem.
        try store.adopt(
            spec, from: cache, wanted: ["weights.mlmodelc", "never-downloaded.json"], leaving: [])
        #expect(throws: SpeechError.self) {
            try store.finishInstall(spec, isComplete: { directory in
                FileManager.default.fileExists(
                    atPath: directory.appendingPathComponent("never-downloaded.json").path)
            })
        }
    }

    @Test("an OS floor is compared as a version, not as a string")
    func osFloorParsing() {
        // "9.0" must not read as newer than "15.0", which string comparison
        // would say. The row this now guards is Apple's, at macOS 26; the
        // binary's own floor is 15, so no row below that is reachable in
        // production - these two only prove the comparison is numeric.
        #expect(EngineCapabilities(minimumMacOS: "14.0").runsOnThisOS)
        #expect(EngineCapabilities(minimumMacOS: "9.0").runsOnThisOS)
        #expect(EngineCapabilities(minimumMacOS: "15.0").runsOnThisOS)
        #expect(EngineCapabilities(minimumMacOS: "26.0").runsOnThisOS)
        #expect(!EngineCapabilities(minimumMacOS: "999.0").runsOnThisOS)
        // A malformed field reads as supported: refusing to run over a typo in
        // a catalog column is worse than running.
        #expect(EngineCapabilities(minimumMacOS: "").runsOnThisOS)
        #expect(EngineCapabilities(minimumMacOS: "not-a-version").runsOnThisOS)
    }
}
