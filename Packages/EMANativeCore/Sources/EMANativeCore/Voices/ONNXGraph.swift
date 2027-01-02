// SPDX-License-Identifier: Apache-2.0
import Foundation
import CEMACore

/// A tensor owned by ONNX Runtime. Outputs of one graph can be fed to the next without copying them through Swift.
final class ONNXTensor: @unchecked Sendable {
    let pointer: OpaquePointer
    fileprivate init(adopting pointer: OpaquePointer) { self.pointer = pointer }
    deinit { ema_ort_tensor_release(pointer) }

    convenience init(_ values: [Float], shape: [Int]) throws { try self.init(type: Int32(EMA_ONNX_FLOAT), values, shape) }
    convenience init(_ values: [Int64], shape: [Int]) throws { try self.init(type: Int32(EMA_ONNX_INT64), values, shape) }

    private convenience init<T>(type: Int32, _ values: [T], _ shape: [Int]) throws {
        guard !shape.isEmpty, values.count == shape.reduce(1, *), !values.isEmpty else { throw EMAError.invalidShape }
        var out: OpaquePointer?
        var error = [CChar](repeating: 0, count: 512)
        let dims = shape.map(Int64.init)
        let status = values.withUnsafeBytes { ema_onnx_tensor_create(type, $0.baseAddress, dims, dims.count, &out, &error, error.count) }
        guard status == 0, let out else { throw EMAError.runtime(String(cString: error)) }
        self.init(adopting: out)
    }

    var shape: [Int] {
        var type: Int32 = 0, rank = 0, count = 0
        var dims = [Int64](repeating: 0, count: Int(EMA_ONNX_MAX_RANK))
        guard ema_onnx_tensor_info(pointer, &type, &dims, &rank, &count) == 0 else { return [] }
        return dims[0..<rank].map(Int.init)
    }

    /// Copies the elements out; throws unless the tensor is float32 and has exactly `count` elements.
    func floats(count expected: Int) throws -> [Float] {
        var type: Int32 = 0, rank = 0, count = 0
        var dims = [Int64](repeating: 0, count: Int(EMA_ONNX_MAX_RANK))
        guard ema_onnx_tensor_info(pointer, &type, &dims, &rank, &count) == 0, type == Int32(EMA_ONNX_FLOAT), count == expected,
              let data = ema_onnx_tensor_data(pointer) else { throw EMAError.invalidShape }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count))
    }
}

/// One loaded ONNX graph with named inputs and outputs.
final class ONNXGraph: @unchecked Sendable {
    private let session: OpaquePointer
    private let returnsMemory: Bool

    /// `extraOutput` names a value inside the graph that is wanted although the file does not list it as an output.
    init(_ url: URL, configuration: EMASynthesizer.Configuration, extraOutput: String? = nil) throws {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw EMAError.modelMissing(url.lastPathComponent) }
        var config = configuration.ort
        var error = [CChar](repeating: 0, count: 512)
        var out: OpaquePointer?
        guard ema_onnx_create(url.path, extraOutput, &config, &out, &error, error.count) == 0, let out else { throw EMAError.runtime(String(cString: error)) }
        session = out
        returnsMemory = configuration.returnsMemory
    }
    deinit { ema_onnx_destroy(session) }

    /// `again` = the same graph runs once more in this chunk, so it may keep its working memory.
    func run(_ inputs: [(String, ONNXTensor)], outputs: [String], with run: ONNXRun, again: Bool = false) throws -> [ONNXTensor] {
        if run.cancellation.isCancelled { throw EMAError.cancelled }
        if returnsMemory { ema_ort_run_shrink(run.handle, again ? 0 : 1) }
        var error = [CChar](repeating: 0, count: 512)
        var produced = [OpaquePointer?](repeating: nil, count: outputs.count)
        let inputNames = inputs.map { strdup($0.0) }, outputNames = outputs.map { strdup($0) }
        defer { (inputNames + outputNames).forEach { free($0) } }
        let names = inputNames.map { UnsafePointer<CChar>($0) }, wanted = outputNames.map { UnsafePointer<CChar>($0) }
        let values = inputs.map { Optional($0.1.pointer) }
        let status = withExtendedLifetime(inputs) {
            ema_onnx_run(session, run.handle, names, values, inputs.count, wanted, outputs.count, &produced, &error, error.count)
        }
        if status != 0 {
            if status == Int32(EMA_ORT_CANCELLED) || run.cancellation.isCancelled { throw EMAError.cancelled }
            throw EMAError.runtime(String(cString: error))
        }
        return produced.map { ONNXTensor(adopting: $0!) }
    }
}

/// Ties one cancellation token to every graph run of a request.
final class ONNXRun {
    let handle: OpaquePointer
    let cancellation: EMACancellation
    init(_ cancellation: EMACancellation) throws {
        guard let handle = ema_onnx_run_create() else { throw EMAError.runtime("run options") }
        self.handle = handle; self.cancellation = cancellation
        cancellation.attach(handle)
    }
    deinit { cancellation.detach(); ema_ort_run_release(handle) }
}
