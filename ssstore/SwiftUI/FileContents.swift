import SwiftUI
import Combine
import UpdateCore
import QuickLook
import UniformTypeIdentifiers

@MainActor
final class NativeFileContents: NativePage {
    let file: URL
    init(model: AppModel, file: URL, name: String) {
        self.file = file
        super.init(model, title: name)
    }
}

struct FileScreen: View {
    @ObservedObject var page: NativeFileContents
    @State private var content: FileContentPreview?
    @State private var error: String?
    @State private var hex = false
    @State private var preview: URL?
    private var text: String { (hex ? content?.hex : content?.text) ?? "" }

    var body: some View {
        VStack(alignment: .leading) {
            if let content {
                Picker("格式", selection: $hex) {
                    if content.text != nil { Text("文本").tag(false) }
                    Text("十六进制").tag(true)
                }.pickerStyle(.segmented)
                let shown = hex ? min(content.bytesShown, 16384) : content.bytesShown
                let size = ByteCountFormatter.string(fromByteCount: Int64(shown), countStyle: .file)
                Text(content.totalBytes > shown ? "预览前 " + size : size).font(.footnote).foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: text).font(.system(.footnote, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.id(hex)
            } else if let error {
                ContentUnavailableView(error, systemImage: "doc.badge.ellipsis")
            } else { ProgressView("正在读取文件") }
        }
        .padding(.horizontal)
        .quickLookPreview($preview)
        .toolbar {
            Menu {
                if let value = content?.structured {
                    Button(content?.truncated == true ? "查看键值（部分）" : "查看键值", systemImage: "list.bullet.indent") {
                        page.push(NativeValues(page.model, title: page.title, value: value))
                    }
                }
                Button("系统预览", systemImage: "eye") { preview = page.file }
                ShareLink(item: page.file) { Label("导出原文件", systemImage: "square.and.arrow.up") }
                Button("复制当前内容", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }.disabled(content == nil)
            } label: { Label("更多", systemImage: "ellipsis") }
        }
        .task {
            guard content == nil else { return }
            let url = page.file
            do {
                let result = try await Task.detached(priority: .userInitiated) { try FileContentPreview.load(url) }.value
                hex = result.text == nil
                content = result
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct LogDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String
    init(_ text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct LogScreen: View {
    @ObservedObject var page: NativeLogs
    @State private var text = ""
    @State private var copied = false
    @State private var exporting = false
    @State private var clearing = false
    var body: some View {
        ScrollView {
            Text(verbatim: text).font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .defaultScrollAnchor(.bottom)
        .toolbar {
            Menu {
                Picker("运行记录", selection: $page.previousSession) {
                    Text("本次运行").tag(false)
                    Text("上次运行").tag(true)
                }
                Picker("筛选", selection: $page.logFilter) {
                    ForEach(["全部", "错误与警告", "账户", "下载", "安装", "回环", "设备", "图标", "崩溃与卡顿"], id: \.self) { Text($0) }
                }
                Button("导出日志", systemImage: "doc.text") { exporting = true }
                ShareLink(item: text) { Label("分享日志", systemImage: "square.and.arrow.up") }
                Button("清空日志", systemImage: "trash", role: .destructive) { clearing = true }
            } label: { Label("筛选", systemImage: "line.3.horizontal.decrease.circle") }
            Button("复制日志", systemImage: copied ? "checkmark" : "doc.on.doc") {
                UIPasteboard.general.string = page.snapshot()
                copied = true
            }
        }
        .fileExporter(isPresented: $exporting, document: LogDocument(text), contentType: .plainText, defaultFilename: "ssstore-log.txt") { result in
            if case .failure = result { page.alert("日志导出失败") }
        }
        .confirmationDialog("清空两次运行的日志？", isPresented: $clearing, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                do { try LogManager.shared.clear() } catch { page.alert("未能清空日志") }
                text = page.snapshot()
            }
        }
        .onChange(of: page.previousSession) { _, _ in text = page.snapshot() }
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1))
            copied = false
        }
        .onChange(of: page.logFilter, initial: true) { _, _ in text = page.snapshot() }
        .onReceive(NotificationCenter.default.publisher(for: LogManager.didChange)
            .throttle(for: .milliseconds(150), scheduler: RunLoop.main, latest: true)) { _ in if !page.previousSession { text = page.snapshot() } }
    }
}
