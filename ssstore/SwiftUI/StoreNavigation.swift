import SwiftUI

@MainActor
final class PagePath<Page: AnyObject & Hashable>: ObservableObject {
    let root: Page
    @Published var path: [Page] = []
    init(_ root: Page) { self.root = root }
    var top: Page { path.last ?? root }
    func pop() { if !path.isEmpty { path.removeLast() } }
    func replaceTop(with page: Page) {
        path = Array(path.dropLast()) + [page]
    }
}

struct StoreStack<Page: AnyObject & Hashable, Content: View>: View {
    @ObservedObject var route: PagePath<Page>
    @ViewBuilder var screen: (Page) -> Content
    var body: some View {
        NavigationStack(path: $route.path) {
            screen(route.root)
                .navigationDestination(for: Page.self) { screen($0).id(ObjectIdentifier($0)) }
        }
    }
}

struct RefreshControl: View {
    let refreshing: Bool
    let completed: Bool
    let disabled: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var check = false
    @State private var start: Date?
    @State private var settledAngle = 0.0
    @State private var tap = 0

    private func angle(_ date: Date) -> Double {
        guard let start, !reduceMotion else { return 0 }
        return date.timeIntervalSince(start) * 360 / 0.85
    }

    private var button: some View {
        Button {
            guard !refreshing, !disabled else { return }
            tap += 1
            action()
        } label: {
            TimelineView(.animation(paused: start == nil || reduceMotion)) { context in
                Image(systemName: check ? "checkmark" : "arrow.triangle.2.circlepath")
                    .font(.title2.weight(.medium))
                    .contentTransition(.symbolEffect(.replace))
                    .rotationEffect(.degrees(check ? 0 : start != nil ? angle(context.date) : settledAngle))
                    .frame(width: 52, height: 52)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .disabled(disabled && !refreshing)
        .sensoryFeedback(.impact(weight: .light), trigger: tap)
        .accessibilityLabel(refreshing ? "正在刷新应用" : check ? "刷新完成" : "刷新应用")
    }

    var body: some View {
        Group {
            if #available(iOS 26, *) { button.glassEffect(.regular.tint(.blue).interactive(), in: .circle) }
            else { button.background(.blue, in: Circle()) }
        }
        .task(id: refreshing) {
            if refreshing {
                start = Date()
                settledAngle = 0
                check = false
                return
            }
            guard start != nil else { return }
            let current = angle(Date())
            start = nil
            guard completed else { settledAngle = 0; return }
            if !reduceMotion {
                settledAngle = current
                let end = ceil(current / 180) * 180
                let duration = (end - current) / 180 * 0.28
                withAnimation(.easeOut(duration: duration)) { settledAngle = end }
                do { try await Task.sleep(for: .seconds(duration)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            settledAngle = 0
            withAnimation(reduceMotion ? nil : .snappy) { check = true }
            UIAccessibility.post(notification: .announcement, argument: "刷新完成")
            do { try await Task.sleep(for: .milliseconds(1100)) } catch { return }
            withAnimation(reduceMotion ? nil : .snappy) { check = false }
        }
        .onDisappear { check = false; start = nil; settledAngle = 0 }
    }
}
