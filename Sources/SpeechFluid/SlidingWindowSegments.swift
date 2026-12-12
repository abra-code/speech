// SlidingWindowSegments.swift - the state machine that turns FluidAudio's
// sliding-window token revisions into segments.
//
// Extracted from `ParakeetLiveSession` for the reason the ggml path learned the
// hard way: the session is an actor that cannot be built without four compiled
// CoreML models, so nothing inside it could be tested, and the review that
// followed found three separate mapping defects sitting in exactly the part no
// test could reach. A plain struct, no isolation, and an initializer any test
// can call.
//
// **What the library sends changed under this file, and the old mapping
// doubled words because of it.** Through FluidAudio 0.17.7 every window's
// update carried only new, deduplicated text that was never revised, so each
// update became one final. Since then a window may re-spell the previous
// window's last word (FluidAudio #1097, #1128, #1195), and that edit reaches
// only the update's `confirmedTranscript`, never its `text`. Appending `text`
// published both spellings: "a courageous. courageous act", six times in one
// 20-row LibriSpeech run, which moved the row's live WER from 5.28% to 5.65%.
//
// So this file now reads the library's token-revision stream instead, which is
// built for exactly this. Each revision says how many tokens the consumer held,
// how many of those it keeps, which tokens follow, and how many leading tokens
// are now irrevocable - a count that never shrinks. For this model the
// irrevocable count is "everything but the last word", which is precisely the
// word a seam can re-spell.
//
// That splits the transcript the way `FluidStreamingSegments` already expects
// it: the irrevocable prefix is a transcript that only ever grows, and the last
// word is the volatile suffix. The cut itself - sentences, or the 15-second
// backstop - is therefore the same rule every other streaming row uses, and the
// row now publishes partials: the sentence in progress plus the word that may
// still change, refreshed once per window.
//
// The text is a join of the token pieces, the same rule the library's own
// `convertTokensToText` applies: `<unk>` dropped, the word-boundary marker
// already turned into a space by the library, leading whitespace removed. It is
// not the vocabulary-rescored display text, and does not need to be - live
// vocabulary is refused for this row before a session is made.

import FluidAudio
import Foundation
import SpeechCore

struct SlidingWindowSegments {
    /// Every decoder token the revisions count, `<unk>` included: the counts in
    /// a revision index this list, so filtering it would misplace every edit.
    private var tokens: [TokenTiming] = []
    /// Leading tokens that are irrevocable.
    private var stable = 0
    /// The last revision applied, to check that the next one follows it.
    private var lineage: (job: UUID, ordinal: Int)?
    /// The terminal revision arrived, or `flush` stood in for it.
    private(set) var isTerminal = false

    private var mapping: FluidStreamingSegments

    /// The segments that went out, with the spans the mapping corrected.
    var finals: [Segment] { mapping.finals }

    init(language: String? = nil, wantWords: Bool = true, maxUtteranceSeconds: Double = 15) {
        self.mapping = FluidStreamingSegments(
            language: language, wantWords: wantWords, maxUtteranceSeconds: maxUtteranceSeconds)
    }

    /// Apply one revision and return what to publish.
    ///
    /// Throws when the revision does not follow the one before it. The library
    /// checks the same lineage before it sends anything, so this is a contract
    /// check rather than an expected path - but applying a revision to the
    /// wrong token count would splice text at the wrong place with no sign
    /// that anything went wrong, and a stopped session says so.
    ///
    /// - Parameter receivedSeconds: audio handed to the manager so far, which
    ///   is what a partial claims to end at.
    mutating func absorb(
        _ update: SlidingWindowTokenUpdate, receivedSeconds: Double
    ) throws -> [LiveEvent] {
        let revision = update.revision
        guard !isTerminal else {
            throw SpeechError.runtime("a token revision arrived after the last one")
        }
        if let lineage {
            guard revision.jobID == lineage.job, revision.ordinal == lineage.ordinal + 1 else {
                throw SpeechError.runtime(
                    "token revision \(revision.ordinal) does not follow \(lineage.ordinal)")
            }
        }
        guard revision.previousTokenCount == tokens.count,
            revision.retainedTokenCount >= stable,
            revision.retainedTokenCount <= tokens.count,
            revision.stableTokenCount >= stable,
            revision.stableTokenCount <= revision.retainedTokenCount + update.tokens.count
        else {
            throw SpeechError.runtime(
                "token revision \(revision.ordinal) does not fit the \(tokens.count) tokens held"
                + " (\(stable) irrevocable): previous \(revision.previousTokenCount),"
                + " kept \(revision.retainedTokenCount), irrevocable \(revision.stableTokenCount)")
        }
        lineage = (revision.jobID, revision.ordinal)

        tokens.removeSubrange(revision.retainedTokenCount...)
        tokens.append(contentsOf: update.tokens)
        stable = revision.stableTokenCount
        if revision.isTerminal {
            isTerminal = true
            stable = tokens.count
        }
        return publish(receivedSeconds: receivedSeconds)
    }

    /// Close the transcript when the terminal revision will not come - the
    /// stream failed, or the session is finishing without it.
    ///
    /// Every token held is published, the volatile last word included. Nothing
    /// will revise it any more, so it is the best text there is, and it is the
    /// same thing the terminal revision would have done. Idempotent.
    mutating func flush(receivedSeconds: Double) -> [LiveEvent] {
        guard !isTerminal else { return [] }
        isTerminal = true
        stable = tokens.count
        return publish(receivedSeconds: receivedSeconds)
    }

    private mutating func publish(receivedSeconds: Double) -> [LiveEvent] {
        let settled = Self.shown(tokens[..<stable])
        let words = buildWordTimings(from: settled).map {
            Word(text: $0.word, start: $0.startTime, end: $0.endTime)
        }
        var transcript = Self.text(settled)
        // Leading whitespace only: the first piece of a transcript carries the
        // word-boundary space, and removing more than that would make the
        // string shrink when a later token extends it - breaking the
        // append-only promise the mapping counts scalars against.
        if let first = transcript.firstIndex(where: { !$0.isWhitespace }) {
            transcript.removeSubrange(..<first)
        } else {
            transcript = ""
        }
        return mapping.absorb(
            transcript: transcript,
            words: words,
            tentative: isTerminal ? "" : Self.text(Self.shown(tokens[stable...])),
            receivedSeconds: receivedSeconds,
            isFinal: isTerminal)
    }

    /// The tokens that carry text: not `<unk>`, not empty.
    static func shown(_ tokens: ArraySlice<TokenTiming>) -> [TokenTiming] {
        tokens.filter { !$0.token.isEmpty && $0.token != ASRConstants.sentencePieceUnknownToken }
    }

    /// The pieces joined, with any word-boundary marker the library left in
    /// place turned into the space it stands for.
    static func text(_ tokens: [TokenTiming]) -> String {
        tokens.map(\.token).joined()
            .replacingOccurrences(of: ASRConstants.sentencePieceWordBoundary, with: " ")
    }
}
