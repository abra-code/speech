// SlidingWindowSegmentsTests.swift - the sliding-window mapping, without a
// model.
//
// These exist because the first version of this mapping shipped with three
// defects and none of them was reachable by any test: the logic lived inside an
// actor that cannot be constructed without four compiled CoreML models. The
// token-revision types and `TokenTiming` are all publicly constructible, so the
// whole mapping can be driven from literals.
//
// What is pinned here is the mapping's contract with FluidAudio's revision
// stream: a revision keeps a prefix of the tokens held, appends new ones, and
// moves an irrevocable count that never shrinks. The first test is the defect
// that made this file change - a seam word published twice.
//
// Token strings are written the way the library hands them over: a piece that
// starts a word carries a leading space (the library has already turned the
// SentencePiece marker into one), and a continuation or a punctuation mark
// carries none.

import FluidAudio
import Foundation
import Testing

@testable import SpeechCore
@testable import SpeechFluid

@Suite("Sliding window segments")
struct SlidingWindowSegmentsTests {
    /// One revision stream, with the bookkeeping a real manager does.
    struct Stream {
        var segments: SlidingWindowSegments
        let job = UUID()
        var held = 0
        var ordinal = 0

        init(language: String? = nil, wantWords: Bool = true) {
            segments = SlidingWindowSegments(language: language, wantWords: wantWords)
        }

        /// Keep `retain` tokens (all of them by default), append `pieces`, and
        /// declare `stable` of the result irrevocable.
        mutating func send(
            retain: Int? = nil,
            _ pieces: [TokenTiming],
            stable: Int,
            terminal: Bool = false,
            received: Double = 60
        ) throws -> [LiveEvent] {
            let kept = retain ?? held
            let revision = SlidingWindowTokenRevision(
                jobID: job, ordinal: ordinal + 1, previousTokenCount: held,
                retainedTokenCount: kept, stableTokenCount: stable,
                window: 0..<1, center: 0..<1, isTerminal: terminal)
            let events = try segments.absorb(
                SlidingWindowTokenUpdate(tokens: pieces, revision: revision),
                receivedSeconds: received)
            ordinal += 1
            held = kept + pieces.count
            return events
        }
    }

    /// Pieces at one per 0.4 s from `start`, each 0.3 s long.
    static func pieces(_ texts: [String], from start: Double = 0) -> [TokenTiming] {
        texts.enumerated().map { index, text in
            let begin = start + Double(index) * 0.4
            return TokenTiming(
                token: text, tokenId: index, startTime: begin, endTime: begin + 0.3,
                confidence: 0.9)
        }
    }

    static func finals(_ events: [LiveEvent]) -> [Segment] {
        events.compactMap {
            guard case .final(let segment) = $0 else { return nil }
            return segment
        }
    }

    static func partials(_ events: [LiveEvent]) -> [Segment] {
        events.compactMap {
            guard case .partial(let segment) = $0 else { return nil }
            return segment
        }
    }

    static func transcript(_ segments: [Segment]) -> String {
        segments.map(\.text).joined(separator: " ")
    }

    @Test("a re-spelled seam word replaces the one it revises, never doubles")
    func seamWordIsReplaced() throws {
        // Measured on 2026-12-12: the text updates published "a courageous.
        // courageous act", because a window re-spelled the previous window's
        // last word and the edit was not in the update's text. In the revision
        // stream the same seam is a retained count that drops that word.
        var stream = Stream()
        _ = try stream.send(
            Self.pieces([" sometimes", " a", " cour", "ageous", "."]), stable: 2)
        let events = try stream.send(
            retain: 2,
            Self.pieces([" courageous", " act", "."], from: 1),
            stable: 5, terminal: true)
        let text = Self.transcript(stream.segments.finals)
        #expect(text == "sometimes a courageous act.")
        #expect(Self.partials(events).isEmpty)
    }

    @Test("a seam revision after a sentence cut keeps each final's words aligned")
    func seamAfterSentenceCut() throws {
        // The word cursor in `FluidStreamingSegments` advances when a sentence
        // closes; a later revision that retires the frontier word must not
        // leave it pointing at the old spelling.
        var stream = Stream()
        _ = try stream.send(
            Self.pieces([" Hello", " world", ".", " Sometimes", " a", " cour", "ageous", "."]),
            stable: 5)
        _ = try stream.send(
            retain: 5, Self.pieces([" courageous", " act", "."], from: 3), stable: 7)
        _ = try stream.send([], stable: 8, terminal: true)
        let finals = stream.segments.finals
        #expect(finals.map(\.text) == ["Hello world.", "Sometimes a courageous act."])
        #expect(finals.map { $0.words?.map(\.text) ?? [] } == [
            ["Hello", "world."], ["Sometimes", "a", "courageous", "act."],
        ])
    }

    @Test("the volatile last word shows in a partial and not in a final")
    func volatileWordIsPartialOnly() throws {
        var stream = Stream()
        let events = try stream.send(Self.pieces([" one", " two", " three"]), stable: 2)
        #expect(Self.finals(events).isEmpty)
        #expect(Self.partials(events).map(\.text) == ["one two three"])
    }

    @Test("a sentence closes from the irrevocable text while the last word waits")
    func sentenceClosesFromStableText() throws {
        var stream = Stream()
        let events = try stream.send(
            Self.pieces([" Hello", " world", ".", " Next", " thing"]), stable: 4)
        #expect(Self.finals(events).map(\.text) == ["Hello world."])
        #expect(Self.partials(events).map(\.text) == ["Next thing"])
    }

    @Test("the terminal revision publishes everything, the last word included")
    func terminalPublishesAll() throws {
        var stream = Stream()
        _ = try stream.send(Self.pieces([" one", " two", " three"]), stable: 2)
        let events = try stream.send([], stable: 3, terminal: true)
        #expect(Self.transcript(Self.finals(events)) == "one two three")
        #expect(Self.partials(events).isEmpty)
        #expect(stream.segments.isTerminal)
    }

    @Test("a flush without the terminal revision publishes what is held, once")
    func flushIsIdempotent() throws {
        var stream = Stream()
        _ = try stream.send(Self.pieces([" one", " two", " three"]), stable: 2)
        let first = stream.segments.flush(receivedSeconds: 60)
        #expect(Self.transcript(Self.finals(first)) == "one two three")
        #expect(stream.segments.flush(receivedSeconds: 60).isEmpty)
    }

    @Test("an <unk> token is counted for the revision but never shown")
    func unknownIsCountedNotShown() throws {
        var stream = Stream()
        _ = try stream.send(Self.pieces([" said", "<unk>", " hello", " there"]), stable: 3)
        // Three tokens are irrevocable, and the count includes the `<unk>`: a
        // revision keeping 3 must keep " hello", not drop it.
        _ = try stream.send(retain: 3, Self.pieces([" friend"], from: 2), stable: 4, terminal: true)
        #expect(Self.transcript(stream.segments.finals) == "said hello friend")
    }

    @Test("a revision that does not follow the tokens held is refused")
    func lineageIsChecked() throws {
        var wrongCount = Stream()
        _ = try wrongCount.send(Self.pieces([" one", " two"]), stable: 1)
        wrongCount.held = 5
        #expect(throws: SpeechError.self) {
            try wrongCount.send(Self.pieces([" three"]), stable: 2)
        }

        var belowStable = Stream()
        _ = try belowStable.send(Self.pieces([" one", " two", " three"]), stable: 2)
        #expect(throws: SpeechError.self) {
            try belowStable.send(retain: 1, Self.pieces([" x"]), stable: 2)
        }

        var shrinking = Stream()
        _ = try shrinking.send(Self.pieces([" one", " two", " three"]), stable: 2)
        #expect(throws: SpeechError.self) {
            try shrinking.send(Self.pieces([" four"]), stable: 1)
        }

        var skipped = Stream()
        _ = try skipped.send(Self.pieces([" one"]), stable: 0)
        skipped.ordinal += 1
        #expect(throws: SpeechError.self) {
            try skipped.send(Self.pieces([" two"]), stable: 1)
        }

        var afterEnd = Stream()
        _ = try afterEnd.send(Self.pieces([" one"]), stable: 1, terminal: true)
        #expect(throws: SpeechError.self) {
            try afterEnd.send(Self.pieces([" two"]), stable: 2)
        }
    }

    @Test("a final's span and words come from the token clock")
    func spanFromTokens() throws {
        var stream = Stream()
        _ = try stream.send(
            Self.pieces([" Hello", " world", "."], from: 2), stable: 3, terminal: true)
        let segment = try #require(stream.segments.finals.first)
        #expect(segment.start == 2)
        // "world." ends with the "." piece: 2 + 2 * 0.4 + 0.3.
        #expect(abs(segment.end - 3.1) < 1e-9)
        #expect(segment.words?.map(\.text) == ["Hello", "world."])
    }

    @Test("without word timestamps the span still comes from the tokens")
    func spanWithoutWords() throws {
        var stream = Stream(wantWords: false)
        _ = try stream.send(Self.pieces([" Hello", " world"], from: 4), stable: 2, terminal: true)
        let segment = try #require(stream.segments.finals.first)
        #expect(segment.start == 4)
        #expect(segment.words == nil)
    }

    @Test("the language tag is stamped as a primary subtag")
    func languageSubtag() throws {
        var stream = Stream(language: "pl-PL")
        _ = try stream.send(Self.pieces([" dobry", " wieczor"]), stable: 2, terminal: true)
        #expect(stream.segments.finals.map(\.language) == ["pl"])
    }

    @Test("a revision that only retires tokens is applied, not ignored")
    func retireOnlyRevision() throws {
        var stream = Stream()
        _ = try stream.send(Self.pieces([" one", " two", " tree"]), stable: 2)
        let events = try stream.send(retain: 2, [], stable: 2)
        #expect(Self.partials(events).map(\.text) == ["one two"])
        _ = try stream.send(Self.pieces([" three"], from: 1), stable: 3, terminal: true)
        #expect(Self.transcript(stream.segments.finals) == "one two three")
    }
}
