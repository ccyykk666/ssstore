import SwiftUI
import UIKit
import Darwin

@MainActor
final class SheetTrace {
    static let shared = SheetTrace()
    private var phase = "starting"
    private var measurements = 0
    private var events: [[String: Any]] = []
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("probe.json")

    func mark(_ name: String, status: String = "running", detail: String = "") {
        events.append(["phase": phase, "measurements": measurements])
        phase = name; measurements = 0
        write(status: status, detail: detail)
    }

    func measured() {
        measurements += 1
        if measurements > 400 {
            write(status: "failed", detail: "Sheet measurements did not settle: " + Thread.callStackSymbols.prefix(100).joined(separator: "\n"))
            exit(72)
        }
    }

    private func write(status: String, detail: String) {
        let data = try! JSONSerialization.data(withJSONObject: ["status": status, "phase": phase,
            "measurements": measurements, "events": events, "detail": detail,
            "system": UIDevice.current.systemVersion], options: [.prettyPrinted, .sortedKeys])
        try! data.write(to: file, options: .atomic)
    }
}

@main
struct Probe: App {
    var body: some Scene { WindowGroup { ProbeView() } }
}

private final class Destination: NSObject {
    let name: String
    init(_ name: String) { self.name = name }
}

private struct ProbeView: View {
    @StateObject private var route = PagePath(Destination("设置"))
    @State private var presented = false
    @State private var visible = ""
    @State private var refreshing = false
    @State private var started = false

    var body: some View {
        RefreshControl(refreshing: refreshing, completed: true, disabled: false) {}
            .sheet(isPresented: $presented) {
                StoreStack(route: route) { page in
                    List {
                        if page.name == "应用详情" {
                            ProductDescription(text: String(repeating: "核心亮点：\n\n示例应用 🌍 SwiftUI ", count: 10))
                        }
                        ForEach(0..<20, id: \.self) { i in Text("\(page.name) \(i)") }
                    }
                    .navigationTitle(page.name)
                    .onAppear { visible = page.name }
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in SheetTrace.shared.measured() }
                }
                .presentationDetents([.medium, .large])
            }
            .onChange(of: presented) { _, show in if !show { visible = "" } }
            .onAppear {
                guard !started else { return }
                started = true
                Task { await exercise() }
            }
    }

    private func waitFor(_ target: String) async -> Bool {
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(100))
            if visible == target {
                try? await Task.sleep(for: .milliseconds(600))
                if visible == target { return true }
            }
        }
        SheetTrace.shared.mark("navigation", status: "failed", detail: "Expected \(target), saw \(visible)")
        return false
    }

    private func checkDescription() {
        let short = "短简介"
        let font = UIFont.preferredFont(forTextStyle: .body)
        precondition(ProductDescription.display(short, width: 280, font: font, expanded: false) == AttributedString(short))
        for sample in ["核心亮点：\n\n【九大名著，万千拼趣！】\n\n● 精心打造九大古典文学主题：", "A short description. ", "👨‍👩‍👧‍👦🇨🇳🌍"] {
            let full = String(repeating: sample, count: 60).trimmingCharacters(in: .whitespacesAndNewlines)
            for width in [CGFloat(180), CGFloat(320)] {
                let compact = ProductDescription.display(full, width: width, font: font, expanded: false)
                let visible = String(compact.characters).replacingOccurrences(of: "\u{2060}", with: "")
                let suffix = "…\u{00a0}更多"
                precondition(compact.runs.last?.link != nil && visible.hasSuffix(suffix))
                let prefix = String(visible.dropLast(suffix.count))
                precondition(!prefix.isEmpty && full.hasPrefix(prefix) && prefix.last?.isWhitespace == false)
                let expanded = ProductDescription.display(full, width: width, font: font, expanded: true)
                precondition(String(expanded.characters).hasPrefix(full) && expanded.runs.last?.link != nil)
            }
        }
    }

    private func exercise() async {
        let trace = SheetTrace.shared
        trace.mark("description")
        checkDescription()
        trace.mark("refresh")
        refreshing = true
        try? await Task.sleep(for: .milliseconds(500))
        refreshing = false
        try? await Task.sleep(for: .seconds(2))
        for _ in 0..<2 {
            trace.mark("settings")
            presented = true
            guard await waitFor("设置") else { return }
            for title in ["清单服务", "配对", "日志"] {
                trace.mark(title)
                route.path.append(Destination(title))
                guard await waitFor(title) else { return }
                route.pop()
                guard await waitFor("设置") else { return }
            }
            route.path.append(Destination("正在加载"))
            guard await waitFor("正在加载") else { return }
            route.replaceTop(with: Destination("应用详情"))
            guard await waitFor("应用详情") else { return }
            route.pop()
            guard await waitFor("设置") else { return }
            presented = false
            guard await waitFor("") else { return }
        }
        trace.mark("finished", status: "passed")
    }
}
