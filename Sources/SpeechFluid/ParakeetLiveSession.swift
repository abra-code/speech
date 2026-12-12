// ParakeetLiveSession.swift - live mode for `fluid.parakeet-v3`.
//
// This is the row live mode needed. The two Apple modules stream, and so do two
// `ggml` families, but between them they cover English plus one row that lost
// to Apple in every language spike 2 measured. Parakeet v3 streams 25 languages
// including Polish, which is the claim the whole product rests on.
//
// FluidAudio's `SlidingWindowAsrManager` is a third streaming shape. It runs the
// offline encoder over overlapping windows: a window is assembled and decoded
// once `chunk + right` seconds of audio have arrived - 13 s with the config
// here - and once every `chunk` seconds (11 s) after that. Nothing is published
// before the first one.
//
// This session reads the manager's token-revision stream, `tokenUpdates`, and
// not its older text updates. The text updates stopped being append-only after
// FluidAudio 0.17.7: a window can re-spell the previous window's last word, and
// appending them doubled that word. What a revision says, and how revisions
// become segments, is in `SlidingWindowSegments`.
//
// Three properties of the library this file is built around:
//
// `finish()` returns the WHOLE transcript, not a remainder. Emitting its return
// value as a trailing segment duplicated the entire session's text on any run
// past 13 seconds. It is called for its flush - it ends the input, decodes the
// last window and sends the terminal revision - and its return value is
// deliberately discarded.
//
// `tokenUpdates` takes one subscriber per job, and only before any audio: a
// second read, or a late one, gets a stream that fails at once. It is read
// exactly once, in `start`, before `startStreaming`.
//
// A failed window ends the token stream for the rest of the job, on purpose:
// the library will not resume a revision lineage across a lost window. The
// text updates used to carry on past a failure with a gap in the transcript.
// This session stops instead - its next `feed` throws - and what was decoded
// before the failure is published as final, with the failure reported by
// `finish()`.
//
// Subscribing also changes the decode, slightly and by design: with a
// subscriber, the manager never retires a token it has already declared
// irrevocable when it reconciles a window seam.

import AVFoundation
import Foundation
import FluidAudio
import SpeechCore

actor ParakeetLiveSession: LiveSession {
    nonisolated let events: AsyncStream<LiveEvent>
    /// nil: `streamAudio` takes any format and resamples internally, so asking
    /// the pump to convert first would resample the same audio twice.
    nonisolated var preferredFormat: AVAudioFormat? { nil }

    private let manager: SlidingWindowAsrManager
    private let catalogID: String
    private let continuation: AsyncStream<LiveEvent>.Continuation

    private var reader: Task<Void, Never>?
    private var readerFinished = false
    /// The mapping, in a plain struct so it can be tested without four
    /// compiled CoreML models. See `SlidingWindowSegments`.
    private var segments: SlidingWindowSegments
    private var finishing = false
    private var finished = false
    /// Kept so a second `finish()` rethrows rather than reporting a clean run.
    private var failure: String?
    /// Why the token stream ended early. Set by the reader; `feed` throws it.
    private var streamFailure: String?
    /// Audio handed to the manager, in seconds. What a partial claims to end at.
    private var fedSeconds: Double = 0

    static func make(
        models: AsrModels,
        catalogID: String,
        language: String?,
        wantWords: Bool
    ) async throws -> ParakeetLiveSession {
        // `.streaming` rather than `.default`, and the difference is one knob:
        // a confirmation threshold of 0.80 against 0.85. (`.streaming` also
        // sets `hypothesisChunkSeconds` to 1.0, but nothing in the manager
        // reads it - it is exposed as `hypothesisChunkSamples` and used
        // nowhere.) The threshold decides only when the manager promotes text
        // into its own confirmed slot, which feeds the text updates this
        // session does not read. The lower value is kept because it is
        // what the library calls the streaming configuration, not because it
        // has been measured to matter.
        var config = SlidingWindowAsrConfig.streaming
        if let hint = FluidLanguage.parakeet(language) {
            // The hint only reaches the v3 joint decoder's script filter. It
            // exists because a streaming window carries far less acoustic
            // context than an offline chunk, which makes the model prone to
            // decoding into the wrong script - the failure this row cannot
            // afford, since its whole argument is the languages Apple lacks.
            config = config.applying(language: hint)
        }
        // Cheap insurance against a future config edit: the assembled window
        // must fit the model's fixed 15-second input, and the library enforces
        // that inside `startStreaming` where the error would arrive after the
        // microphone was already open.
        try config.validate()

        let manager = SlidingWindowAsrManager(config: config)
        do {
            try await manager.loadModels(models)
        } catch {
            throw SpeechError.runtime(
                "cannot start live mode for '\(catalogID)': \(error.localizedDescription)")
        }

        let session = ParakeetLiveSession(
            manager: manager, catalogID: catalogID, language: language, wantWords: wantWords)
        try await session.start()
        return session
    }

    private init(
        manager: SlidingWindowAsrManager, catalogID: String, language: String?, wantWords: Bool
    ) {
        self.manager = manager
        self.catalogID = catalogID
        self.segments = SlidingWindowSegments(language: language, wantWords: wantWords)
        let (events, continuation) = AsyncStream<LiveEvent>.makeStream()
        self.events = events
        self.continuation = continuation
    }

    private func start() async throws {
        // Subscribe first, and exactly once. The library takes one subscriber
        // per job and refuses one that arrives after audio, so this has to come
        // before `startStreaming` and before any `feed`.
        let updates = await manager.tokenUpdates
        reader = Task { [weak self] in await self?.consume(updates) }
        do {
            // `.microphone` is a label on the source, not a request for one:
            // this session never opens a device, it is fed by `LivePump`.
            try await manager.startStreaming(source: .microphone)
        } catch {
            reader?.cancel()
            reader = nil
            finishing = true
            finished = true
            await manager.cancel()
            continuation.finish()
            throw SpeechError.runtime(
                "'\(catalogID)' could not start live analysis: \(error.localizedDescription)")
        }
    }

    func feed(_ audio: CapturedAudio) async throws {
        guard !finishing else { return }
        // Thrown rather than swallowed: after a failed window the manager keeps
        // decoding but can publish nothing more, so carrying on would look like
        // a session that went quiet for the rest of the recording.
        if let streamFailure {
            throw SpeechError.runtime("'\(catalogID)' stopped transcribing: \(streamFailure)")
        }
        let buffer = audio.buffer
        if buffer.format.sampleRate > 0 {
            fedSeconds += Double(buffer.frameLength) / buffer.format.sampleRate
        }
        await manager.streamAudio(buffer)
    }

    func finish() async throws -> [Segment] {
        // `finishing`, not `finished`: the flush below is the longest await in
        // the file - it decodes the last window - and a second `finish()`
        // arriving inside it would run the whole teardown concurrently with the
        // first, flushing twice.
        guard !finishing else {
            if let failure {
                throw LiveSessionFailure(
                    segments: segments.finals,
                    message: "'\(catalogID)' could not finish the live stream: \(failure)")
            }
            return segments.finals
        }
        finishing = true

        do {
            // Called for its side effect and NOT for its return value, which is
            // the whole transcript rather than a remainder. It ends the input,
            // decodes the audio left over below one window's worth, sends that
            // as an ordinary revision and then sends the terminal one, which
            // closes the token stream.
            _ = try await manager.finish()
        } catch {
            failure = error.localizedDescription
        }
        // Not needed to end the token stream, which `finish()` closes on
        // success and on failure alike. It is here for the recognizer task: a
        // `finish()` that threw part way must not leave one running.
        await manager.cancel()
        await joinReader()
        // The terminal revision closes the transcript. Without it - the stream
        // failed, or the join timed out - the tokens held are still the best
        // text there is, and nothing will revise them now.
        publish(segments.flush(receivedSeconds: fedSeconds))
        if failure == nil, let streamFailure {
            failure = streamFailure
        }

        finished = true
        continuation.finish()
        if let failure {
            throw LiveSessionFailure(
                segments: segments.finals,
                message: "'\(catalogID)' could not finish the live stream: \(failure)")
        }
        return segments.finals
    }

    func cancel() async {
        // Both flags. `finish()` sets `finishing` and then suspends for the
        // length of a window decode; a `cancel()` landing in that gap would
        // close the event stream underneath it, so the flush window would reach
        // the returned array and never reach the wire. `GGMLLiveSession` guards
        // the same way for the same reason.
        guard !finished, !finishing else { return }
        finishing = true
        finished = true
        reader?.cancel()
        reader = nil
        await manager.cancel()
        continuation.finish()
    }

    // MARK: - Updates

    private func consume(_ updates: AsyncThrowingStream<SlidingWindowTokenUpdate, Error>) async {
        defer { readerFinished = true }
        do {
            for try await update in updates {
                publish(try segments.absorb(update, receivedSeconds: fedSeconds))
            }
        } catch {
            // `cancel()` ends the stream with a CancellationError, and so does
            // this reader's own task being canceled: neither is a failure.
            if error is CancellationError, finishing || Task.isCancelled { return }
            streamFailure = streamFailure ?? Self.describe(error)
            // Publish what was decoded before the failure now, rather than at
            // `finish()`, which may never come: the pump stops on the throw
            // from the next `feed`, and its caller may cancel instead.
            if !finished {
                publish(segments.flush(receivedSeconds: fedSeconds))
            }
        }
    }

    /// Hand the mapping's events to the wire, in order.
    ///
    /// What the events are belongs to `SlidingWindowSegments` rather than to
    /// this file, and deliberately: it is the whole mapping, it was wrong
    /// twice, and a decision made here is a decision no test can reach.
    private func publish(_ events: [LiveEvent]) {
        for event in events { continuation.yield(event) }
    }

    /// The token stream's errors are a bare enum with no description of their
    /// own, which `localizedDescription` turns into an opaque "error 1".
    private static func describe(_ error: Error) -> String {
        if let error = error as? SlidingWindowTokenStreamError {
            return "the token stream ended: \(error)"
        }
        return error.localizedDescription
    }

    /// Waits for the update reader, but not forever.
    ///
    /// Polled rather than raced in a task group, for the reason the Apple
    /// session records: a task group waits for every child before returning, so
    /// racing the reader against a sleep still hangs if the reader ignores
    /// cancellation - which is the failure being defended against.
    ///
    /// A timeout here is recorded as a failure rather than swallowed. It means
    /// the last window or two never reached the transcript, and a silent
    /// version of this would look exactly like a slow shutdown.
    private func joinReader() async {
        guard let reader else { return }
        self.reader = nil
        let deadline = ContinuousClock().now.advanced(by: .seconds(5))
        while !readerFinished {
            // Cancellation first. Once this task is canceled `Task.sleep`
            // throws instantly and `try?` swallows it, so without this the loop
            // stops sleeping and spins a core for the rest of the deadline.
            if Task.isCancelled {
                reader.cancel()
                return
            }
            if ContinuousClock().now >= deadline {
                reader.cancel()
                failure = failure ?? "the transcription updates did not end within 5 s"
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
