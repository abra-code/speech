// FluidDownloadEndpoint.swift - where FluidAudio's downloader fetches from.
//
// FluidAudio has a downloader of its own, which takes its address from the
// environment (`REGISTRY_URL`, then `MODEL_REGISTRY_URL`): any address, plain
// http to any host included. speech downloads from one fixed address
// (`HuggingFace.endpoint`), and no environment variable moves it, so FluidAudio
// is told that address before it can download anything: an address set from
// code comes before its variables.

import Foundation
import FluidAudio
import SpeechCore

enum FluidDownloadEndpoint {
    /// Applied once in a process, the first time a `fluid` engine is built: no
    /// FluidAudio download can start before that.
    static let applied: Void = {
        ModelRegistry.baseURL = registryBase
    }()

    /// What FluidAudio is given as its registry: speech's address, without a
    /// trailing slash (FluidAudio appends paths that begin with one).
    static var registryBase: String {
        var base = HuggingFace.endpoint.absoluteString
        while base.hasSuffix("/") {
            base.removeLast()
        }
        return base
    }
}
