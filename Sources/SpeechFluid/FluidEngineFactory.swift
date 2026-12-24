// FluidEngineFactory.swift - the registry entry point for the `fluid` prefix.
//
// Mirrors AppleEngineFactory: synchronous, throws a clear `usage` or
// `unavailable` for an id it cannot build, and answers `capabilities(for:)`
// without instantiating anything so `speech engines` can list rows the machine
// cannot actually run.

import Foundation
import FluidAudio
import SpeechCore

public enum FluidEngineFactory {
    /// Every FluidAudio family this build implements. Stage 1's four are
    /// complete; a row is listed here only once `make` can build it, so
    /// `speech engines` never advertises one it would then reject.
    public static let implementedModels = [
        "parakeet-v3", "nemotron-multilingual", "canary-1b-v2", "parakeet-unified",
        "nemotron-unified", "parakeet-ctc-110m", "silero-vad",
    ]

    /// Every `(model, variant)` this build can construct, in the order this factory builds them.
    ///
    /// Lives here rather than in the `engines` verb so that the list and the
    /// `make` switch below cannot drift: a variant listed and not buildable is
    /// a row a user is invited to download and then refused. The variant sets
    /// are read from the flavor types for the same reason.
    public static let catalogRows: [(model: String, variant: String?)] = buildCatalogRows()

    /// Built in a function rather than as one chained expression: the type
    /// checker gives up on a long `+` chain of tuple literals with optional
    /// members.
    private static func buildCatalogRows() -> [(model: String, variant: String?)] {
        var rows: [(model: String, variant: String?)] = []
        for variant in ["int8", "int4"] {
            rows.append((model: "parakeet-v3", variant: variant))
        }
        for tier in NemotronFlavor.chunkTiers {
            rows.append((model: "nemotron-multilingual", variant: String(tier)))
        }
        // Buildable, and unlisted by the catalog rather than here: its entry in
        // catalog/fluid.json is `"hidden": true`, with the measurements that
        // decided it. An id typed in full still downloads, loads and
        // transcribes; un-hiding it is an edit to the data, not to this file.
        rows.append((model: "canary-1b-v2", variant: "int4"))
        for variant in ["int8", "fp16"] {
            rows.append((model: "parakeet-unified", variant: variant))
        }
        // The streaming encoder is a second download of the same checkpoint,
        // so these are rows of their own rather than a mode of the two above.
        for variant in UnifiedStreamTier.variants(for: .parakeetEnglish) {
            rows.append((model: "parakeet-unified", variant: variant))
        }
        // The multilingual Unified checkpoint, in the same two shapes: the
        // offline encoder in both precisions, then its own streaming tiers.
        for variant in ["int8", "fp16"] {
            rows.append((model: "nemotron-unified", variant: variant))
        }
        for variant in UnifiedStreamTier.variants(for: .nemotronMultilingual) {
            rows.append((model: "nemotron-unified", variant: variant))
        }
        // Neither of these transcribes, and both are rows a user downloads and
        // deletes, so both belong in the listing: the spotter behind custom
        // vocabulary, and the detector behind '--segment vad'.
        rows.append((model: "parakeet-ctc-110m", variant: nil))
        rows.append((model: "silero-vad", variant: nil))
        return rows
    }

    public static func make(_ spec: EngineSpec) throws -> any TranscriptionEngine {
        // FluidAudio's CoreML packages are compiled for the Neural Engine and
        // its sources do not build for x86_64 at all, so a Rosetta or Intel
        // process gets a reason rather than a CoreML error from three frames
        // deep.
        #if !arch(arm64)
        throw SpeechError.unavailable("FluidAudio engines need Apple Silicon")
        #else
        // Before any engine exists, and so before FluidAudio can download.
        _ = FluidDownloadEndpoint.applied
        switch spec.model {
        case "parakeet-v3":
            return ParakeetEngine(spec: spec, flavor: try ParakeetFlavor.parse(
                model: spec.model, variant: spec.variant))
        case "nemotron-multilingual":
            return NemotronEngine(spec: spec, flavor: try NemotronFlavor.parse(
                model: spec.model, variant: spec.variant))
        case "canary-1b-v2":
            return CanaryEngine(spec: spec, flavor: try CanaryFlavor.parse(
                model: spec.model, variant: spec.variant))
        case "parakeet-unified", "nemotron-unified":
            // One grammar in `UnifiedFlavor.parse`, two engines: the offline
            // encoder and the streaming one are different bundles with
            // different capabilities, and putting both managers inside one
            // actor would give every field a "which half am I" qualifier.
            // Never nil: this case names the only two models it accepts.
            let checkpoint = UnifiedCheckpoint(model: spec.model) ?? .parakeetEnglish
            switch try UnifiedFlavor.parse(model: spec.model, variant: spec.variant) {
            case .offline(let precision):
                return UnifiedEngine(spec: spec, checkpoint: checkpoint, precision: precision)
            case .streaming(let tier):
                return UnifiedStreamingEngine(spec: spec, checkpoint: checkpoint, tier: tier)
            }
        case "parakeet-ctc-110m":
            guard spec.variant == nil else {
                throw SpeechError.usage("'\(spec.model)' has no variants")
            }
            return SpotterEngine(spec: spec)
        case "silero-vad":
            guard spec.variant == nil else {
                throw SpeechError.usage("'\(spec.model)' has no variants")
            }
            return SileroVadEngine(spec: spec)
        default:
            throw SpeechError.usage(
                "unknown FluidAudio model '\(spec.model)'"
                + " (have: \(implementedModels.joined(separator: ", ")))")
        }
        #endif
    }

    /// The Hugging Face repository a row's weights come from, as FluidAudio
    /// itself names it. Exposed for the same reason `GGMLEngineFactory.weights`
    /// is: so the inventory's copy can be checked against the library that will
    /// actually do the download, rather than being a second spelling nothing
    /// compares. `Repo`'s raw value is the full repository id.
    public static func source(for model: String, variant: String?) -> String? {
        switch model {
        case "parakeet-v3": return Repo.parakeetV3.rawValue
        case "parakeet-unified": return Repo.parakeetUnified.rawValue
        // `remotePath`, not the raw value: this repo's raw value carries the
        // `coreml/` folder its bundles sit in, which is not part of the
        // repository's name. For every other case here the two are the same.
        case "nemotron-unified": return Repo.nemotronUnified.remotePath
        case "canary-1b-v2": return Repo.canary1bV2.rawValue
        case "nemotron-multilingual": return Repo.nemotronMultilingual.rawValue
        case "parakeet-ctc-110m": return Repo.parakeetCtc110m.rawValue
        case "silero-vad": return Repo.vad.rawValue
        default: return nil
        }
    }

    /// Capabilities without building the engine. Returns nil for an id this
    /// build does not know, which the caller reports as unknown rather than
    /// unavailable - a different statement.
    public static func capabilities(for model: String, variant: String?) -> EngineCapabilities? {
        guard let spec = try? EngineSpec.parse(
            catalogID: variant.map { "fluid.\(model)@\($0)" } ?? "fluid.\(model)",
            modelsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        else { return nil }
        return (try? make(spec))?.capabilities
    }
}
