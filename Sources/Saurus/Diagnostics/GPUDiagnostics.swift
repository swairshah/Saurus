import IOKit
import Metal
import SwiftUI

struct Utilization: Equatable {
  private(set) var value: Double?
  private(set) var count = 0
  private(set) var sum: Double = 0
  private(set) var maximum: Double?
  var mean: Double? { count == 0 ? nil : sum / Double(count) }
  mutating func record(_ n: Double?) {
    guard let n, n.isFinite, (0...100).contains(n) else {
      value = nil
      return
    }
    count += 1
    sum += n
    value = n
    maximum = max(n, maximum ?? 0)
  }
  static func read() -> [String: Double] {
    var iterator: io_iterator_t = 0
    guard
      IOServiceGetMatchingServices(
        kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
    else { return [:] }
    defer { IOObjectRelease(iterator) }
    var result = [String: Double]()
    while true {
      let entry = IOIteratorNext(iterator)
      if entry == 0 { break }
      defer { IOObjectRelease(entry) }
      guard
        let data = IORegistryEntryCreateCFProperty(
          entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
          as? [String: Any]
      else { continue }
      for key in ["Device", "Renderer", "Tiler"] {
        if let value = data[key + " Utilization %"] as? NSNumber {
          result[key] = max(value.doubleValue, result[key] ?? 0)
        }
      }
    }
    return result
  }
}

struct GPUDiagnostics: View {
  @State private var samples = [String: Utilization]()
  @State private var memory: UInt64 = 0
  private let device = MTLCreateSystemDefaultDevice()
  func percent(_ x: Double?) -> String { x.map { String(format: "%.1f%%", $0) } ?? "–" }
  var body: some View {
    Form {
      Section {
        Grid(alignment: .trailing, horizontalSpacing: 30, verticalSpacing: 14) {
          GridRow {
            Text(device?.name ?? "GPU").gridColumnAlignment(.leading)
            Text("Now")
            Text("Mean")
            Text("Peak")
          }.foregroundStyle(.secondary)
          ForEach(["Renderer", "Tiler", "Device"], id: \.self) { name in
            let v = samples[name] ?? Utilization()
            GridRow {
              Text(name == "Device" ? "Total" : name)
              Text(percent(v.value))
              Text(percent(v.mean))
              Text(percent(v.maximum))
            }.monospacedDigit()
          }
        }.padding(6)
      } header: {
        Text("Usage")
      } footer: {
        Text("Device-wide samples are collected once per second while this panel is open.")
      }
      Section("Saurus") {
        LabeledContent(
          "Metal memory allocated",
          value: ByteCountFormatter.string(fromByteCount: Int64(memory), countStyle: .memory))
      }
    }.formStyle(.grouped).task {
      while !Task.isCancelled {
        let reading = await Task.detached(priority: .utility) { Utilization.read() }.value
        for key in ["Renderer", "Tiler", "Device"] {
          samples[key, default: Utilization()].record(reading[key])
        }
        memory = UInt64(device?.currentAllocatedSize ?? 0)
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }
}
