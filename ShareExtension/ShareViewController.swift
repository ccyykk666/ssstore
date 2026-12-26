import SwiftUI
import UniformTypeIdentifiers
import UpdateCore

@MainActor
final class ShareNavigationController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareScreen(owner: self))
        addChild(host)
        view.addSubview(host.view)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.didMove(toParent: self)
    }
}

private final class ShareOwner {
    weak var controller: UIViewController?
    init(_ controller: UIViewController) { self.controller = controller }
}

@MainActor
private struct ShareScreen: View {
    private let owner: ShareOwner
    init(owner: UIViewController) { self.owner = ShareOwner(owner) }
    private var context: NSExtensionContext? { owner.controller?.extensionContext }
    private struct Response: Decodable { let results: [Product] }
    private struct Product: Decodable {
        let trackId: Int64
        let trackName: String
        let artistName: String?
        let version: String?
        let formattedPrice: String?
        let artworkUrl512: URL?
    }
    @State private var link: AppStoreLink?
    @State private var product: Product?
    @State private var artwork: UIImage?
    @State private var status: String?
    var body: some View {
        NavigationStack {
            List {
                Section {
                    if product == nil && status == nil {
                        Placeholder(style: .product(showsPrice: false))
                            .accessibilityLabel(link == nil ? "正在读取分享链接" : "正在载入应用信息")
                    } else {
                        HStack {
                            if let artwork {
                                Image(uiImage: artwork).resizable().frame(width: 52, height: 52)
                                    .clipShape(RoundedRectangle(cornerRadius: 11))
                            } else { Image(systemName: "app").font(.largeTitle) }
                            VStack(alignment: .leading) {
                                Text(product?.trackName ?? "App Store 应用")
                                if let artist = product?.artistName { Text(artist).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                if let product {
                    Section {
                        if let version = product.version { LabeledContent("版本", value: version) }
                        if let price = product.formattedPrice { LabeledContent("价格", value: price) }
                    }
                }
                Section {
                    if let link {
                        Button("在 ssstore 中打开", systemImage: "arrow.up.forward.app") { openApp() }
                        Button("复制应用链接", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = link.storeURL.absoluteString
                            context?.completeRequest(returningItems: nil)
                        }
                    }
                } footer: { if let status { Text(status) } }
            }
            .softTopScrollEdge()
            .navigationTitle("ssstore").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { context?.completeRequest(returningItems: nil) } }
        }
        .task { await readLink() }
    }

    private func readLink() async {
        let items = context?.inputItems as? [NSExtensionItem] ?? []
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            for type in [UTType.url.identifier, UTType.plainText.identifier] where provider.hasItemConformingToTypeIdentifier(type) {
                let item = try? await provider.loadItem(forTypeIdentifier: type, options: nil)
                if Task.isCancelled { return }
                let text = (item as? URL)?.absoluteString ?? (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                guard let text, let parsed = AppStoreLink.parse(text) else { continue }
                link = parsed
                await loadProduct(parsed)
                return
            }
        }
        status = "未找到 App Store 应用链接，请从 App Store 或浏览器分享应用页面。"
    }

    private func loadProduct(_ link: AppStoreLink) async {
        let country = link.country ?? Locale.current.region?.identifier ?? "US"
        do {
            let (data, response) = try await URLSession.shared.data(from: link.lookupURL(country: country))
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let result = try JSONDecoder().decode(Response.self, from: data).results.first,
                  result.trackId == link.appID else { throw ShareError.unavailable }
            try Task.checkCancellation()
            product = result
            if let url = result.artworkUrl512,
               let (imageData, _) = try? await URLSession.shared.data(from: url) {
                try Task.checkCancellation()
                artwork = UIImage(data: imageData)
            }
        } catch {
            guard !Task.isCancelled else { return }
            status = "暂时无法载入应用信息，仍可打开或复制此链接。"
        }
    }

    private func openApp() {
        guard let link, let scene = owner.controller?.view.window?.windowScene else { showCopyHint(); return }
        scene.open(link.deepLink, options: nil) { opened in
            if opened { context?.completeRequest(returningItems: nil) }
            else { showCopyHint() }
        }
    }
    private func showCopyHint() {
        status = "当前 App 不允许直接跳转。请复制链接，打开 ssstore 后粘贴到搜索框并搜索。"
    }
}

private enum ShareError: Error { case unavailable }
