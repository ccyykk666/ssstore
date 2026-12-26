import SwiftUI

enum LoadingSkeletonView {
    enum Style: Equatable {
        case line, detail, app, paragraph, disclosure
        case product(showsPrice: Bool)
        case textBlock(lines: Int)
    }
}

struct Placeholder: View {
    let style: LoadingSkeletonView.Style
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var glowing = false
    var body: some View {
        HStack(spacing: 14) {
            switch style {
            case .app: tile(46)
            case .product: tile(52)
            default: EmptyView()
            }
            VStack(alignment: .leading, spacing: 5) {
                switch style {
                case .line, .disclosure: Text("应用信息加载中")
                case .paragraph: lines(3)
                case .textBlock(let count): lines(count)
                default:
                    Text("应用名称与版本信息")
                    Text("开发者名称").font(.subheadline)
                }
            }
            Spacer()
            if style == .product(showsPrice: true) { Text("免费") }
            if style == .disclosure { Image(systemName: "chevron.right") }
        }
        .redacted(reason: .placeholder)
        .opacity(glowing ? 0.45 : 0.9)
        .onAppear {
            if !reduced { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { glowing = true } }
        }
    }
    private func lines(_ count: Int) -> some View {
        ForEach(0..<count, id: \.self) { i in
            Text(i == count - 1 ? "正在载入应用说明" : "正在载入应用说明与本次更新的详细内容和开发者信息").lineLimit(1)
        }
    }
    private func tile(_ side: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: side * 0.22).fill(.quaternary).frame(width: side, height: side)
    }
}
