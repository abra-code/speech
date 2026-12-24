// FluidDownloadEndpointTests.swift - no environment variable moves a download.

import Foundation
import Testing
import FluidAudio
import SpeechCore
@testable import SpeechFluid

@Suite struct FluidDownloadEndpointTests {
    @Test func theAddressIsFixed() {
        #expect(HuggingFace.endpoint.absoluteString == "https://huggingface.co")
        #expect(FluidDownloadEndpoint.registryBase == "https://huggingface.co")
        #expect(HuggingFace.treeURL(repo: "org/name").absoluteString == "https://huggingface.co/api/models/org/name/tree/main")
        #expect(HuggingFace.resolveURL(repo: "org/name", file: "model.bin").absoluteString == "https://huggingface.co/org/name/resolve/main/model.bin")
    }

    @Test func eachAddressVariableThatIsSetIsNamedOnce() {
        #expect(HuggingFace.ignoredEndpointNotices(in: [:]).isEmpty)
        #expect(HuggingFace.ignoredEndpointNotices(in: ["HF_ENDPOINT": "", "HF_TOKEN": "x"]).isEmpty)
        let notices = HuggingFace.ignoredEndpointNotices(in: [
            "HF_ENDPOINT": "https://mirror.example",
            "REGISTRY_URL": "http://mirror.example",
            "MODEL_REGISTRY_URL": "http://other.example",
        ])
        #expect(notices == [
            "HF_ENDPOINT is set and not used: models are downloaded from https://huggingface.co only",
            "REGISTRY_URL is set and not used: models are downloaded from https://huggingface.co only",
            "MODEL_REGISTRY_URL is set and not used: models are downloaded from https://huggingface.co only",
        ])
    }

    /// With every address variable set, speech's own address stays where it is,
    /// and building a `fluid` engine moves FluidAudio's to it. In a process of
    /// its own: the environment is the process's, the setting is made once in a
    /// process, and another test here may already have built an engine. The
    /// first check shows that FluidAudio, left alone, would follow its variable.
    @Test func noVariableMovesADownload() async {
        await #expect(processExitsWith: .success) {
            setenv("HF_ENDPOINT", "https://mirror.example", 1)
            setenv("REGISTRY_URL", "http://mirror.example", 1)
            setenv("MODEL_REGISTRY_URL", "http://other.example", 1)
            try #require(ModelRegistry.baseURL == "http://mirror.example")
            try #require(HuggingFace.endpoint.host == "huggingface.co")
            try #require(HuggingFace.resolveURL(repo: "org/name", file: "model.bin").host == "huggingface.co")
            let spec = try EngineSpec.parse(
                catalogID: "fluid.silero-vad",
                modelsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
            _ = try FluidEngineFactory.make(spec)
            try #require(ModelRegistry.baseURL == "https://huggingface.co")
        }
    }

    /// Started with standard error closed (`2>&-`), speech goes on without the
    /// notice. In a process of its own: it closes the process's standard error.
    @Test func aClosedStandardErrorDoesNotStopSpeech() async {
        await #expect(processExitsWith: .success) {
            setenv("HF_ENDPOINT", "https://mirror.example", 1)
            close(STDERR_FILENO)
            _ = HuggingFace.ignoredEndpointsNoted
        }
    }
}
