import UIKit
import ZIPFoundation
import CryptoKit
import UpdateCore
import UniformTypeIdentifiers

private enum IPAReadError: LocalizedError {
    case invalid, oversized

    var errorDescription: String? {
        switch self {
        case .invalid: "安装包格式无效或文件已损坏。"
        case .oversized: "解压后超过 16 GB，无法校验。"
        }
    }
}

struct IPAFile: Sendable {
    let url: URL
    let name: String
    let bundle: String
    let version: String
    let build: String
    let minimum: String
    let sdk: String
    let permissions: [String]
    let schemes: [String]
    let extensions: [String]
    let bytes: Int64

    static var directory: URL { URL.applicationSupportDirectory.appendingPathComponent("ImportedPackages", isDirectory: true) }

    static func data(in archive: Archive, entry: Entry, limit: Int) throws -> Data {
        guard entry.type == .file, entry.uncompressedSize <= UInt64(limit) else { throw IPAReadError.invalid }
        var data = Data()
        let crc = try archive.extract(entry) { chunk in
            try Task.checkCancellation()
            guard chunk.count <= limit - data.count else { throw IPAReadError.invalid }
            data.append(chunk)
        }
        guard crc == entry.checksum else { throw IPAReadError.invalid }
        return data
    }

    static func appInfo(in archive: Archive) throws -> (root: String, info: [String: Any]) {
        let entries = archive.filter { StoreDownloadProtocol.isMainInfoPlist($0.path) }
        guard entries.count == 1, let entry = entries.first else { throw IPAReadError.invalid }
        let bytes = try data(in: archive, entry: entry, limit: 1_048_576)
        guard let info = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any]
        else { throw IPAReadError.invalid }
        return (String(entry.path.dropLast("Info.plist".count)), info)
    }

    static func read(_ url: URL) throws -> Self {
        let archive = try Archive(url: url, accessMode: .read)
        let (_, info) = try appInfo(in: archive)
        guard let bundle = info["CFBundleIdentifier"] as? String, !bundle.isEmpty,
              let version = info["CFBundleShortVersionString"] as? String else { throw IPAReadError.invalid }
        let types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let plugins = archive.compactMap { item -> String? in
            let parts = item.path.split(separator: "/")
            guard parts.count == 5, parts[2] == "PlugIns", parts[3].hasSuffix(".appex"), parts[4] == "Info.plist" else { return nil }
            return String(parts[3].dropLast(6))
        }
        return Self(url: url, name: info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? bundle,
                    bundle: bundle, version: version, build: info["CFBundleVersion"] as? String ?? "—",
                    minimum: info["MinimumOSVersion"] as? String ?? "—", sdk: info["DTSDKName"] as? String ?? "—",
                    permissions: info.keys.filter { $0.hasSuffix("UsageDescription") }.sorted(),
                    schemes: types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.sorted(), extensions: plugins.sorted(),
                    bytes: Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0))
    }

    static func verify(_ url: URL) throws {
        let archive = try Archive(url: url, accessMode: .read)
        var remaining: UInt64 = 16 * 1024 * 1024 * 1024
        for entry in archive where entry.type == .file {
            try Task.checkCancellation()
            guard entry.uncompressedSize <= remaining else { throw IPAReadError.oversized }
            let crc = try archive.extract(entry) { data in
                guard UInt64(data.count) <= remaining else { throw IPAReadError.oversized }
                remaining -= UInt64(data.count)
            }
            guard entry.checksum == crc else { throw IPAReadError.invalid }
        }
    }

    static func copyIn(_ source: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        guard source.pathExtension.lowercased() == "ipa", try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw IPAReadError.invalid
        }
        let fm = FileManager.default
        var folder = directory
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        let temp = folder.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try fm.copyItem(at: source, to: temp)
        _ = try read(temp)
        let handle = try FileHandle(forReadingFrom: temp)
        defer { try? handle.close() }
        var digest = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            digest.update(data: chunk)
        }
        let destination = folder.appendingPathComponent(digest.finalize().map { String(format: "%02x", $0) }.joined()).appendingPathExtension("ipa")
        if !fm.fileExists(atPath: destination.path) { try fm.moveItem(at: temp, to: destination) }
        return destination
    }
}

@MainActor
final class PackageLibrary: NativeSearchPage, UIDocumentPickerDelegate {
    private var items: [IPAFile] = []
    private var rejected = 0
    override func prepare() {
        trailing = [PageTool("导入安装包", "plus") { [weak self] in
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType(filenameExtension: "ipa") ?? .data])
            picker.delegate = self
            self?.present(picker, animated: true)
        }]
        loadFiles()
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let file = urls.first else { return }
        loadFiles(importing: file)
    }
    private func loadFiles(importing source: URL? = nil) {
        let existing = Downloads.this.manifests.filter(\.completed).map(\.targetLocation)
        run { [self] in
            let result = try await Task.detached(priority: .userInitiated) {
                let imported = try source.map(IPAFile.copyIn)
                let local = (try? FileManager.default.contentsOfDirectory(at: IPAFile.directory, includingPropertiesForKeys: nil)) ?? []
                let files = existing + local.filter { $0.pathExtension == "ipa" }
                let items = files.compactMap { try? IPAFile.read($0) }
                return (items, files.count - items.count, imported)
            }.value
            items = result.0
            rejected = result.1
            if let file = items.first(where: { $0.url == result.2 }), isCurrent { showFile(file) }
        }
    }
    private func showFile(_ file: IPAFile) {
        let page = PackageDetails(model, title: file.name)
        page.file = file
        page.others = items.filter { $0.bundle == file.bundle && $0.url != file.url }
        push(page)
    }
    override func rows() -> [NativeSection] {
        if !trailing.isEmpty { trailing[0].enabled = !working }
        if working && items.isEmpty {
            empty = nil
            return [.loading(.detail, label: "读取安装包")]
        }
        let groups = Dictionary(grouping: items.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.bundle.localizedCaseInsensitiveContains(query) }, by: \.bundle)
        var sections = groups.values.sorted { $0[0].name.localizedStandardCompare($1[0].name) == .orderedAscending }.map { group in
            NativeSection(title: group[0].name, rows: group.sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }.map { file in
                let local = file.url.deletingLastPathComponent().standardizedFileURL.path == IPAFile.directory.standardizedFileURL.path
                return NativeRow(title: "\(file.version) (\(file.build))", detail: local ? "已导入" : "已下载",
                    action: { [weak self] in self?.showFile(file) },
                    delete: local ? { [weak self] in
                        do {
                            try FileManager.default.removeItem(at: file.url)
                            self?.items.removeAll { $0.url == file.url }
                            self?.reload()
                        } catch { self?.alert(error.localizedDescription) }
                    } : nil, badge: ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file))
            })
        }
        if rejected > 0 { sections.append(NativeSection(rows: [NativeRow(title: "\(rejected) 个安装包无法读取", color: .systemOrange)])) }
        empty = sections.isEmpty ? (query.isEmpty ? "暂无安装包" : "未找到安装包", query.isEmpty ? "shippingbox" : "magnifyingglass") : nil
        return sections
    }
}

@MainActor
final class PackageDetails: NativePage {
    var file: IPAFile!
    var others: [IPAFile] = []
    private var comparison: IPAFile?
    private var verified = false
    private var progress = ""
    override func rows() -> [NativeSection] {
        guard let file else { return [] }
        func field(_ name: String, _ key: KeyPath<IPAFile, String>) -> NativeRow {
            let value = file[keyPath: key]
            let old = comparison?[keyPath: key]
            return NativeRow(title: name, detail: old.map { $0 == value ? value : "\($0) → \(value)" } ?? value)
        }
        var rows = [field("版本", \.version), field("构建号", \.build), field("最低系统版本", \.minimum), field("构建 SDK", \.sdk), field("Bundle ID", \.bundle)]
        func size(_ item: IPAFile) -> String { ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file) }
        rows.append(NativeRow(title: "大小", detail: (comparison.map { size($0) + " → " } ?? "") + size(file)))
        if !others.isEmpty {
            rows.append(link(comparison == nil ? "对比版本" : "结束对比") { [weak self] in
                guard let self else { return }
                if comparison != nil { comparison = nil; reload(); return }
                let choices = others.enumerated().map { (String($0.offset), "\($0.element.version) (\($0.element.build))") }
                push(NativeChoices(model, title: "对比版本", items: choices) { [weak self] index in
                    guard let self, let i = Int(index) else { return }
                    self.comparison = self.others[i]
                })
            })
        }
        var sections = [NativeSection(rows: rows)]
        func list(_ title: String, _ key: KeyPath<IPAFile, [String]>) {
            let values = Set(file[keyPath: key])
            let previous = Set(comparison?[keyPath: key] ?? [])
            let rows = values.union(previous).sorted().map { name in
                NativeRow(title: name, badge: comparison == nil ? nil : (!values.contains(name) ? "移除" : (!previous.contains(name) ? "新增" : nil)))
            }
            if !rows.isEmpty { sections.append(NativeSection(title: title, rows: rows)) }
        }
        list("权限声明", \.permissions)
        list("URL Scheme", \.schemes)
        list("扩展", \.extensions)
        if file.url.deletingLastPathComponent().standardizedFileURL.path == IPAFile.directory.standardizedFileURL.path {
            sections.append(NativeSection(rows: [
                NativeRow(title: progress.isEmpty ? "配对安装" : progress, color: .systemBlue,
                    action: working ? nil : { [weak self] in
                        guard let self else { return }
                        run { [self] in
                            defer { self.progress = "" }
                            self.progress = "正在校验…"
                            self.reload()
                            try await Task.detached { try IPAFile.verify(file.url) }.value
                            self.verified = true
                            try await self.model.installImported(file) { [weak self] stage, percent in
                                self?.progress = "\(stage)　\(Int(percent * 100))%"
                                self?.scheduleReload()
                            }
                            self.alert("安装完成")
                        }
                    })
            ]))
        }
        sections.append(NativeSection(rows: [
            link(working && progress.isEmpty ? "正在校验…" : (verified ? "校验通过" : "校验完整性")) { [weak self] in
                guard let self else { return }
                run { [self] in
                    self.verified = false
                    try await Task.detached { try IPAFile.verify(file.url) }.value
                    self.verified = true
                }
            },
            link("查看安装包内容") { [weak self] in guard let self else { return }; push(NativeArchiveFiles(model, file: file.url)) },
            link("导出安装包") { [weak self] in self?.share(file.url) },
        ]))
        return sections
    }
}

@MainActor
final class StorageBreakdown: NativePage {
    private var sizes: [(String, Int64)] = []
    override func prepare() {
        run { [self] in await measure() }
    }

    private func clearCache() {
        guard !working, !model.busy else { return }
        let startedAt = Date()
        let ids = Set(Downloads.this.manifests.map(\.id))
        run { [self] in
            do {
                try await AppCacheCleaner.clear(downloadIDs: ids, startedAt: startedAt)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                alert(error.localizedDescription)
            }
            model.discardMissingInspectionPaths()
            await measure()
        }
    }

    private func measure() async {
        let cache = URL.cachesDirectory
        let locations = [
            ("已下载", documentsDirectory.appendingPathComponent("Packages")),
            ("已导入", IPAFile.directory),
            ("应用图标", model.iconsDirectory),
            ("应用数据报告", cache.appendingPathComponent("ssstore-inspection")),
            ("下载临时文件", cache.appendingPathComponent("ssstore-transfers")),
            ("应用本体", Bundle.main.bundleURL),
        ]
        sizes = await Task.detached(priority: .utility) {
            locations.map { name, folder in
                var size: Int64 = 0
                let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
                if let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) {
                    for case let url as URL in files {
                        if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true {
                            size += Int64(values.fileSize ?? 0)
                        }
                    }
                }
                return (name, size)
            }
        }.value
    }

    override func rows() -> [NativeSection] {
        if working && sizes.isEmpty { return [.loading(.line, label: "统计存储空间")] }
        return [NativeSection(rows: sizes.map { name, size in
            NativeRow(title: name, badge: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }), NativeSection(rows: [link("安装包管理") { [weak self] in
            guard let self else { return }
            push(PackageLibrary(model, title: "安装包管理"))
        }, NativeRow(title: working ? "正在清理缓存…" : "清理缓存",
                     color: working || model.busy ? .secondaryLabel : .systemBlue,
                     action: working || model.busy ? nil : { [weak self] in self?.clearCache() })])]
    }
}
