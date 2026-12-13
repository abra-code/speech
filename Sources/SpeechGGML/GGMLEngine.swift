// GGMLEngine.swift - `ggml.*`, transcribe.cpp's ggml runtime on Metal.
//
// The third backend, and the one with the least to hide. FluidAudio needed a
// file of path conventions before a model would load; here a row is one GGUF,
// `Model(path:)` loads it, and the library reports its own capabilities. What
// this engine owns is the three places where that simplicity runs out.
//
// **The audio ceiling.** A long file has to arrive in pieces, with the
// transcripts stitched back and the timestamps offset. How long a piece may be
// is `GGMLPieces`: the declared `capabilities.maxAudioMs` is an input bound, far
// longer than any family transcribes well or even survives. The cut points come
// from an `AudioSegmenter` injected by the caller, which is why this target does
// not depend on SpeechFluid.
//
// **The language gate.** Some families have no language identification at all,
// and the library's answer to a missing hint is a default, not an error - which
// means Polish audio comes back as confident English prose. So a row that
// cannot detect its own language refuses to prepare without one.
//
// **The exit assert.** ggml's Metal device is torn down by a C++ static
// destructor at process exit, and it asserts if any model still holds device
// buffers at that moment - `GGML_ASSERT([rsets->data count] == 0) failed`,
// printed as a native backtrace over whatever the program was really doing. A
// loaded model must therefore be released before the process ends, which is
// what `unload()` is for and why `transcribe` and `eval` call it on their
// failure paths as well as their success paths.
//
// `unload()` is not a guarantee that the memory is back the moment it returns:
// an actor is reentrant, so it can run while a `transcribe` is suspended on a
// decode, and that call holds its own strong reference to the session until it
// finishes. It drops this engine's references; the last one wins.

import Foundation
import SpeechCore
import TranscribeCpp

actor GGMLEngine: TranscriptionEngine {
    nonisolated let id: String
    nonisolated let capabilities: EngineCapabilities
    private nonisolated let check: ModelCompletenessCheck
    nonisolated var completenessCheck: ModelCompletenessCheck? { check }

    private let spec: EngineSpec
    private let row: GGMLRow
    private let quant: String
    private let store: ModelStore
    private let segmenter: any AudioSegmenter

    /// nil until `prepare`. The session is bound to the model and both are
    /// dropped together, because the C contract allows one in-flight run per
    /// model and there is no reason to keep a second one around.
    private var model: Model?
    private var session: GGMLSession?
    /// What the loaded model actually said about itself. The catalog's copy is
    /// advisory; this one gates.
    private var loaded: Capabilities?
    private var loading: Task<Void, Error>?
    /// The GGUF transcribe.cpp mapped, while it is loaded. Since 0.4.1 the
    /// library maps the file rather than copying it wherever Metal can use
    /// host memory, which on Apple silicon is always.
    private var weightsPath: String?

    init(spec: EngineSpec, row: GGMLRow, quant: String, segmenter: any AudioSegmenter) {
        self.spec = spec
        self.row = row
        self.quant = quant
        self.id = spec.catalogID
        self.store = ModelStore(root: spec.modelsDirectory)
        self.segmenter = segmenter
        self.check = GGMLCatalog.isComplete
        self.capabilities = EngineCapabilities(
            batch: true,
            // Per row, from the GGUF's own `supportsStreaming`. Only two of the
            // built-in families have a streaming decoder, and the gate is the
            // loaded model rather than this flag - see `makeLiveSession`.
            live: row.streaming,
            wordTimestamps: row.wordTimestamps,
            segmentTimestamps: row.segmentTimestamps,
            // transcribe.cpp has no hotword or biasing surface anywhere in its
            // API - not a gap in this wrapper, an absence in the library.
            vocabulary: false,
            diarization: false,
            languageID: row.languageID,
            languageHint: true,
            languages: row.languages,
            // transcribe.cpp itself declares macOS 13, but the binary's floor is
            // 15, and a row cannot name a system it can never be reached on.
            minimumMacOS: "15.0")
    }

    // MARK: - Lifecycle

    private var weightsURL: URL {
        get throws {
            try store.directory(for: spec)
                .appendingPathComponent(GGMLCatalog.weightsName, isDirectory: false)
        }
    }

    /// Loads already-downloaded weights. Never fetches - see `install`.
    @discardableResult
    func prepare(language: String?, progress: @escaping LoadProgressHandler) async throws -> String? {
        if model == nil {
            if let loading {
                try await loading.value
            } else {
                let task = Task { try await load(progress: progress) }
                loading = task
                defer { loading = nil }
                try await task.value
            }
        }
        // Checked after the load, not before, because the authority is the
        // model's own list and that does not exist until it is open.
        return try resolveLanguage(language)
    }

    private func load(progress: @escaping LoadProgressHandler) async throws {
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

        let path = try weightsURL.path
        progress(LoadProgress(phase: .compiling, file: GGMLCatalog.weightsName))
        try GGMLRuntime.start()

        let loadedPair: (model: Model, session: GGMLSession)
        do {
            loadedPair = try await GGMLSession.load(
                path: path, backend: GGMLRuntime.backend, label: id)
        } catch {
            throw SpeechError.runtime(
                "cannot load '\(id)' from \(path): \(Self.describe(error))")
        }
        // Throws since transcribe.cpp 0.4.0, whose models declare roles: a GGUF
        // that only diarizes, identifies languages or detects speech has no
        // speech-to-text capabilities to read, and says so as `.unsupportedRole`.
        // In practice the session creation inside `GGMLSession.load` refuses
        // such a model first, with the same error, so this is the backstop.
        let capabilities: Capabilities
        do {
            capabilities = try loadedPair.model.capabilities
        } catch {
            throw SpeechError.runtime(
                "'\(id)' loaded from \(path) but cannot transcribe: \(Self.describe(error))")
        }
        self.model = loadedPair.model
        self.session = loadedPair.session
        self.loaded = capabilities
        self.weightsPath = path
    }

    func residentMappedModelBytes() async -> Int64? {
        guard model != nil, let weightsPath else { return nil }
        return SystemInfo.residentMappedBytes(ofFile: weightsPath)
    }

    /// The language this run will use, spelled the way this model spells it.
    ///
    /// Three failures are worth separating, and the third is the one that cost
    /// a debugging session. A row with no language identification and no hint
    /// is a *usage* problem: Canary given Polish audio and no hint does not
    /// fail, it returns fluent English prose about the same subject, because a
    /// missing source language turns its prompt into a translation request. A
    /// hint the model does not carry is an unsupported language, a different
    /// exit code. And a hint the model carries under a different *spelling* is
    /// neither - it is the caller being right and the string being wrong.
    ///
    /// That last one is not hypothetical or cosmetic. Measured on these
    /// weights: `nemotron-3.5-asr-streaming-0.6b` accepts `pl-PL` and rejects
    /// `pl` with "unsupported language", while `canary-1b-v2`, `qwen3-asr` and
    /// `whisper-large-v3-turbo` accept `pl` and reject `pl-PL`. So normalizing
    /// to a primary subtag breaks one half of the catalog and passing the
    /// caller's tag through unchanged breaks the other. The only thing that
    /// works for both is to hand back the model's own string.
    private func resolveLanguage(_ requested: String?) throws -> String? {
        let supported = loaded?.languages ?? []
        guard let raw = requested, !raw.isEmpty else {
            if loaded?.supportsLanguageDetect == true { return nil }
            throw SpeechError.usage(
                "'\(id)' cannot detect the spoken language, so it needs one:"
                + " pass --language <tag>"
                + (supported.isEmpty ? "" : " (has: \(supported.joined(separator: ", ")))"))
        }
        // A model that declares no languages is language-agnostic as far as
        // this program can tell; pass the caller's tag through and let the
        // library have the final word rather than inventing a gate.
        guard !supported.isEmpty else { return raw }
        guard let match = Self.matchLanguage(raw, in: supported) else {
            throw SpeechError.unsupportedLanguage(
                "'\(id)' does not support '\(raw)' (has: \(supported.joined(separator: ", ")))")
        }
        return match
    }

    /// The model's own spelling of a requested language. `Language.match` owns
    /// the rule; this stays as a name the tests already use.
    static func matchLanguage(_ requested: String, in supported: [String]) -> String? {
        Language.match(requested, in: supported)
    }

    /// Loads the weights, reads what they say about themselves, and releases
    /// them. For `speech models add`, which writes a catalog entry from the
    /// answers instead of from a model card.
    ///
    /// Not `prepare`: that also resolves a language, and a model with no
    /// language identification refuses without one - which is a fact to record
    /// here, not a reason to fail.
    func probe() async throws -> GGMLProbe {
        if model == nil { try await load(progress: { _ in }) }
        guard let model, let loaded else {
            throw SpeechError.runtime("'\(id)': the model did not load")
        }
        let kind = loaded.maxTimestampKind
        let probe = GGMLProbe(
            architecture: model.arch,
            variant: model.variant,
            languages: loaded.languages,
            languageID: loaded.supportsLanguageDetect,
            streaming: loaded.supportsStreaming,
            // The finest granularity the family can produce; `.auto` is never
            // reported here, only requested.
            wordTimestamps: kind == .word || kind == .token,
            segmentTimestamps: kind == .segment || kind == .word || kind == .token,
            maxAudioSeconds: loaded.maxAudioMs > 0 ? Double(loaded.maxAudioMs) / 1000 : nil)
        // Released before returning: ggml asserts at exit on a model that still
        // holds Metal buffers.
        await unload()
        return probe
    }

    /// Fetches the weights. Only `speech models download` calls this.
    func install(progress: @escaping LoadProgressHandler) async throws {
        guard let file = row.fileName(quant: quant) else {
            throw SpeechError.runtime("'\(id)': the catalog names no file for @\(quant)")
        }
        progress(LoadProgress(phase: .listing, file: file))
        let listing = try await HuggingFace.tree(repo: row.repo)
        guard let entry = listing.first(where: { $0.path == file }) else {
            // Deliberately "did not list" rather than "has no": the tree API
            // answers one page, so this listing is what was returned and not
            // necessarily everything the repository holds.
            throw SpeechError.runtime(
                "\(row.repo) did not list '\(file)';"
                + " it listed \(listing.map(\.path).sorted().joined(separator: ", "))")
        }

        // The marker goes down before the first byte, so an interrupted install
        // reads as partial and not as a row that is merely small.
        let directory = try store.beginInstall(spec)
        let destination = directory.appendingPathComponent(
            GGMLCatalog.weightsName, isDirectory: false)
        try await HuggingFace.download(
            repo: row.repo, file: file, to: destination,
            expectedSize: entry.size, oid: entry.oid, progress: progress)
        progress(LoadProgress(phase: .installing, file: file))
        try store.finishInstall(spec, isComplete: check)
    }

    func unload() async {
        // Order matters: the session holds a strong reference to the model, so
        // dropping the model first would free nothing.
        //
        // And a live session holds the same `GGMLSession`, so while one is
        // alive this frees nothing at all - the model is released when the
        // session is. That is fine for `speech stream`, which drops its session
        // when the verb returns, moments later. A host that keeps a
        // `LiveSession` alive past this call keeps the weights with it, and
        // must drop the session before the process exits or ggml asserts on the
        // Metal buffers it still holds.
        session = nil
        model = nil
        loaded = nil
        weightsPath = nil
    }

    // MARK: - Transcription

    func transcribe(samples: [Float], options: TranscribeOptions) async throws -> [SpeechCore.Segment] {
        guard let session, let loaded else {
            throw SpeechError.runtime("'\(id)': prepare() was not called")
        }
        guard !samples.isEmpty else { return [] }

        let language = try resolveLanguage(options.language)
        let kind = Self.timestampKind(
            wantWords: options.wantWordTimestamps && row.wordTimestamps,
            ceiling: loaded.maxTimestampKind)
        let runOptions = RunOptions(
            timestamps: kind,
            language: language,
            specKDrafts: -1)

        // The declared `maxAudioMs` is an input bound, not a length a run
        // survives: see `GGMLPieces`. Audio under the ceiling, which includes
        // any single utterance, comes back from the segmenter as one range and
        // this is a plain single run.
        let cap = GGMLPieces.ceilingSeconds(
            architecture: model?.arch ?? "", declaredMs: loaded.maxAudioMs,
            audioSeconds: Double(samples.count) / AudioDecoder.sampleRate)
        let ranges = try await segmenter.split(samples: samples, maxSeconds: cap)

        var segments: [SpeechCore.Segment] = []
        for range in ranges {
            try await transcribePiece(
                range, of: samples, session: session, runOptions: runOptions,
                language: language, into: &segments)
        }
        return segments
    }

    /// Below this a refused piece is not cut again: the refusal is reported.
    static let shortestRetrySeconds: Double = 5

    /// "4:05", or "1:02:07" past an hour: where in a recording a piece starts.
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let (hours, minutes, secs) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// Whether a refusal can go away when the same audio is given in shorter
    /// pieces. A text decoder that falls into repeating itself fills its
    /// generation budget on as little as ten seconds (Granite 4.0 1B did, on one
    /// of four 5-minute recordings), and memory and context are length limits by
    /// definition. One such piece must not cost a long recording its transcript.
    ///
    /// Since transcribe.cpp 0.4.0 the library also catches the loop itself and
    /// stops with `.outputRepetition` instead of running out the budget; its
    /// header says the same audio loops again but "splitting it at a different
    /// point may not", which is exactly this retry.
    static func isRetriableWithShorterPieces(_ error: TranscribeError) -> Bool {
        switch error {
        case .outputTruncated, .outputRepetition, .inputTooLong, .outOfMemory: return true
        default: return false
        }
    }

    /// Runs one piece and appends its segments. A piece refused for its length
    /// is cut at quiet points into pieces of at most half its length, which are
    /// run in turn, down to `shortestRetrySeconds`.
    private func transcribePiece(
        _ range: SampleRange, of samples: [Float], session: GGMLSession, runOptions: RunOptions,
        language: String?, into segments: inout [SpeechCore.Segment]
    ) async throws {
        try Task.checkCancellation()
        guard range.count > 0 else { return }
        let piece = range.start == 0 && range.end == samples.count
            ? samples
            : Array(samples[range.start..<range.end])
        let transcript: Transcript
        do {
            transcript = try await session.run(piece, options: runOptions)
        } catch let error as TranscribeError {
            // A canceled run is a cancellation, not a transcription
            // failure: the partial the library preserved is discarded on
            // purpose, because a caller that pressed Ctrl-C is not asking
            // for half a transcript to be written over the whole one.
            if case .aborted = error, Task.isCancelled { throw CancellationError() }
            let seconds = range.endSeconds - range.startSeconds
            if Self.isRetriableWithShorterPieces(error), seconds > Self.shortestRetrySeconds {
                let halves = try await segmenter.split(samples: piece, maxSeconds: seconds / 2)
                if halves.count > 1 {
                    for half in halves {
                        try await transcribePiece(
                            SampleRange(start: range.start + half.start, end: range.start + half.end),
                            of: samples, session: session, runOptions: runOptions,
                            language: language, into: &segments)
                    }
                    return
                }
            }
            // Where, because on a long recording the library's own message
            // names only the last and shortest piece it was given.
            let place = Self.isRetriableWithShorterPieces(error)
                ? " (at \(Self.clock(range.startSeconds))-\(Self.clock(range.endSeconds)), in pieces as short as"
                    + " \(Int(Self.shortestRetrySeconds)) s)"
                : ""
            throw SpeechError.runtime("'\(id)' failed to transcribe: \(Self.describe(error))\(place)")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SpeechError.runtime("'\(id)' failed to transcribe: \(Self.describe(error))")
        }
        segments.append(contentsOf: Self.segments(
            from: transcript,
            offset: range.startSeconds,
            fallbackEnd: range.endSeconds,
            firstID: segments.count,
            language: language,
            wordsFromTokens: runOptions.timestamps == .word))
    }

    func makeLiveSession(options: TranscribeOptions) async throws -> any LiveSession {
        guard let session, let loaded, let model else {
            throw SpeechError.runtime("'\(id)': prepare() was not called")
        }
        // The loaded model has the final word, exactly as it does for languages
        // and timestamps. `row.streaming` is what the catalog can say before a
        // download; this is what is actually true of these weights.
        guard loaded.supportsStreaming else {
            throw SpeechError.unavailable(
                "'\(id)' has no streaming decoder;"
                + " run 'speech engines' and pick a row with the 'live' flag")
        }

        let language = try resolveLanguage(options.language)
        let kind = Self.timestampKind(
            wantWords: options.wantWordTimestamps && row.wordTimestamps,
            ceiling: loaded.maxTimestampKind)
        let runOptions = RunOptions(timestamps: kind, language: language, specKDrafts: -1)

        return try await GGMLLiveSession.make(
            session: session,
            catalogID: id,
            language: language,
            runOptions: runOptions,
            streamExtension: try Self.streamExtension(for: model, configured: row.stream, id: id),
            segmentation: options.segmentation)
    }

    /// The stream extension for this model: the catalog's, when the entry names
    /// one, else the engine's own choice below.
    ///
    /// A configured kind the loaded model does not accept is refused rather
    /// than dropped: the entry is a claim about these weights, and quietly
    /// streaming with the library's defaults instead is the exact failure the
    /// Nemotron measurement below records - an empty transcript reported as a
    /// success.
    static func streamExtension(
        for model: Model, configured: CatalogStream?, id: String
    ) throws -> StreamExtension? {
        guard let configured else { return streamExtension(for: model) }
        let chosen: StreamExtension
        switch configured.kind {
        case "none":
            return nil
        case "parakeet_buffered":
            chosen = .parakeetBuffered(ParakeetBufferedStreamOptions(
                leftMs: configured.leftMs, chunkMs: configured.chunkMs, rightMs: configured.rightMs))
        case "parakeet_stream":
            chosen = .parakeetStream(ParakeetStreamOptions(attContextRight: configured.attContextRight))
        case "voxtral_realtime":
            chosen = .voxtralRealtime(VoxtralRealtimeStreamOptions(
                numDelayTokens: configured.numDelayTokens,
                minDecodeIntervalMs: configured.minDecodeIntervalMs))
        default:
            // The decoder refuses any other kind, so this is a catalog built in
            // code rather than read from a file.
            throw SpeechError.usage("'\(id)': unknown stream kind '\(configured.kind)' in the catalog")
        }
        guard model.accepts(chosen) else {
            throw SpeechError.unavailable(
                "'\(id)': the catalog asks for stream kind '\(configured.kind)',"
                + " which this model does not accept; fix the entry's 'stream'")
        }
        return chosen
    }

    /// The family-specific stream extension this model accepts, if any, for an
    /// entry whose catalog entry does not say.
    ///
    /// Asked of the model rather than kept in a table beside the row. The
    /// library exposes `accepts(_:)` for exactly this, and stage 2 spent a day
    /// learning that a capability table written from model cards is a table of
    /// guesses - four of its entries were wrong. A family this build has never
    /// seen gets nil and the default stream parameters, which is the right
    /// answer for "we do not know" and not a failure.
    ///
    /// The built-in streaming entries now carry their settings in
    /// catalog/ggml.json, so this is the fallback for a model added without
    /// one - including another quantization of Nemotron added under its own
    /// name, which is why the measured value below stays here too.
    static func streamExtension(for model: Model) -> StreamExtension? {
        let candidates: [StreamExtension] = [
            .parakeetBuffered(ParakeetBufferedStreamOptions()),
            // `attContextRight: 0` is not a tuning choice, it is the only value
            // that works. Measured 2026-09-05 on
            // `nemotron-3.5-asr-streaming-0.6b@q8_0`, the one row in this
            // catalog that accepts this extension:
            //
            //   0            the transcript, correct
            //   1, 2, 4, 8   the library throws
            //   13           no error, no text, ever
            //   nil          same as 13 - the library's own default
            //
            // The default is the dangerous one. It finalizes cleanly, reports
            // `state == .finished`, `lastStatus == nil`, and commits every
            // millisecond of audio, while returning an empty string - so a row
            // driven this way looks like a working live session in front of a
            // silent room. This is the fourth capability in this engine whose
            // published or default behavior turned out not to match the
            // weights; see the note at the top of catalog/ggml.json.
            //
            // A future family that accepts the same extension may want a
            // different value, and will need its own measurement rather than
            // inheriting this one.
            .parakeetStream(ParakeetStreamOptions(attContextRight: 0)),
        ]
        // Moonshine and Voxtral Realtime are deliberately absent. Neither has a
        // row in this catalog, so listing them would be dead code - and worse
        // than dead: they would be listed with default options, and the table
        // above is a measurement of what default options do to a family nobody
        // has checked. A new family gets nil and the library's defaults, which
        // is honest about "we have not measured this" rather than a claim that
        // it works.
        return candidates.first { model.accepts($0) }
    }

    // MARK: - Mapping

    /// What to ask for, never more than the model can give.
    ///
    /// Requesting a finer granularity than `maxTimestampKind` is a documented
    /// way to earn `UNSUPPORTED_TIMESTAMPS` from some families, and asking
    /// Whisper for word timings would fail a run that had every reason to
    /// succeed. `.auto` as a ceiling means "the richest this model has", so it
    /// imposes no clamp of its own.
    static func timestampKind(wantWords: Bool, ceiling: TimestampKind) -> TimestampKind {
        func rank(_ kind: TimestampKind) -> Int {
            switch kind {
            case .none: return 0
            case .segment: return 1
            case .word: return 2
            case .token, .auto: return 3
            }
        }
        let wanted: TimestampKind = wantWords ? .word : .segment
        return rank(wanted) <= rank(ceiling) ? wanted : ceiling
    }

    /// transcribe.cpp's transcript to ours, shifted by where its audio started.
    ///
    /// Word ranges come from each segment's `firstWord`/`nWords` rather than by
    /// matching text, and they are bounds-checked: the indices are `Int32` from
    /// a C struct, and a family that reports a range past the end of the array
    /// would otherwise crash the process rather than produce a slightly wrong
    /// transcript.
    ///
    /// `wordsFromTokens` is true when the run asked for word timings: then a
    /// family that returned timed tokens but neither words nor segments gets
    /// words rebuilt from its tokens (`words(fromTokens:offset:)`).
    static func segments(
        from transcript: Transcript, offset: Double, fallbackEnd: Double,
        firstID: Int, language: String?, wordsFromTokens: Bool = false
    ) -> [SpeechCore.Segment] {
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let allWords = transcript.words.map {
            SpeechCore.Word(
                text: $0.text,
                start: offset + Double($0.t0Ms) / 1000,
                end: offset + Double($0.t1Ms) / 1000)
        }

        guard !transcript.segments.isEmpty else {
            guard !text.isEmpty else { return [] }
            // No segmentation from the model: one segment for the piece, with
            // whatever words there were. Qwen3-ASR and Moonshine land here, and
            // so does GigaAM, whose words come from its tokens. Only here: a
            // family's segments index into its own word list, which rebuilt
            // words would not match.
            let pieceWords = allWords.isEmpty && wordsFromTokens
                ? Self.words(fromTokens: transcript.tokens, offset: offset)
                : allWords
            return [SpeechCore.Segment(
                id: firstID,
                start: pieceWords.first?.start ?? offset,
                end: pieceWords.last?.end ?? fallbackEnd,
                text: text,
                words: pieceWords.isEmpty ? nil : pieceWords,
                language: language)]
        }

        var out: [SpeechCore.Segment] = []
        for segment in transcript.segments {
            let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let start = Int(segment.firstWord)
            let count = Int(segment.nWords)
            let words: [SpeechCore.Word]?
            if start >= 0, count > 0, start + count <= allWords.count {
                words = Array(allWords[start..<(start + count)])
            } else {
                words = nil
            }
            guard !body.isEmpty || words?.isEmpty == false else { continue }
            // Keep the segment inside the audio it came from, and never let it
            // end before it starts.
            //
            // Two real cases, both of which the no-segments branch above
            // already handled and this one could not reach. A family that
            // reports segments while declaring `.none` timestamps gives every
            // one `t0Ms == t1Ms == 0`, which on a chunked file is a run of
            // zero-length cues all sitting at their chunk boundary; falling
            // back to the piece's own extent is the same repair the other
            // branch makes. And Whisper routinely ends its last segment past
            // the real audio, by up to its 30 s window, which on a chunked file
            // makes chunk N overlap chunk N+1 and puts the cues out of order.
            let rawStart = offset + Double(segment.t0Ms) / 1000
            let rawEnd = offset + Double(segment.t1Ms) / 1000
            let clampedStart = min(max(rawStart, offset), fallbackEnd)
            let clampedEnd = segment.t1Ms > segment.t0Ms
                ? min(max(rawEnd, clampedStart), fallbackEnd)
                : max(words?.last?.end ?? fallbackEnd, clampedStart)
            out.append(SpeechCore.Segment(
                // Numbered from what has been emitted, not from the position in
                // the model's list: the guard above can skip a segment, and the
                // caller passes the running emitted count as `firstID`. Using
                // the offered index made chunk two reuse an id chunk one had
                // already used, and `Segment.id` is the applet's transcript-row
                // key - a duplicate overwrites a row instead of appending.
                id: firstID + out.count,
                start: clampedStart,
                end: clampedEnd,
                text: body,
                words: words,
                speaker: segment.speakerId > 0 ? Int(segment.speakerId) : nil,
                language: language))
        }
        return out
    }

    /// Words rebuilt from timed tokens, for a family that returns no words.
    ///
    /// GigaAM (transcribe.cpp 0.6.0) declares token timestamps and fills the
    /// token list, but leaves the word and segment lists empty. Without this a
    /// GigaAM transcript had no word timings, and a subtitle file got one cue
    /// per 30-second piece. Its tokens are SentencePiece pieces, read by the
    /// rules of the library's own detokenizer: a leading U+2581 starts a word,
    /// and a byte token such as `<0xE1>` is one UTF-8 byte of a character the
    /// vocabulary lacks, put back together with its neighbors. `<unk>` carries
    /// nothing a reader can use and is skipped. A vocabulary that never uses
    /// the word marker gets no words, rather than one word the length of the
    /// piece.
    static func words(fromTokens tokens: [Token], offset: Double) -> [SpeechCore.Word] {
        // Compared by Unicode scalar, as the library compares bytes: `hasPrefix`
        // and `replacingOccurrences` match whole characters, so they miss a
        // marker that a combining mark follows ("\u{2581}\u{0301}").
        let marker: Unicode.Scalar = "\u{2581}"
        func startsWord(_ token: Token) -> Bool { token.text.unicodeScalars.first == marker }
        guard tokens.contains(where: startsWord) else { return [] }

        var words: [SpeechCore.Word] = []
        var bytes: [UInt8] = []
        var startMs: Int64 = 0
        var endMs: Int64 = 0
        func flush() {
            let text = String(decoding: bytes, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                words.append(SpeechCore.Word(
                    text: text,
                    start: offset + Double(startMs) / 1000,
                    end: offset + Double(max(endMs, startMs)) / 1000))
            }
            bytes = []
        }
        for token in tokens {
            if startsWord(token) { flush() }
            // A byte token is the whole piece, as the library reads it: one
            // with the marker in front is literal text.
            let byte = byteFallback(token.text)
            let piece = String(String.UnicodeScalarView(token.text.unicodeScalars.filter { $0 != marker }))
            guard byte != nil || (!piece.isEmpty && piece != "<unk>") else { continue }
            if bytes.isEmpty { startMs = token.t0Ms }
            if let byte {
                bytes.append(byte)
            } else {
                bytes.append(contentsOf: Array(piece.utf8))
            }
            endMs = token.t1Ms
        }
        flush()
        return words
    }

    /// The byte a SentencePiece byte-fallback token stands for: `<0xHH>`,
    /// exactly six characters, as transcribe.cpp's detokenizer reads it.
    static func byteFallback(_ piece: String) -> UInt8? {
        let characters = Array(piece.utf8)
        guard characters.count == 6,
              characters[0] == UInt8(ascii: "<"), characters[1] == UInt8(ascii: "0"),
              characters[2] == UInt8(ascii: "x"), characters[5] == UInt8(ascii: ">")
        else { return nil }
        // Two hex digits and nothing else: `UInt8(_:radix:)` alone would also
        // take a sign, as in "<0x+F>".
        let digits = String(decoding: characters[3...4], as: UTF8.self)
        guard digits.allSatisfy(\.isHexDigit) else { return nil }
        return UInt8(digits, radix: 16)
    }

    /// `TranscribeError` has no `LocalizedError` conformance, so
    /// `localizedDescription` on it produces "The operation couldn't be
    /// completed" and throws away the native message the library went to the
    /// trouble of building.
    static func describe(_ error: Error) -> String {
        guard let error = error as? TranscribeError else { return error.localizedDescription }
        switch error {
        case .invalidArgument(let m), .notImplemented(let m), .modelFileNotFound(let m),
             .modelLoad(let m), .outOfMemory(let m), .backend(let m), .unsupported(let m),
             .badStructSize(let m), .inputTooLong(let m), .versionMismatch(let m), .busy(let m),
             .unsupportedRole(let m), .inputTooShort(let m):
            return m
        case .aborted(let m, _), .outputTruncated(let m, _), .outputRepetition(let m, _):
            return m
        case .other(let status, let message):
            return "\(message) (status \(status))"
        }
    }
}

/// Process-wide transcribe.cpp setup.
///
/// `initBackends` is a scan the library expects once, and the log sink it
/// installs is documented as startup-only. Both are done here behind a flag so
/// that constructing several engines - which `speech engines` does - does not
/// re-scan the devices or reinstall the sink.
enum GGMLRuntime {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var started = false
    private nonisolated(unsafe) static var resolved: Backend = .auto

    /// The backend to load models on. Metal on every Mac this binary runs on;
    /// `.auto` is the honest answer if it is ever missing, rather than a hard
    /// failure on a machine that could still decode on the CPU.
    static var backend: Backend {
        lock.withLock { resolved }
    }

    static func start() throws {
        try lock.withLock {
            guard !started else { return }
            // ggml writes its device probe to stderr at info level. That is
            // twenty lines in front of a user who asked for a transcript, and
            // under --json it would interleave with the event stream, so the
            // sink is installed and silent unless SPEECH_GGML_LOG is set.
            if ProcessInfo.processInfo.environment["SPEECH_GGML_LOG"] != nil {
                Transcribe.setLogHandler { level, message in
                    FileHandle.standardError.write(Data("[ggml \(level)] \(message)\n".utf8))
                }
            } else {
                Transcribe.disableLogging()
            }
            try Transcribe.ensureCompatible()
            try Transcribe.initBackends()
            resolved = Transcribe.backendAvailable(.metal) ? .metal : .auto
            // Last, and only on the way out. Setting it first meant that a
            // throwing `ensureCompatible` or `initBackends` still latched the
            // flag, so every later attempt in the same process took the
            // `guard !started` early return and called `Model(path:)` against a
            // ggml build with no registered backends. Harmless for a CLI that
            // exits on the first failure; not harmless for Speech.app, which
            // retries.
            started = true
        }
    }
}
