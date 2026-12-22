import SwiftUI
import WidgetKit

private struct Snapshot: TimelineEntry {
    let date = Date()
    var count: Int?
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Snapshot { Snapshot(count: 3) }
    func getSnapshot(in context: Context, completion: @escaping (Snapshot) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : snapshot())
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Snapshot>) -> Void) {
        completion(Timeline(entries: [snapshot()], policy: .never))
    }
    private func snapshot() -> Snapshot {
        guard let url = WidgetCounts.location else { return Snapshot() }
        return Snapshot(count: (try? String(contentsOf: url, encoding: .utf8)).flatMap(Int.init))
    }
}

@main
struct StoreWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StoreOverview", provider: Provider()) { entry in
            VStack(alignment: .leading, spacing: 12) {
                Link(destination: URL(string: "ssstore://library/updates")!) {
                    HStack {
                        Label("可更新", systemImage: "square.stack.3d.up")
                        Spacer()
                        if let count = entry.count { Text("\(count)").font(.title.bold()) }
                    }
                }
                Divider()
                HStack {
                    ForEach(["downloads", "favorites", "search"], id: \.self) { path in
                        Link(destination: URL(string: "ssstore://library/" + path)!) {
                            Label(path == "downloads" ? "下载" : (path == "favorites" ? "收藏" : "搜索"),
                                  systemImage: path == "downloads" ? "arrow.down.circle" : (path == "favorites" ? "star" : "magnifyingglass"))
                                .frame(maxWidth: .infinity)
                        }
                    }
                }.font(.subheadline)
            }
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("应用更新")
        .supportedFamilies([.systemMedium])
    }
}
