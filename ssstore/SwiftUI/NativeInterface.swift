import UIKit
import SwiftUI
import Combine
import Observation
import UpdateCore
import Kingfisher
import QuickLook

@MainActor
struct NativeRow {
    var title: String
    var detail: String = ""
    var icon: URL? = nil
    var color: UIColor = .label
    var action: (() -> Void)? = nil
    var delete: (() -> Void)? = nil
    var deleteTitle = "删除"
    var badge: String? = nil
    var metrics: [Int]? = nil
    var metricActions: [Int: () -> Void] = [:]
    var compact = false
    var isDescription = false
    var productHeader = false
    var isDownload = false
    var progress: Double? = nil
    var toggle: (value: Bool, change: (Bool) -> Void)? = nil
    var skeleton: LoadingSkeletonView.Style? = nil

    static func placeholder(_ style: LoadingSkeletonView.Style, label: String = "") -> NativeRow {
        NativeRow(title: label, skeleton: style)
    }

    var onDisplay: (() -> Void)?
    var displayKey: String?
}

private struct NativeMetrics: View {
    let values: [Int]
    let actions: [Int: () -> Void]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var numberSize: CGFloat = 30
    private let names = ["应用", "新版本", "待核对", "失败"]

    var body: some View {
        let indices = values.indices.filter { ($0 != 1 && $0 != 3) || values[$0] > 0 }
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 32) {
                ForEach(indices, id: \.self) { index in
                    metric(index)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 16) {
                ForEach(Array(stride(from: 0, to: indices.count, by: 2)), id: \.self) { start in
                    GridRow(alignment: .top) {
                        ForEach(Array(indices[start..<min(start + 2, indices.count)]), id: \.self) { metric($0) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 16) {
                ForEach(indices, id: \.self) { metric($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: values)
    }

    private func metric(_ index: Int) -> some View {
        Button { actions[index]?() } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(values[index]))
                    .font(.system(size: numberSize, weight: .bold)).monospacedDigit()
                    .foregroundStyle(index == 3 ? Color.red : Color.primary)
                    .contentTransition(.numericText(value: Double(values[index])))
                Text(names[index]).font(.caption)
                    .foregroundStyle(index == 3 ? Color.red : Color.secondary)
            }
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(values[index]) 个\(names[index])")
    }
}

@MainActor
struct NativeSection {
    var title: String = ""
    var rows: [NativeRow]
    var loadingStart: Int? = nil

    static func loading(_ style: LoadingSkeletonView.Style, label: String, after rows: [NativeRow] = []) -> NativeSection {
        NativeSection(rows: rows + [.placeholder(style, label: label)], loadingStart: rows.count)
    }
}

struct PageAction {
    let label: String
    let icon: String
    var selected = false
    var perform: () -> Void
    init(_ label: String, _ icon: String = "", selected: Bool = false, perform: @escaping () -> Void) {
        self.label = label; self.icon = icon; self.selected = selected; self.perform = perform
    }
}

struct PageTool {
    let label: String
    let icon: String
    var enabled = true
    var menu: [PageAction] = []
    var perform: () -> Void = {}
    init(_ label: String, _ icon: String, enabled: Bool = true, menu: [PageAction] = [], perform: @escaping () -> Void = {}) {
        self.label = label; self.icon = icon; self.enabled = enabled; self.menu = menu; self.perform = perform
    }
}

@MainActor
final class PageSheet: Identifiable {
    let route: PagePath<NativePage>
    init(_ page: NativePage) { route = PagePath(page) }
}

// Page models own requests and commands. Presentation and navigation belong to SwiftUI.
@MainActor
class NativePage: NSObject, ObservableObject {
    let model: AppModel
    let title: String
    @Published private(set) var sections: [NativeSection] = []
    @Published var modal: PageSheet?
    @Published var searching = false
    @Published var query = ""
    weak var route: PagePath<NativePage>?
    weak var anchor: UIView?
    var traitCollection: UITraitCollection { anchor?.traitCollection ?? .current }
    var isCurrent: Bool { visible && route?.top === self }
    var leading: [PageTool] = []
    var trailing: [PageTool] = []
    var empty: (String, String)?
    var working = false
    private var loaded = false
    private var visible = false
    private var changes: AnyCancellable?
    private var scheduled = false
    private var revision = 0

    init(_ model: AppModel, title: String) {
        self.model = model; self.title = title
        super.init()
    }
    func prepare() {}
    func appeared() {}
    func disappeared() {}
    func rows() -> [NativeSection] { [] }

    func enter(_ path: PagePath<NativePage>) {
        route = path
        visible = true
        changes = model.objectWillChange.sink { [weak self] _ in self?.scheduleReload() }
        if !loaded { loaded = true; prepare() }
        reload()
        appeared()
    }

    func leave() {
        visible = false
        changes = nil
        disappeared()
    }

    func scheduleReload() {
        guard visible, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.reload()
        }
    }

    func reload() {
        guard visible else { return }
        revision &+= 1
        let version = revision
        sections = withObservationTracking { rows() } onChange: { [weak self] in
            Task { @MainActor in
                guard self?.revision == version else { return }
                self?.scheduleReload()
            }
        }
        if isCurrent, modal == nil, let message = model.message, presenter != nil {
            model.message = nil
            alert(message)
        }
    }
    func push(_ page: NativePage) { route?.path.append(page) }
    func pop() { route?.pop() }
    func sheet(_ page: NativePage) { modal = PageSheet(page) }

    // Only system pickers, alerts, Quick Look and the share panel need a presenter.
    private var presenter: UIViewController? {
        var controller = anchor?.window?.rootViewController
        while let next = controller?.presentedViewController { controller = next }
        return controller
    }
    func present(_ controller: UIViewController, animated: Bool) {
        guard let presenter, !(presenter is UIAlertController) else { return }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
        }
        presenter.present(controller, animated: animated)
    }
    func alert(_ message: String) {
        let alert = UIAlertController(title: "提示", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
    func confirm(_ title: String, action: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确认", style: .destructive) { _ in action() })
        present(alert, animated: true)
    }
    func edit(_ title: String, value: String = "", secure: Bool = false, save: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in field.text = value; field.isSecureTextEntry = secure; field.autocapitalizationType = .none; field.autocorrectionType = .no }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确认", style: .default) { _ in save(alert.textFields?.first?.text ?? "") })
        present(alert, animated: true)
    }
    func run(_ action: @escaping () async throws -> Void) {
        guard !working else { return }
        working = true; reload()
        Task { [weak self] in
            do { try await action() } catch { self?.alert(error.localizedDescription) }
            self?.working = false; self?.reload()
        }
    }
    func share(_ url: URL) {
        present(UIActivityViewController(activityItems: [url], applicationActivities: nil), animated: true)
    }
    func preview(_ url: URL) {
        present(NativePreview(url), animated: true)
    }
    func link(_ title: String, _ action: @escaping () -> Void) -> NativeRow {
        NativeRow(title: title, color: .systemBlue, action: action)
    }
}

@MainActor
final class NativePreview: QLPreviewController, QLPreviewControllerDataSource {
    let file: URL
    init(_ file: URL) { self.file = file; super.init(nibName: nil, bundle: nil); dataSource = self }
    required init?(coder: NSCoder) { fatalError() }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { file as NSURL }
}

@MainActor
class NativeSearchPage: NativePage {
    var prompt = "关键词"
    func queryChanged() { reload() }
    func submit() {}
}

private struct PresenterAnchor: UIViewRepresentable {
    let page: NativePage
    func makeUIView(context: Context) -> UIView {
        let anchor = UIView()
        page.anchor = anchor
        return anchor
    }
    func updateUIView(_ uiView: UIView, context: Context) { page.anchor = uiView }
}

private struct ToolButton: View {
    let item: PageTool
    @ViewBuilder private var symbol: some View {
        if item.icon == "globe" { Label(item.label, systemImage: item.icon).labelStyle(.titleAndIcon) }
        else { Label(item.label, systemImage: item.icon) }
    }
    var body: some View {
        Group {
            if item.menu.isEmpty { Button(action: item.perform) { symbol } }
            else {
                Menu {
                    ForEach(item.menu.indices, id: \.self) { index in
                        let command = item.menu[index]
                        Button(action: command.perform) {
                            if command.selected { Label(command.label, systemImage: "checkmark") }
                            else if command.icon.isEmpty { Text(command.label) }
                            else { Label(command.label, systemImage: command.icon) }
                        }
                    }
                } label: { symbol }
            }
        }
        .disabled(!item.enabled)
    }
}

@MainActor
struct StoreScreen: View {
    @ObservedObject var page: NativePage
    let route: PagePath<NativePage>
    var isSheet = false
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric private var estimatedRow: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var productBottomSpacing: CGFloat = 12
    private var root: Bool { page === route.root }
    private var bottomContentMargin: CGFloat {
        if page is NativeApps { return 76 }
        if page is NativeProduct || page is NativeSharedProduct { return productBottomSpacing }
        return 0
    }

    var body: some View {
        content
            .softTopScrollEdge()
            .navigationTitle(page.title)
            .navigationBarTitleDisplayMode(root && !isSheet ? .large : .inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    ForEach(Array(page.leading.enumerated()), id: \.offset) { _, item in ToolButton(item: item) }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ForEach(Array(page.trailing.enumerated()), id: \.offset) { _, item in ToolButton(item: item) }
                    if isSheet && root && !(page is NativeAddAccount) {
                        Button("完成") { dismiss() }.disabled(page.working)
                    }
                }
            }
            .background(PresenterAnchor(page: page))
            .onAppear { page.enter(route) }
            .onDisappear { page.leave() }
            .sheet(item: $page.modal, onDismiss: { page.reload() }) { sheet in
                StoreStack(route: sheet.route) { screen in
                    StoreScreen(page: screen, route: sheet.route, isSheet: true)
                }
                .presentationDetents(sheet.route.root is NativeSettings ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
            }
    }

    @ViewBuilder private var content: some View {
        if let login = page as? NativeAddAccount { AccountForm(page: login) }
        else if let logs = page as? NativeLogs { LogScreen(page: logs) }
        else if let file = page as? NativeFileContents { FileScreen(page: file) }
        else if let install = page as? NativeInstall { InstallationScreen(page: install) }
        else if let search = page as? NativeSearchPage {
            list
                .searchable(text: $page.query, isPresented: $page.searching,
                            placement: .navigationBarDrawer(displayMode: page is NativeStoreSearch && page.sections.isEmpty ? .always : .automatic),
                            prompt: Text(search.prompt))
                .onChange(of: page.query) { _, _ in search.queryChanged() }
                .onSubmit(of: .search) { search.submit() }
        } else { list }
    }

    private var list: some View {
        GeometryReader { proxy in
            List {
                ForEach(Array(page.sections.enumerated()), id: \.offset) { _, group in
                    Section {
                        ForEach(group.rows.indices, id: \.self) { j in
                            StoreRow(row: group.rows[j])
                        }
                        if let start = group.loadingStart, let style = group.rows[start].skeleton {
                            let count = Int(ceil(proxy.size.height / max(1, estimatedRow)))
                            ForEach(0..<max(0, count - 1), id: \.self) { _ in
                                Placeholder(style: style).accessibilityHidden(true)
                            }
                        }
                    } header: {
                        if !group.title.isEmpty { Text(group.title) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.bottom, bottomContentMargin, for: .scrollContent)
            .overlay {
                if let (text, symbol) = page.empty { ContentUnavailableView(text, systemImage: symbol) }
            }
            .overlay(alignment: .bottomTrailing) {
                if page is NativeApps, !page.searching {
                    RefreshControl(refreshing: page.model.isRefreshingApps, completed: page.model.refreshCompleted,
                                   disabled: page.model.busy) { Task { await page.model.refreshApps() } }
                        .padding(.trailing, 26).padding(.bottom, 12)
                }
            }
        }
    }
}

private struct ProductDescription: View {
    static let limit = 6
    let text: String
    @State private var expanded = false
    @State private var clipped = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).lineLimit(expanded ? nil : Self.limit)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    GeometryReader { box in
                        Text(text).fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: Bool.self) { $0.size.height > box.size.height + 1 } action: {
                                if !expanded { clipped = $0 }
                            }.hidden()
                    }
                }
            if clipped || expanded {
                Button(expanded ? "收起" : "更多") { withAnimation { expanded.toggle() } }
                    .buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

private struct StoreIcon: View {
    let url: URL
    let side: CGFloat
    @Environment(\.displayScale) private var scale
    private var source: Kingfisher.Source {
        url.isFileURL ? .provider(LocalFileImageDataProvider(fileURL: url)) : .network(KF.ImageResource(downloadURL: url))
    }
    var body: some View {
        KFImage.source(source)
            .setProcessor(DownsamplingImageProcessor(size: CGSize(width: side, height: side)))
            .scaleFactor(scale)
            .placeholder { Image(systemName: "app").foregroundStyle(.secondary) }
            .cancelOnDisappear(true)
            .resizable().scaledToFit()
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: side * 0.22, style: .continuous))
            .accessibilityHidden(true)
            .id(url)
    }
}

@MainActor
private struct StoreRow: View {
    let row: NativeRow

    var body: some View {
        content
            .listRowBackground(background)
            .swipeActions {
                if let remove = row.delete {
                    Button(row.deleteTitle, action: remove)
                        .tint(row.deleteTitle == "恢复" ? .green : .red)
                }
            }
            .onChange(of: row.displayKey, initial: true) { _, _ in row.onDisplay?() }
    }
    private var background: some View {
        ZStack(alignment: .leading) {
            Color(uiColor: .secondarySystemGroupedBackground)
            if let fraction = row.progress {
                GeometryReader { geometry in
                    Color.blue.opacity(0.25).frame(width: geometry.size.width * min(1, max(0, fraction)))
                }
            }
        }
    }
    @ViewBuilder private var content: some View {
        if let style = row.skeleton {
            Placeholder(style: style).accessibilityLabel(row.title)
        } else if let metrics = row.metrics {
            NativeMetrics(values: metrics, actions: row.metricActions).padding(.vertical, 6)
        } else if row.isDescription {
            ProductDescription(text: row.title).id(row.title)
        } else if let toggle = row.toggle {
            Toggle(row.title, isOn: Binding(get: { toggle.value }, set: { toggle.change($0) }))
        } else if let action = row.action {
            Button(action: action) { label }.buttonStyle(.plain)
        } else { label.textSelection(.enabled) }
    }
    private var label: some View {
        HStack(spacing: 14) {
            let side: CGFloat = row.compact ? 46 : 52
            if let url = row.icon {
                StoreIcon(url: url, side: side)
            } else if row.compact || row.productHeader || row.isDownload {
                Image(systemName: "app").foregroundStyle(.secondary).frame(width: side, height: side)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(row.compact ? .callout : .body).foregroundStyle(Color(uiColor: row.color))
                if !row.detail.isEmpty {
                    Text(row.detail).font(row.compact ? .footnote : .subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let badge = row.badge, !badge.isEmpty {
                Text(badge).font(.subheadline).foregroundStyle(.secondary).layoutPriority(1)
            }
            if row.action != nil && !row.isDownload && row.color != .systemRed {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, row.compact ? 2 : 4)
        .contentShape(Rectangle())
    }
}
