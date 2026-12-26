import ImageIO
import SwiftUI
import ZIPFoundation
import UpdateCore

extension AppPackageArchive {
    func localVersionIcons(_ model: AppModel) -> [String: URL] {
        var icons = [String: URL]()
        for item in Downloads.this.manifests where item.package.id == package.id && item.completed
            && item.package.software.id == package.software.id
            && (item.package.entityType ?? .iPhone) == (package.entityType ?? .iPhone) {
            guard let fields = try? PropertyListSerialization.propertyList(from: item.iTunesMetadata, format: nil) as? [String: Any]
            else { continue }
            let id = StoreProtocol.string(fields["softwareVersionExternalIdentifier"])
            guard !id.isEmpty, id != "0", FileManager.default.fileExists(atPath: item.targetLocation.path) else { continue }
            icons[id] = item.targetLocation
        }
        if let local = model.records.first(where: { $0.id == package.id })?.installed,
           local.storeID == nil || local.storeID == String(package.software.id),
           let id = local.externalVersionID, !id.isEmpty, id != "0", let icon = model.localIconURL(for: local) {
            icons[id] = icon
        }
        return icons
    }
}

extension IPAFile {
    // Only inspect the primary app. An extension or alternate icon can have the same filename.
    static func icon(in file: URL) throws -> CGImage? {
        let archive = try Archive(url: file, accessMode: .read)
        let (root, info) = try appInfo(in: archive)
        var names = [String]()
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            let icons = info[key] as? [String: Any]
            let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
            names += (primary?["CFBundleIconFiles"] as? [String] ?? []).reversed()
        }
        names += (info["CFBundleIconFiles"] as? [String] ?? []).reversed()
        if let single = info["CFBundleIconFile"] as? String { names.append(single) }
        names += ["AppIcon60x60", "AppIcon76x76", "Icon"]
        var paths = [String]()
        for name in names.prefix(32) where !name.contains("/") && name.utf8.count <= 255 {
            let stem = name.lowercased().hasSuffix(".png") ? String(name.dropLast(4)) : name
            for suffix in ["@3x", "@2x", "", "@2x~ipad", "~ipad"] {
                paths.append(root + stem + suffix + ".png")
            }
        }
        paths += ["iTunesArtwork@2x", "iTunesArtwork"]
        let candidates = Set(paths)
        var entries = [String: Entry]()
        for entry in archive where candidates.contains(entry.path) { entries[entry.path] = entry }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 160,
        ]
        for path in paths {
            try Task.checkCancellation()
            guard let entry = entries.removeValue(forKey: path),
                  let bytes = try? data(in: archive, entry: entry, limit: 2_097_152),
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { continue }
            return image
        }
        return nil
    }
}

struct PackageIcon: View {
    let file: URL
    let side: CGFloat
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: side * 0.22, style: .continuous))
            }
        }
        .task(id: file) {
            let url = file
            let job = Task.detached(priority: .utility) { try? IPAFile.icon(in: url) }
            let result = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            if !Task.isCancelled { image = result }
        }
    }
}
