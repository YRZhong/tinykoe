import Foundation
import Testing
@testable import TinyKoeKit

@Suite struct WAVTests {
    @Test func header() {
        let pcm = Data(repeating: 7, count: 3_200)
        let wav = WAV.encode(pcm: pcm, sampleRate: 16_000)
        #expect(wav.count == 44 + pcm.count)
        #expect(String(decoding: wav[0..<4], as: UTF8.self) == "RIFF")
        #expect(String(decoding: wav[8..<16], as: UTF8.self) == "WAVEfmt ")
        #expect(String(decoding: wav[36..<40], as: UTF8.self) == "data")
        func u32(_ at: Int) -> UInt32 { wav[at..<at + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        #expect(u32(4) == UInt32(36 + pcm.count))
        #expect(u32(24) == 16_000)
        #expect(u32(28) == 32_000)
        #expect(u32(40) == UInt32(pcm.count))
        #expect(wav.suffix(pcm.count) == pcm)
    }
}

@Suite struct DoubaoPlanTests {
    @Test func detectsPlanFromKey() {
        #expect(DoubaoPlan.detect(apiKey: "ark-abc") == .agentPlan)
        #expect(DoubaoPlan.detect(apiKey: "  ARK-abc\n") == .agentPlan)
        #expect(DoubaoPlan.detect(apiKey: "0f3c-uuid") == .payAsYouGo)
        #expect(DoubaoPlan.detect(apiKey: "") == .payAsYouGo)
    }
}

@Suite struct OpenAISharedTests {
    @Test func promptEndsWithTextNearestTheCursor() {
        let context = CaptureContext(texts: ["newest", "older"])
        #expect(OpenAIShared.prompt(from: context) == "older\nnewest")
        #expect(OpenAIShared.prompt(from: CaptureContext(texts: ["  "])) == nil)
    }

    @Test func keywordsDropCharactersTheAPIRejects() {
        let context = CaptureContext(hotwords: ["<Tiny>Koe", "Spar\r\nkle", "  ", " appcast "])
        #expect(OpenAIShared.keywords(from: context) == ["TinyKoe", "Sparkle", "appcast"])
    }

    @Test func errorMessages() {
        #expect(OpenAIShared.errorMessage(status: 401, body: nil) == "Invalid API key (HTTP 401)")
        let body = Data(#"{"error":{"message":"Bad audio"}}"#.utf8)
        #expect(OpenAIShared.errorMessage(status: 400, body: body) == "Bad audio (HTTP 400)")
        #expect(OpenAIShared.errorMessage(status: 500, body: nil) == "Server error (HTTP 500)")
    }
}

@Suite struct GeminiTests {
    @Test func vocabularyIsTrimmedAndCapped() {
        let words = [" TinyKoe ", "", "Sparkle"] + (0..<1_200).map { "w\($0)" }
        let vocabulary = GeminiShared.vocabulary(from: CaptureContext(hotwords: words))
        #expect(vocabulary.count == 1_000)
        #expect(vocabulary.prefix(2) == ["TinyKoe", "Sparkle"])
    }

    @Test func badKeyComesWrappedInAnArray() {
        // What generativelanguage.googleapis.com answers for a bad key.
        let body = Data(#"""
        [{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT",
          "details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"API_KEY_INVALID"}]}}]
        """#.utf8)
        #expect(GeminiShared.errorMessage(status: 400, body: body) == "Invalid API key (HTTP 400)")
    }

    @Test func otherErrorsKeepTheServerMessage() {
        let body = Data(#"{"error":{"message":"Unable to process input","code":"invalid_request"}}"#.utf8)
        #expect(GeminiShared.errorMessage(status: 400, body: body) == "Unable to process input (HTTP 400)")
        #expect(GeminiShared.errorMessage(status: 429, body: nil) == "Rate limited or quota exhausted (HTTP 429)")
    }

    @Test func transcriptJoinsModelOutputText() {
        let body = Data(#"""
        {"status":"completed","steps":[{"type":"model_output","content":[
          {"type":"text","text":"Ship the TinyKoe landing page.","annotations":[]}]}]}
        """#.utf8)
        #expect(GeminiTranscribeProvider.transcript(from: body) == "Ship the TinyKoe landing page.")
    }

    @Test func noSpeechIsAnEmptyTranscript() {
        // A silent clip completes with no steps.
        let body = Data(#"{"status":"completed","usage":{"total_tokens":3}}"#.utf8)
        #expect(GeminiTranscribeProvider.transcript(from: body) == "")
    }

    @Test func unfinishedInteractionIsNotATranscript() {
        let body = Data(#"{"status":"in_progress"}"#.utf8)
        #expect(GeminiTranscribeProvider.transcript(from: body) == nil)
        #expect(GeminiTranscribeProvider.transcript(from: Data("nope".utf8)) == nil)
    }
}
