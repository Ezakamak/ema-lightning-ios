// SPDX-License-Identifier: Apache-2.0
import Foundation
import CoreML

/// On-device diagnostic: which compute unit Core ML plans to run each operation of the three Enpe networks on (`MLComputePlan`, iOS 17.4+).
/// This is the evidence for "is the Neural Engine actually used": the plan lists, per network, how many operations were assigned to the
/// Neural Engine, GPU and CPU, and how many of the CPU/GPU ones the Neural Engine would also have supported. It describes the *plan* Core ML
/// makes for this device; it is not a timing and does not prove what ran at the moment of a render. Contains no user text.
extension EnpeCoreMLEngine {
    /// One line per (network, size) with the operation counts, plus a header. Throws when the plan API is unavailable or a model cannot be read.
    func computePlanReport(requested units: ComputeChoice = .all) async throws -> [String] {
        guard #available(iOS 18.0, macOS 15.0, *) else { throw Failure(message: "Hesaplama planı iOS 18 gerektirir.") }
        var lines = ["Hesaplama planı · istenen birim: \(units.title) · sistem \(EnpeSystem.osBuild)"]
        let targets: [(String, [Int])] = [("encoder", [Self.tokenBuckets.first!, Self.tokenBuckets.last!]),
                                           ("decoder", [Self.frameBuckets.first!, Self.frameBuckets.last!]),
                                           ("vocos", [Self.frameBuckets.first!, Self.frameBuckets.last!])]
        for (kind, buckets) in targets {
            let compiled = try await compiledURL(for: modelsDirectory.appendingPathComponent("\(kind).mlpackage"), kind: kind)
            for bucket in buckets {
                lines.append(try await Self.planLine(kind: kind, bucket: bucket, compiled: compiled, units: units.units))
            }
        }
        lines.append("Not: bu, Core ML'in bu cihaz için yaptığı plandır; Neural Engine'in gerçek çalışma süresini Instruments (Core ML / Neural Engine şablonu) gösterir.")
        return lines
    }

    private static func isNeuralEngine(_ device: MLComputeDevice) -> Bool {
        if case .neuralEngine = device { return true } else { return false }
    }

    @available(iOS 18.0, macOS 15.0, *)
    private static func planLine(kind: String, bucket: Int, compiled: URL, units: MLComputeUnits) async throws -> String {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = units
        // No functionName here: MLComputePlan describes every function of the program (selected below by name), and Core ML rejects
        // `functionName` for plan loading on engines that profile through the non-ML-Program path.
        let plan = try await MLComputePlan.load(contentsOf: compiled, configuration: configuration)
        guard case .program(let program) = plan.modelStructure, let function = program.functions["b\(bucket)"] ?? program.functions.values.first else {
            return "\(kind) b\(bucket): model yapısı program değil"
        }
        var neural = 0, gpu = 0, cpu = 0, unknown = 0, movable = 0
        var neuralCost = 0.0, totalCost = 0.0
        for operation in function.block.operations where operation.operatorName != "const" {
            let usage = plan.deviceUsage(for: operation)
            let cost = plan.estimatedCost(of: operation)?.weight ?? 0
            totalCost += cost
            switch usage?.preferred {
            case .some(.neuralEngine): neural += 1; neuralCost += cost
            case .some(.gpu): gpu += 1
            case .some(.cpu): cpu += 1
            default: unknown += 1
            }
            if let usage, !Self.isNeuralEngine(usage.preferred), usage.supported.contains(where: Self.isNeuralEngine) { movable += 1 }
        }
        let total = max(1, neural + gpu + cpu + unknown)
        let share = totalCost > 0 ? String(format: " · tahmini maliyetin %%%.0f'i Neural Engine'de", 100 * neuralCost / totalCost) : ""
        return "\(kind) b\(bucket): \(total) işlem · Neural Engine \(neural) (%\(100 * neural / total)) · GPU \(gpu) · CPU \(cpu) · belirsiz \(unknown) · NE destekli ama başka birimde \(movable)\(share)"
    }
}
