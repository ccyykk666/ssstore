import SwiftUI
import UIKit
import Photos
import ImageIO
import ZIPFoundation
import UniformTypeIdentifiers

struct AlternateIconRequest {
    let reader: AlternateIconReader
    let names: [String]
}

// One reader per inspection page. Only visible rows request images.
actor AlternateIconReader {
    private let bundle: String
    private let version: String?
    private let build: String?
    private let packages: [URL]
    private var archive: Archive?
    private var entries: [String: Entry] = [:]
    private var searched = false

    init(bundle: String, version: String?, build: String?, packages: [URL]) {
        self.bundle = bundle
        self.version = version
        self.build = build
        self.packages = packages
    }

    func image(names: [String]) -> Data? {
        let valid = names.filter { name in
            !name.isEmpty && name.utf8.count <= 512 && !name.hasPrefix("/") && !name.contains("\\")
                && !name.split(separator: "/").contains(where: { $0 == ".." || $0 == "." })
        }
        for name in valid {
            guard !Task.isCancelled else { return nil }
            if let data = InstalledAppIcon.alternatePNG(bundleID: bundle, name: name) { return data }
        }
        guard !valid.isEmpty else { return nil }
        if !searched { locatePackage() }
        guard let archive else { return nil }
        for name in valid {
            let base = name.lowercased().hasSuffix(".png") ? String(name.dropLast(4)) : name
            for suffix in ["@3x", "@2x", "", "@3x~iphone", "@2x~iphone", "@2x~ipad", "~ipad"] {
                guard !Task.isCancelled else { return nil }
                if let entry = entries[base + suffix + ".png"], let data = try? png(entry, in: archive) {
                    return data
                }
            }
        }
        return nil
    }

    private func locatePackage() {
        guard let version, !version.isEmpty, let build, !build.isEmpty else { searched = true; return }
        let imported = (try? FileManager.default.contentsOfDirectory(at: IPAFile.directory,
            includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for url in packages + imported where url.pathExtension.lowercased() == "ipa" {
            guard !Task.isCancelled else { return }
            guard let file = try? IPAFile.read(url), file.bundle == bundle, file.version == version, file.build == build,
                  let zip = try? Archive(url: url, accessMode: .read),
                  let info = zip.first(where: { StoreDownloadProtocol.isMainInfoPlist($0.path) }) else { continue }
            let root = String(info.path.dropLast("Info.plist".count))
            var index: [String: Entry] = [:]
            for item in zip where item.type == .file && item.path.hasPrefix(root) && item.path.hasSuffix(".png") {
                guard !Task.isCancelled else { return }
                index[String(item.path.dropFirst(root.count))] = item
            }
            archive = zip
            entries = index
            break
        }
        searched = true
    }

    private func png(_ entry: Entry, in zip: Archive) throws -> Data? {
        guard entry.uncompressedSize <= 4_194_304 else { return nil }
        var bytes = Data()
        let crc = try zip.extract(entry) { part in
            try Task.checkCancellation()
            guard part.count <= 4_194_304 - bytes.count else { throw CocoaError(.fileReadCorruptFile) }
            bytes.append(part)
        }
        guard crc == entry.checksum, let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              (1...2048).contains(width), (1...2048).contains(height) else { return nil }
        return UIImage(data: bytes)?.pngData()
    }
}

private struct IconPNG: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { (icon: IconPNG) in icon.data }
    }
}

struct AlternateIconThumbnail: View {
    let request: AlternateIconRequest
    @State private var data: Data?
    @State private var finished = false
    @State private var preview = false
    @State private var saving = false
    @State private var saved = false
    @State private var failure = false
    @ScaledMetric private var side: CGFloat = 48

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Button { preview = true } label: {
                    Image(uiImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: side * 0.22, style: .continuous))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("预览图标")
                .sheet(isPresented: $preview) {
                    NavigationStack {
                        Image(uiImage: image).resizable().scaledToFit().padding()
                            .navigationTitle("图标预览")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("完成") { preview = false }
                                }
                                ToolbarItemGroup(placement: .bottomBar) {
                                    Button(saved ? "已保存" : "保存到照片", systemImage: saved ? "checkmark" : "square.and.arrow.down") {
                                        saving = true
                                        Task { await save(data) }
                                    }.disabled(saving || saved)
                                    Spacer()
                                    ShareLink(item: IconPNG(data: data), preview: SharePreview("应用图标", image: Image(uiImage: image)))
                                }
                            }
                            .alert("无法保存图标，请检查照片权限或可用空间。", isPresented: $failure) {
                                Button("好", role: .cancel) {}
                            }
                    }
                }
            } else if finished {
                Image(systemName: "photo").foregroundStyle(.secondary)
                    .accessibilityLabel("未找到可预览的图标")
            } else {
                ProgressView()
            }
        }
        .frame(width: side, height: side)
        .task {
            guard !finished else { return }
            let result = await request.reader.image(names: request.names)
            guard !Task.isCancelled else { return }
            data = result
            finished = true
        }
    }

    @MainActor private func save(_ bytes: Data) async {
        defer { saving = false }
        let authorization = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard authorization == .authorized || authorization == .limited else { failure = true; return }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: bytes, options: nil)
            }
            saved = true
        } catch { failure = true }
    }
}
