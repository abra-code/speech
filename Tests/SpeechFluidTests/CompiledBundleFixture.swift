// CompiledBundleFixture.swift - a fake compiled CoreML bundle that FluidAudio's
// own completeness checks accept.
//
// Since FluidAudio 0.18.1 (#1150), `AsrModels.modelsExist` and
// `CtcModels.modelsExist` validate each `.mlmodelc` the way the loader needs it:
// `coremldata.bin`, a `model.mil` that ends with the brace closing its program,
// and every file that program names through `@model_path/`, non-empty. An
// empty directory, or one holding only `coremldata.bin`, no longer counts. The
// tests that drive those checks build their bundles here so the shape is
// written once. Filesystem shape only: nothing is compiled or loaded.

import Foundation

enum CompiledBundleFixture {
    /// A minimal program in the shape Core ML compiles, with one constant read
    /// from `weights/weight.bin`.
    static let program = """
        program(1.0)
        {
            func main<ios17>(tensor<fp16, [1]> x) {
                tensor<fp16, [1]> w = const()[name = string("w"), val = tensor<fp16, [1]>(BLOBFILE(\
        path = string("@model_path/weights/weight.bin"), offset = uint64(64)))];
            } -> (w);
        }

        """

    /// Writes `coremldata.bin`, `model.mil` and `weights/weight.bin` into
    /// `bundle`, creating it.
    static func writeComplete(at bundle: URL) throws {
        let weights = bundle.appendingPathComponent("weights")
        try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 16).write(to: bundle.appendingPathComponent("coremldata.bin"))
        try Data(program.utf8).write(to: bundle.appendingPathComponent("model.mil"))
        try Data(repeating: 0x57, count: 16).write(to: weights.appendingPathComponent("weight.bin"))
    }
}
