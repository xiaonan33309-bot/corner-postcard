// What one image model costs in memory: loads it, draws one blank picture and prints the footprint iOS would count
// against the app. An iPhone closes an app that goes over its limit (about half of the RAM), so run this before
// publishing a large model.
//   swiftc -O measure_model.swift -o measure && ./measure Model.mlmodelc|Model.mlpackage cpu|gpu|all [draws] [function]
// A .mlpackage is compiled in this process first, as the app does when it installs a downloaded model; draws
// (default 1) repeats the prediction, as the tiled one-step drawer does (an overview plus its tiles); function picks
// one function of a multifunction package (the default function otherwise).
import CoreML
import Foundation

func footprint() -> (now: Double, peak: Double) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return (Double(info.phys_footprint) / 1e9, Double(info.ledger_phys_footprint_peak) / 1e9)
}

func report(_ step: String, since start: Date) {
    let memory = footprint()
    print(String(format: "MEASURE %@ %@: now %.2f GB, peak %.2f GB, %.1f s", CommandLine.arguments[2], step,
                 memory.now, memory.peak, Date().timeIntervalSince(start)))
    fflush(stdout)
}

let configuration = MLModelConfiguration()
configuration.computeUnits = ["cpu": .cpuOnly, "gpu": .cpuAndGPU][CommandLine.arguments[2]] ?? .all
if CommandLine.arguments.count > 4 { configuration.functionName = CommandLine.arguments[4] }
var start = Date()
var url = URL(fileURLWithPath: CommandLine.arguments[1])
if url.pathExtension == "mlpackage" {
    url = try MLModel.compileModel(at: url)
    report("compile", since: start)
    start = Date()
}
let model = try MLModel(contentsOf: url, configuration: configuration)
report("load", since: start)
let (name, input) = model.modelDescription.inputDescriptionsByName.first!
let size = input.imageConstraint!
var buffer: CVPixelBuffer?
CVPixelBufferCreate(nil, size.pixelsWide, size.pixelsHigh, kCVPixelFormatType_32BGRA,
                    [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
let draws = CommandLine.arguments.count > 3 ? Int(CommandLine.arguments[3]) ?? 1 : 1
for _ in 0..<draws {
    start = Date()
    try autoreleasepool {
        _ = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [name: MLFeatureValue(pixelBuffer: buffer!)]))
    }
    report("draw", since: start)
}
