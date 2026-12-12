// UnifiedEngine.swift - `fluid.parakeet-unified@int8` and `@fp16`, the
// English-only row, and the last of stage 1's four FluidAudio families.
// Since FluidAudio 0.18 also `fluid.nemotron-unified@int8` and `@fp16`, the
// same architecture trained on 25 European languages - see `UnifiedCheckpoint`.
//
// Parakeet Unified is one checkpoint with two encoder exports: a 15 s
// full-attention offline encoder and a chunked-attention streaming one. This
// file wires the offline half. The streaming half is a separate ~591 MB bundle
// per latency tier and a separate set of catalog rows - see
// `UnifiedStreamingEngine`, which also records that the sentence this comment
// used to carry ("the live path will be the same download, not a second
// model") was wrong.
//
// It is the best-behaved family in the package. Its downloader validates what
// it fetched instead of testing for paths, purges and re-fetches a cache that
// fails to load, and refuses to do either when offline. Where Canary needed a
// hand-built repair and Nemotron needed a marker file deleted to unstick a
// retry, this one needs neither - so the engine below is mostly the shape the
// other three converged on, with the ceremony removed.

import AVFoundation
import Foundation
import FluidAudio
import SpeechCore

/// Which Unified checkpoint a row runs.
///
/// Two models share this architecture and FluidAudio's two Unified managers:
/// `parakeet-unified` is NVIDIA's English `parakeet-unified-en-0.6b`, and
/// `nemotron-unified` is `nemotron-labs-unified-asr-0.6b`, the same encoder
/// layout, mel front end and decoder contract trained on 25 European
/// languages. FluidAudio tells them apart with `UnifiedModelFamily`, which
/// picks the repository, the bundle names and the blank index. The multilingual
/// one also takes a language prompt, fed to the encoder as an input, and the
/// manager fixes that prompt when it loads - see `UnifiedEngine.prepare`.
///
/// Only the offline rows exist for `nemotron-unified` so far. Its repository
/// publishes the same streaming exports as the English one (three tiers rather
/// than four), which would be rows of their own, as they are for
/// `parakeet-unified`.
enum UnifiedCheckpoint: Sendable, Equatable {
    case parakeetEnglish
    case nemotronMultilingual

    init?(model: String) {
        switch model {
        case "parakeet-unified": self = .parakeetEnglish
        case "nemotron-unified": self = .nemotronMultilingual
        default: return nil
        }
    }

    var model: String {
        switch self {
        case .parakeetEnglish: return "parakeet-unified"
        case .nemotronMultilingual: return "nemotron-unified"
        }
    }

    /// FluidAudio's family for this checkpoint. The language only changes the
    /// prompt the encoder is fed; the repository and every file name are the
    /// same for all of them, so callers that only need names may leave it out.
    func family(language: NemotronUnifiedLanguage = .auto) -> UnifiedModelFamily {
        switch self {
        case .parakeetEnglish: return .parakeetEnglish
        case .nemotronMultilingual: return .nemotronMultilingual(language)
        }
    }

    var repo: Repo { family().repo }

    /// The languages the row claims, as primary subtags.
    ///
    /// For the multilingual checkpoint this is FluidAudio's prompt table minus
    /// `auto`, which is the checkpoint's own `prompt_dictionary` - a closed list,
    /// so `transcribe` warns on Japanese rather than returning a European guess.
    var languages: [String] {
        switch self {
        case .parakeetEnglish:
            return ["en"]
        case .nemotronMultilingual:
            return NemotronUnifiedLanguage.allCases.filter { $0 != .auto }.map(\.rawValue).sorted()
        }
    }

    /// The prompt for a language tag. `nil` (no hint) and a language the
    /// checkpoint does not know both get `auto`, the checkpoint's own
    /// language-identification prompt: a hint is a hint, and the CLI has
    /// already warned about an unsupported tag before this runs.
    static func prompt(for tag: String?) -> NemotronUnifiedLanguage {
        guard let tag, !tag.isEmpty else { return .auto }
        return NemotronUnifiedLanguage(rawValue: SpeechCore.Language.primarySubtag(tag)) ?? .auto
    }
}

/// The whole `@` grammar for `parakeet-unified` and `nemotron-unified`, in one place.
///
/// One checkpoint, two encoder exports, and the variant is which export plus
/// which build of it. `.offline` is this file: a 15 s full-attention encoder,
/// the better accuracy, and no live mode. `.streaming` is
/// `UnifiedStreamingEngine`: a chunked-attention encoder in four latency tiers,
/// a second download of its own, and the row that can answer while somebody is
/// still talking.
///
/// Both precisions of the offline encoder are published, which is worth stating
/// because the previous family's second precision was not:
/// `FluidInference/parakeet-unified-en-0.6b-coreml` ships
/// `parakeet_unified_encoder_int8.mlmodelc` and `parakeet_unified_encoder.mlmodelc`
/// side by side, verified against the repository listing rather than inferred
/// from the enum.
///
/// int8 is the default and FluidAudio measures it at the same accuracy for half
/// the size - LibriSpeech test-clean 1.83% against fp16's 1.82% - so `@fp16`
/// exists for the machines where the int8 encoder cannot build an execution
/// plan (their issue #828, seen on A-series) rather than as the quality option.
enum UnifiedFlavor: Sendable, Equatable {
    case offline(UnifiedEncoderPrecision)
    case streaming(UnifiedStreamTier)

    /// The encoder precision the row downloads. Streaming rows are int8 only -
    /// see `UnifiedStreamingEngine` for why the fp16 tiers are not offered.
    var precision: UnifiedEncoderPrecision {
        switch self {
        case .offline(let precision): return precision
        case .streaming: return .int8
        }
    }

    static func parse(model: String, variant: String?) throws -> UnifiedFlavor {
        guard let checkpoint = UnifiedCheckpoint(model: model) else {
            throw SpeechError.usage("unknown FluidAudio model '\(model)'")
        }
        switch variant {
        case nil, "int8": return .offline(.int8)
        case "fp16": return .offline(.fp16)
        default:
            // No streaming rows for the multilingual checkpoint yet - see
            // `UnifiedCheckpoint`.
            guard checkpoint == .parakeetEnglish else {
                throw SpeechError.usage(
                    "unknown variant '@\(variant ?? "")' for \(model) (want @int8 or @fp16)")
            }
            // Checked before the error is built, so `@stream-640` resolves and
            // `@stream-641` is refused by the same sentence that lists what
            // does exist. One grammar, one message: a variant this rejects is a
            // row the factory cannot build, and the two must not drift.
            if let variant, let tier = UnifiedStreamTier.tier(forVariant: variant) {
                return .streaming(tier)
            }
            throw SpeechError.usage(
                "unknown variant '@\(variant ?? "")' for parakeet-unified"
                + " (want @int8, @fp16, or @\(UnifiedStreamTier.variants.joined(separator: ", @")))")
        }
    }
}

actor UnifiedEngine: TranscriptionEngine {
    nonisolated let id: String
    nonisolated let capabilities: EngineCapabilities
    private nonisolated let check: ModelCompletenessCheck
    nonisolated var completenessCheck: ModelCompletenessCheck? { check }

    private let spec: EngineSpec
    private let checkpoint: UnifiedCheckpoint
    private let precision: UnifiedEncoderPrecision
    private let store: ModelStore

    private var manager: UnifiedAsrManager?
    /// The prompt `manager` was built with. Always `.auto` for the English
    /// checkpoint, which takes no prompt; for the multilingual one, which
    /// language a different `prepare` would have to reload for.
    private var loadedLanguage: NemotronUnifiedLanguage = .auto
    private var loading: Task<Void, Error>?
    /// Bumped by `unload()`. A load that was in flight when the engine was
    /// unloaded compares this against the value it started with, so it can tell
    /// "I am still the current load" from "I was abandoned" - see `load`.
    private var epoch = 0
    /// The vocabulary booster, built on first use and kept while the term list
    /// is unchanged. See `booster(for:)` for why it is guarded rather than
    /// simply assigned.
    private var booster: VocabularyBooster?
    private var boosterTask: Task<VocabularyBooster, Error>?
    /// Bumped by `unload()`, so a booster load that outlives it is not cached.
    private var boosterEpoch = 0

    /// The precision rather than the flavor: this engine is the offline half,
    /// and a `.streaming` case reaching it would be a routing bug that the
    /// type system can simply not allow.
    init(spec: EngineSpec, checkpoint: UnifiedCheckpoint, precision: UnifiedEncoderPrecision) {
        self.spec = spec
        self.checkpoint = checkpoint
        self.precision = precision
        self.id = spec.catalogID
        self.store = ModelStore(root: spec.modelsDirectory)
        self.check = FluidModelFiles.unified(precision: precision, checkpoint: checkpoint)
        FluidNetwork.denyByDefault()
        guard checkpoint == .parakeetEnglish else {
            self.capabilities = EngineCapabilities(
                batch: true,
                // The same reason as the English row below: the streaming
                // encoders are other bundles, and would be other rows.
                live: false,
                wordTimestamps: true,
                segmentTimestamps: true,
                // Not offered, rather than measured and found wanting: the
                // spotter row is an English CTC model, and nobody has checked
                // what its rescoring does to Polish or German text.
                vocabulary: false,
                diarization: false,
                // The `auto` prompt identifies the language inside the model,
                // but the manager does not report which one it picked.
                languageID: false,
                // A real hint: it picks the encoder's language prompt. See
                // `prepare`.
                languageHint: true,
                languages: checkpoint.languages,
                minimumMacOS: "15.0")
            return
        }
        self.capabilities = EngineCapabilities(
            batch: true,
            // False here forever, not "not yet". FluidAudio's streaming
            // encoder is a *different bundle* from the offline one loaded
            // above - `streamingEncoderFile` against `offlineEncoderFile` -
            // carried in four [left, chunk, right] tiers with the attention
            // mask baked in at conversion time. It is a second ~591 MB
            // download and its own row: `fluid.parakeet-unified@stream-<ms>`.
            // Nothing this row could download would make this true.
            live: false,
            wordTimestamps: true,
            segmentTimestamps: true,
            // Through the CTC spotter row, driven by this engine rather than
            // by the manager's own `configureVocabularyBoosting`: that helper
            // resolves its tokenizer through FluidAudio's private cache
            // directory, which would put the spotter's weights outside the
            // model store. See `VocabularyBooster.load`.
            //
            // Measured on this row: three mangled proper nouns in one clip
            // corrected, with nothing else in the sentence touched.
            vocabulary: true,
            diarization: false,
            languageID: false,
            // False, unlike every other row here, because this model takes no
            // hint: it has one language baked in, `prepare` ignores the tag it
            // is handed, and `transcribe` has nothing to pass one to. Claiming
            // otherwise would have the applet render a language picker that
            // changes nothing.
            languageHint: false,
            // English only, and unlike the Nemotron row this is a real closed
            // list rather than a placeholder: the model has one language and
            // one vocabulary. The *CLI* warns on any other tag - see
            // `capabilities.supports(language:)` and its callers - which is not
            // the same as this engine warning, and is worth not confusing.
            languages: ["en"],
            minimumMacOS: "15.0")
    }

    // MARK: - Lifecycle

    /// Loads the weights, and for the multilingual checkpoint the language.
    ///
    /// The language is a load-time fact there, not a per-call option:
    /// FluidAudio builds the encoder's `prompt_id` input once, in
    /// `loadModels(from:)`, from the family the manager was created with, and
    /// offers no way to change it afterwards. So a different language is a new
    /// manager and a second load. That load is the CoreML cache's, seconds and
    /// not the first compile's minute, and the old manager is released before
    /// the new one loads, so for callers that take turns the two encoders are
    /// never in memory together. (Three or more concurrent callers can overlap
    /// one load with another's release.)
    ///
    /// Hence the loop rather than straight-line code: a caller that joins a
    /// load in flight looks again when it finishes, because that load may have
    /// been for another caller's language.
    @discardableResult
    func prepare(language: String?, progress: @escaping LoadProgressHandler) async throws -> String? {
        let wanted = checkpoint == .nemotronMultilingual ? UnifiedCheckpoint.prompt(for: language) : .auto
        // An `unload()` while this call is suspended anywhere below ends it.
        // A load that completed does not mean a manager is present - `unload()`
        // can land in between - and reporting success there would emit an
        // `engine.ready` for an engine holding nothing. Worse, a swap whose
        // `cleanup` it lands in would go on to load a fresh manager after
        // `unload()` returned having reported the memory freed.
        let entered = epoch
        // The load this call last waited for. Its owner clears `loading` only
        // when it resumes, which can be after this call does, and awaiting a
        // finished task returns without suspending: looping back onto the same
        // task would spin on the actor forever and the owner would never run
        // (measured with a standalone copy of this loop: 20 hangs in 20 runs).
        var joined: Task<Void, Error>?
        while true {
            guard entered == epoch else {
                throw SpeechError.runtime("'\(id)' was unloaded while preparing")
            }
            if manager != nil, loadedLanguage == wanted {
                return reported(wanted)
            }
            if let loading, loading != joined {
                joined = loading
                try await loading.value
                continue
            }
            if let current = manager {
                // Loaded with another prompt. Cleared before the suspension, so
                // nothing that runs during `cleanup` can use a manager on its
                // way out.
                manager = nil
                await current.cleanup()
                continue
            }
            let task = Task { try await load(language: wanted, progress: progress) }
            loading = task
            // Cleared only if this call's registration is still the current
            // one. An `unload()` during the load clears `loading` itself, and a
            // `prepare` after it registers a new task; clearing that one would
            // let the `prepare` after *that* start a second concurrent load of
            // the same 1.2 GB encoder.
            defer { if loading == task { loading = nil } }
            try await task.value
            guard entered == epoch else {
                throw SpeechError.runtime("'\(id)' was unloaded while preparing")
            }
            // Done, without looking again: a caller for another language may
            // already have swapped this load out, and looping here would have
            // the two take turns reloading. `transcribe` re-applies its own
            // language, so last caller wins.
            return reported(wanted)
        }
    }

    /// The language to report for a prompt. The English model has exactly one
    /// language, so that is a fact rather than a guess even when the caller
    /// named nothing; `auto` resolves to whatever the model hears, which this
    /// manager does not report, so there is nothing more specific to say.
    private func reported(_ prompt: NemotronUnifiedLanguage) -> String? {
        switch checkpoint {
        case .parakeetEnglish: return "en"
        case .nemotronMultilingual: return prompt == .auto ? nil : prompt.rawValue
        }
    }

    private func load(language: NemotronUnifiedLanguage, progress: @escaping LoadProgressHandler) async throws {
        let directory = try store.directory(for: spec)
        switch try store.state(of: spec, isComplete: check) {
        case .installed:
            break
        case .partial:
            throw SpeechError.modelMissing(
                "'\(id)' is only partially downloaded; run 'speech models download \(id)' to finish it")
        case .missing, .systemManaged, .unknown:
            throw SpeechError.modelMissing(
                "'\(id)' is not installed; run 'speech models download \(id)'")
        }

        // Three CoreML bundles with no progress callback of their own.
        progress(LoadProgress(phase: .compiling))
        let started = epoch
        let manager = makeManager(language: language)
        do {
            // `loadModels(from:)`, never `loadModels(to:)`. The `to:` overload
            // is the download path - it can fetch, and on a load failure it
            // purges the directory and fetches again - which is precisely what
            // `prepare` must never do. This overload touches no network at all.
            try await manager.loadModels(
                from: FluidPaths.unifiedRepo(in: directory, checkpoint: checkpoint))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SpeechError.runtime(
                "cannot load '\(id)' from \(directory.path): \(error.localizedDescription)")
        }
        // `unload()` can only run while this call is suspended inside
        // `loadModels`, and that is exactly where it does run. Assigning
        // unconditionally would hand the engine a fully loaded 1.2 GB manager
        // *after* `unload()` returned having reported the memory freed - which
        // is the one thing `unload` exists to do for Speech.app.
        guard started == epoch else {
            await manager.cleanup()
            return
        }
        self.manager = manager
        self.loadedLanguage = language
    }

    /// A manager for this row's checkpoint, precision and, for the
    /// multilingual checkpoint, language prompt. Every other `UnifiedConfig`
    /// field is the default the English row has always used.
    private func makeManager(language: NemotronUnifiedLanguage) -> UnifiedAsrManager {
        UnifiedAsrManager(
            config: UnifiedConfig(family: checkpoint.family(language: language)),
            encoderPrecision: precision)
    }

    /// Fetches the weights. Only `speech models download` calls this.
    ///
    /// This is the one family whose own downloader is trustworthy enough to use
    /// as-is. `loadWithRecovery` validates each `.mlmodelc` it fetched -
    /// directory shape, `coremldata.bin` present, no leftover `.partial`
    /// staging files - rather than testing for paths, so an interrupted fetch
    /// is detected instead of mistaken for a warm cache; and when a load fails
    /// anyway it purges the row's repo directory and re-fetches once. Neither
    /// Canary's hand-built cache eviction nor Nemotron's marker deletion is
    /// needed here.
    ///
    /// It loads as a side effect of downloading, and that is deliberate: the
    /// verification that matters is that CoreML can open these files, which is
    /// also the step that triggers their purge-and-retry when it cannot.
    ///
    /// But it is a tradeoff, not free, and the completeness probe below is what
    /// bounds it. `loadWithRecovery` treats *any* load failure that is not
    /// cancellation, offline or a retryable network error as corruption - and a
    /// CoreML failure is none of those - so on a machine where the encoder
    /// genuinely cannot build an execution plan (their issue #828, seen on
    /// A-series with int8) it would purge a complete 614 MB download and fetch
    /// it again on *every* retry, forever, while reporting a download failure
    /// about a download that worked perfectly.
    ///
    /// So: when the files are already complete, this verifies them with a plain
    /// local load and never enters that path. The failure is then reported as
    /// what it is, and names the escape hatch FluidAudio logs but does not
    /// surface.
    func install(progress: @escaping LoadProgressHandler) async throws {
        let directory = try store.beginInstall(spec)
        FluidNetwork.allowDownloads()
        defer { FluidNetwork.denyByDefault() }

        // The language prompt does not change which files are fetched or how
        // they load, so the install verifies with `auto`.
        let installer = makeManager(language: .auto)
        do {
            if check(directory) {
                // Everything is on disk already - a retry after a load failure,
                // or a row someone copied in. Verify without the download path,
                // so a model this machine cannot run costs one load rather than
                // an unbounded re-download loop.
                try await installer.loadModels(
                    from: FluidPaths.unifiedRepo(in: directory, checkpoint: checkpoint))
            } else {
                try await installer.loadModels(
                    to: directory,
                    progressHandler: FluidProgress.handler(.installingRepo, progress))
            }
        } catch is CancellationError {
            await installer.cleanup()
            throw CancellationError()
        } catch {
            await installer.cleanup()
            throw Self.installFailure(
                error, id: id, model: checkpoint.model, downloaded: check(directory),
                precision: precision)
        }
        await installer.cleanup()
        try store.finishInstall(spec, isComplete: check)
    }

    /// Tells a download failure from a load failure, because the fix differs
    /// and only one of them is worth retrying.
    private static func installFailure(
        _ error: Error, id: String, model: String, downloaded: Bool,
        precision: UnifiedEncoderPrecision
    ) -> SpeechError {
        guard downloaded else {
            return .runtime("downloading '\(id)' failed: \(error.localizedDescription)")
        }
        var message = "'\(id)' downloaded but its models could not be loaded on this Mac:"
            + " \(error.localizedDescription)"
        if precision == .int8 {
            // FluidAudio logs this hint and then throws; nobody reading our
            // error would ever see it.
            message += ". Some chips cannot build an execution plan for the int8"
                + " encoder from an intact download - try 'fluid.\(model)@fp16'"
        }
        return .runtime(message)
    }



    /// Fails now rather than after the audio has been decoded and the weights
    /// loaded: whether the spotter row is installed is a filesystem question
    /// that does not need any of that.
    func validate(_ options: TranscribeOptions) async throws {
        guard !options.vocabulary.isEmpty else { return }
        try VocabularyBooster.requireSpotter(modelsDirectory: spec.modelsDirectory)
    }

    /// The booster for this call's terms, or nil when none were asked for.
    ///
    /// Built lazily because the terms arrive with the transcribe call and not
    /// before it, and cached because loading the spotter is a 103 MB model
    /// load. The cache is not exercised by the CLI today - `transcribe` makes
    /// one call per process and `eval` passes no vocabulary - so it is there
    /// for the embedded callers stage 5 brings, not for a measurement this
    /// change can claim.
    ///
    /// Two hazards, both from `load` being a suspension point in a reentrant
    /// actor. A second caller arriving during the load must join it rather than
    /// start its own 103 MB load, and a load that finishes after `unload()` has
    /// run must not quietly re-populate an engine that reported its memory
    /// freed. The epoch answers the second; joining the in-flight task answers
    /// the first.
    private func booster(for terms: [String]) async throws -> VocabularyBooster? {
        guard !terms.isEmpty else { return nil }
        if let booster, booster.terms == terms { return booster }
        if let boosterTask {
            // A failed load must not stop this caller from trying its own.
            _ = try? await boosterTask.value
            if let booster, booster.terms == terms { return booster }
        }
        let started = boosterEpoch
        let task = Task {
            try await VocabularyBooster.load(terms: terms, modelsDirectory: spec.modelsDirectory)
        }
        boosterTask = task
        defer { if started == boosterEpoch { boosterTask = nil } }
        let built = try await task.value
        // Usable for this call either way; cached only if the engine is still
        // the one that asked for it.
        if started == boosterEpoch { booster = built }
        return built
    }

    func unload() async {
        // The bump is what makes the cancel meaningful: `loadModels` observes
        // no cancellation of its own, so an in-flight load runs to completion
        // regardless and has to be told, when it gets there, that it has been
        // abandoned. The other three engines share this shape and should be
        // swept with the stage-4 concurrency work.
        epoch &+= 1
        loading?.cancel()
        loading = nil
        await manager?.cleanup()
        manager = nil
        loadedLanguage = .auto
        boosterEpoch &+= 1
        boosterTask = nil
        booster = nil
    }

    // MARK: - Transcription

    func transcribe(samples: [Float], options: TranscribeOptions) async throws -> [Segment] {
        guard manager != nil else {
            throw SpeechError.runtime("'\(id)': prepare() was not called")
        }
        // This call's language, when the loaded prompt is another one.
        // Not hypothetical: `Evaluator` prepares every distinct language of a
        // manifest up front, so the prompt left loaded is the last one it
        // prepared, and each row's own language has to be applied here - the
        // way `NemotronEngine.transcribe` does it. No language means `auto`,
        // as it does for `prepare` and for Nemotron, so a manifest row without
        // a language is not transcribed with the previous row's prompt. Both
        // callers pass `prepare` and `transcribe` the same language, so a
        // single-language run never reloads here.
        if checkpoint == .nemotronMultilingual,
           UnifiedCheckpoint.prompt(for: options.language) != loadedLanguage {
            try await prepare(language: options.language) { _ in }
        }
        guard let manager else {
            throw SpeechError.runtime("'\(id)' was unloaded while preparing")
        }
        // Read with the manager, not after the awaits below: another caller's
        // `prepare` can swap the prompt while this one is transcribing.
        let language = reported(loadedLanguage)
        guard !samples.isEmpty else { return [] }

        // No reset here, and that is checked rather than assumed. Unlike the
        // Nemotron manager, this one carries nothing across calls that matters:
        // `transcribeWithTimings` builds a fresh chunk grid from the samples it
        // is handed, and `transcribeWindow` resets the RNN-T decoder before
        // every window. `UnifiedAsrManager.reset()` clears `bufferedSamples`
        // and `lastTranscript`, which belong to the streaming API this engine
        // never touches - so calling it would be ceremony, and ceremony that
        // can throw, since it reallocates decoder state.
        let result: UnifiedAsrManager.TranscriptionWithTimings
        do {
            // Whole files go in as they are: the manager lays a fixed 15 s / 2 s
            // overlapping grid over the samples and merges the seams by
            // case-folded token matching.
            result = try await manager.transcribeWithTimings(samples)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SpeechError.runtime("'\(id)' failed to transcribe: \(error.localizedDescription)")
        }

        var text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }

        // After decoding, and only rewriting words, so the timings below still
        // describe the audio even when the text changed.
        if let booster = try await booster(for: options.vocabulary),
           let boosted = await booster.rescore(
               text: text, timings: result.tokenTimings, samples: samples) {
            text = boosted
        }

        let duration = Double(samples.count) / AudioDecoder.sampleRate
        let words = Self.words(from: result.tokenTimings, wanted: options.wantWordTimestamps)
        return [
            Segment(
                id: 0,
                start: words?.first?.start ?? 0,
                end: words?.last?.end ?? duration,
                text: text,
                words: words,
                // No per-utterance confidence from this manager.
                confidence: nil,
                language: language)
        ]
    }

    private static func words(from timings: [TokenTiming], wanted: Bool) -> [Word]? {
        guard wanted, !timings.isEmpty else { return nil }
        let built = buildWordTimings(from: timings)
        guard !built.isEmpty else { return nil }
        return built.map { Word(text: $0.word, start: $0.startTime, end: $0.endTime) }
    }

    func makeLiveSession(options: TranscribeOptions) async throws -> any LiveSession {
        throw SpeechError.unavailable(
            "'\(id)' has no live mode in this build (arrives in stage 4)")
    }
}
