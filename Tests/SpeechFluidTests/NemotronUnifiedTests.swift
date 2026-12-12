// NemotronUnifiedTests.swift - the multilingual Unified checkpoint: where its
// files land, what makes it complete, and how a language tag becomes the
// encoder's prompt.
//
// The engine is `UnifiedEngine`, shared with `parakeet-unified`, so what is
// pinned here is only what differs: a second repository whose folder name is
// two components, `nemotron_unified_*` bundle names, a closed list of 25
// languages, and a language prompt that the English row does not have.

import FluidAudio
import Foundation
import Testing
@testable import SpeechFluid
@testable import SpeechCore

@Suite("Nemotron Unified paths, completeness and languages")
struct NemotronUnifiedTests {
    private func makeRow() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("speech-nemotron-unified-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func required(
        _ checkpoint: UnifiedCheckpoint, _ precision: UnifiedEncoderPrecision
    ) -> [String] {
        let names = checkpoint.family()
        return [
            names.offlineEncoderFile(precision: precision),
            names.decoderFile,
            names.jointDecisionFile,
            names.vocab,
        ]
    }

    private func populate(
        _ row: URL, _ checkpoint: UnifiedCheckpoint, _ precision: UnifiedEncoderPrecision
    ) throws {
        let repo = FluidPaths.unifiedRepo(in: row, checkpoint: checkpoint)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        for name in required(checkpoint, precision) {
            if name.hasSuffix(".mlmodelc") {
                try CompiledBundleFixture.writeComplete(at: repo.appendingPathComponent(name))
            } else {
                try Data(repeating: 0x7B, count: 32).write(to: repo.appendingPathComponent(name))
            }
        }
    }

    // MARK: - Paths

    @Test("the repo directory is inside the row, under FluidAudio's folder name")
    func repoIsInsideTheRow() throws {
        let row = try makeRow()
        defer { try? FileManager.default.removeItem(at: row) }

        let repo = FluidPaths.unifiedRepo(in: row, checkpoint: .nemotronMultilingual)
        let folder = Repo.nemotronUnified.folderName
        // Two components, unlike the English row's one: the bundles sit in the
        // repository's `coreml/` folder, and the loader opens that folder.
        #expect(folder.split(separator: "/").count == 2)
        #expect(repo.standardizedFileURL.path
            == row.appendingPathComponent(folder).standardizedFileURL.path)
        #expect(repo.path.hasPrefix(row.path))
        // The English row's directory is unchanged by the new parameter.
        #expect(FluidPaths.unifiedRepo(in: row).lastPathComponent == Repo.parakeetUnified.folderName)
    }

    // MARK: - Completeness

    @Test("a complete download reads as installed, and each file is required")
    func completeRowIsInstalled() throws {
        for precision in [UnifiedEncoderPrecision.int8, .fp16] {
            let check = FluidModelFiles.unified(precision: precision, checkpoint: .nemotronMultilingual)
            let row = try makeRow()
            defer { try? FileManager.default.removeItem(at: row) }
            #expect(check(row) == false)
            try populate(row, .nemotronMultilingual, precision)
            #expect(check(row) == true)

            for missing in required(.nemotronMultilingual, precision) {
                let partial = try makeRow()
                defer { try? FileManager.default.removeItem(at: partial) }
                try populate(partial, .nemotronMultilingual, precision)
                try FileManager.default.removeItem(
                    at: FluidPaths.unifiedRepo(in: partial, checkpoint: .nemotronMultilingual)
                        .appendingPathComponent(missing))
                #expect(check(partial) == false, "removing \(missing) should leave the row incomplete")
            }
        }
    }

    @Test("neither checkpoint's download satisfies the other's row")
    func checkpointsDoNotSatisfyEachOther() throws {
        let english = try makeRow()
        let multilingual = try makeRow()
        defer {
            try? FileManager.default.removeItem(at: english)
            try? FileManager.default.removeItem(at: multilingual)
        }
        try populate(english, .parakeetEnglish, .int8)
        try populate(multilingual, .nemotronMultilingual, .int8)

        let englishCheck = FluidModelFiles.unified(precision: .int8)
        let multilingualCheck = FluidModelFiles.unified(precision: .int8, checkpoint: .nemotronMultilingual)
        #expect(englishCheck(english) == true)
        #expect(multilingualCheck(multilingual) == true)
        #expect(englishCheck(multilingual) == false)
        #expect(multilingualCheck(english) == false)
    }

    @Test("an int8 download cannot satisfy the fp16 row, or the reverse")
    func precisionsDoNotSatisfyEachOther() throws {
        let row = try makeRow()
        defer { try? FileManager.default.removeItem(at: row) }
        try populate(row, .nemotronMultilingual, .int8)
        #expect(FluidModelFiles.unified(precision: .int8, checkpoint: .nemotronMultilingual)(row) == true)
        #expect(FluidModelFiles.unified(precision: .fp16, checkpoint: .nemotronMultilingual)(row) == false)
    }

    @Test("an encoder bundle without its manifest is not a bundle")
    func bundleWithoutManifestIsIncomplete() throws {
        let row = try makeRow()
        defer { try? FileManager.default.removeItem(at: row) }
        try populate(row, .nemotronMultilingual, .int8)
        let encoder = FluidPaths.unifiedRepo(in: row, checkpoint: .nemotronMultilingual)
            .appendingPathComponent(UnifiedCheckpoint.nemotronMultilingual.family()
                .offlineEncoderFile(precision: .int8))
        try FileManager.default.removeItem(at: encoder.appendingPathComponent("coremldata.bin"))
        #expect(FluidModelFiles.unified(precision: .int8, checkpoint: .nemotronMultilingual)(row) == false)
    }

    // MARK: - Rows and flavors

    @Test("both precisions parse; streaming variants are refused for now")
    func flavorParsing() throws {
        #expect(try UnifiedFlavor.parse(model: "nemotron-unified", variant: nil) == .offline(.int8))
        #expect(try UnifiedFlavor.parse(model: "nemotron-unified", variant: "int8") == .offline(.int8))
        #expect(try UnifiedFlavor.parse(model: "nemotron-unified", variant: "fp16") == .offline(.fp16))
        // The English row's tiers stay its own: the multilingual repository
        // publishes different ones, and none of them is a row yet.
        #expect(throws: SpeechError.self) {
            _ = try UnifiedFlavor.parse(model: "nemotron-unified", variant: "stream-1120")
        }
        #expect(throws: SpeechError.self) {
            _ = try UnifiedFlavor.parse(model: "nemotron-unified", variant: "int4")
        }
        #expect(try UnifiedFlavor.parse(model: "parakeet-unified", variant: "stream-1120")
            == .streaming(UnifiedStreamTier.tier(forVariant: "stream-1120")!))
    }

    @Test("the factory lists both rows and names the repository without its folder")
    func factoryRows() {
        let rows = FluidEngineFactory.catalogRows.filter { $0.model == "nemotron-unified" }
        #expect(rows.map(\.variant) == ["int8", "fp16"])
        #expect(FluidEngineFactory.implementedModels.contains("nemotron-unified"))
        // The catalog's `source` is compared with this, and a repository id
        // has no `/coreml` on the end.
        #expect(FluidEngineFactory.source(for: "nemotron-unified", variant: "int8")
            == "FluidInference/nemotron-labs-unified-asr-0.6b-coreml")
    }

    // MARK: - Languages

    @Test("the row claims the 25 prompt languages, and takes a hint")
    func capabilities() throws {
        let capabilities = try #require(
            FluidEngineFactory.capabilities(for: "nemotron-unified", variant: "int8"))
        #expect(capabilities.languages.count == 25)
        #expect(!capabilities.languages.contains("auto"))
        #expect(capabilities.languageHint == true)
        #expect(capabilities.supports(language: "pl-PL") == true)
        #expect(capabilities.supports(language: "ja") == false)
        #expect(capabilities.live == false)
        #expect(capabilities.vocabulary == false)

        // The English row is untouched by the shared engine.
        let english = try #require(
            FluidEngineFactory.capabilities(for: "parakeet-unified", variant: "int8"))
        #expect(english.languages == ["en"])
        #expect(english.languageHint == false)
    }

    @Test("a tag becomes its prompt; no tag or an unknown one is auto")
    func prompts() {
        #expect(UnifiedCheckpoint.prompt(for: "pl-PL") == .pl)
        #expect(UnifiedCheckpoint.prompt(for: "de") == .de)
        #expect(UnifiedCheckpoint.prompt(for: "es-419") == .es)
        #expect(UnifiedCheckpoint.prompt(for: nil) == .auto)
        #expect(UnifiedCheckpoint.prompt(for: "") == .auto)
        #expect(UnifiedCheckpoint.prompt(for: "ja-JP") == .auto)
        // Every claimed language has a prompt of its own, so the list and the
        // prompt table cannot drift apart.
        for language in UnifiedCheckpoint.nemotronMultilingual.languages {
            #expect(UnifiedCheckpoint.prompt(for: language) != .auto, "\(language) has no prompt")
        }
    }
}
