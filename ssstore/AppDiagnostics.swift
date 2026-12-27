import Foundation
import MetricKit
import UpdateCore

struct OperationTrace {
    private let started = ProcessInfo.processInfo.systemUptime
    private let prefix: String

    init(_ name: String) {
        prefix = "[operation] [\(UUID().uuidString.prefix(8))] \(name)"
        LogManager.shared.write("[info] \(prefix) start")
    }

    func finish(_ outcome: String = "finished", error: Error? = nil) {
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        let detail = error.map { " domain=\(($0 as NSError).domain) code=\(($0 as NSError).code)" } ?? ""
        let level = error == nil ? "info" : "error"
        LogManager.shared.write("[\(level)] \(prefix) \(outcome) elapsedMs=\(elapsed)\(detail)")
    }
}

final class AppDiagnostics: NSObject, MXMetricManagerSubscriber {
    static let shared = AppDiagnostics()

    func start() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        LogManager.shared.write("[info] [session] launch version=\(version) build=\(build) os=\(ProcessInfo.processInfo.operatingSystemVersionString)")
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let date = payload.timeStampEnd.ISO8601Format()
            for crash in payload.crashDiagnostics ?? [] {
                let signal = crash.signal?.stringValue ?? "unknown"
                let type = crash.exceptionType?.stringValue ?? "unknown"
                LogManager.shared.write("[error] [metrics] crash version=\(crash.applicationVersion) end=\(date) signal=\(signal) exception=\(type) \(frames(crash.callStackTree))")
            }
            for hang in payload.hangDiagnostics ?? [] {
                let ms = Int(hang.hangDuration.converted(to: .milliseconds).value)
                LogManager.shared.write("[warning] [metrics] hang version=\(hang.applicationVersion) end=\(date) durationMs=\(ms) \(frames(hang.callStackTree))")
            }
        }
    }

    // Retain image UUIDs and offsets for symbolication, never a raw payload or exception text.
    private func frames(_ tree: MXCallStackTree) -> String {
        guard let root = try? JSONSerialization.jsonObject(with: tree.jsonRepresentation()) as? [String: Any],
              let stacks = root["callStacks"] as? [[String: Any]] else { return "frames=unavailable" }
        var frames: [String] = []
        func collect(_ nodes: [[String: Any]], depth: Int) {
            guard depth < 100 else { return }
            for node in nodes {
                guard frames.count < 16 else { return }
                if node["binaryName"] as? String == "ssstore",
                   let id = node["binaryUUID"] as? String, let uuid = UUID(uuidString: id),
                   let offset = node["offsetIntoBinaryTextSegment"] as? NSNumber {
                    frames.append("\(uuid.uuidString)+\(offset)")
                }
                if let children = node["subFrames"] as? [[String: Any]] { collect(children, depth: depth + 1) }
            }
        }
        let attributed = stacks.filter { $0["threadAttributed"] as? Bool == true }
        for stack in attributed.isEmpty ? stacks : attributed {
            collect(stack["callStackRootFrames"] as? [[String: Any]] ?? [], depth: 0)
        }
        return "appFrames=" + (frames.isEmpty ? "none" : frames.joined(separator: ","))
    }
}
