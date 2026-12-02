import UIKit

@MainActor
final class LoadingSkeletonView: UIView {
    enum Style: Equatable {
        case line, detail, app, paragraph, disclosure
        case product(showsPrice: Bool)
        case textBlock(lines: Int)

        func height(for traits: UITraitCollection) -> CGFloat {
            switch self {
            case .line, .disclosure:
                return ceil(UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight)
            case .detail:
                return ceil(UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
                            + UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).lineHeight)
            case .app: return 46
            case .product(let showsPrice):
                let title = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
                let seller = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).lineHeight
                return max(52, ceil(title + (showsPrice ? 2 : 1) * seller + 2))
            case .paragraph: return 66
            case .textBlock(let lines):
                return ceil(CGFloat(lines) * UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight)
            }
        }
    }

    var style: Style {
        didSet {
            guard style != oldValue else { return }
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }
    private let shapes = CAShapeLayer()
    private let pulseKey = "loadingPulse"

    init(style: Style = .line) {
        self.style = style
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.addSublayer(shapes)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) { (view: LoadingSkeletonView, _) in
            view.invalidateIntrinsicContentSize()
            view.setNeedsLayout()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged(_:)),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: style.height(for: traitCollection)) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimation()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        let center = bounds.midY
        let path = UIBezierPath()
        func bar(x: CGFloat = 0, y: CGFloat, width barWidth: CGFloat, height: CGFloat, radius: CGFloat = 5) {
            guard width > x, barWidth > 0 else { return }
            let length = min(width - x, barWidth)
            let origin = effectiveUserInterfaceLayoutDirection == .rightToLeft ? width - x - length : x
            path.append(UIBezierPath(roundedRect: CGRect(x: origin, y: y, width: length, height: height), cornerRadius: radius))
        }

        switch style {
        case .line:
            bar(y: center - 5, width: width * 0.56, height: 10)
        case .disclosure:
            bar(y: center - 5, width: width * 0.24, height: 10)
        case .detail:
            let titleHeight = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight
            let detailHeight = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).lineHeight
            bar(y: (titleHeight - 11) / 2, width: width * 0.24, height: 11)
            bar(y: titleHeight + (detailHeight - 8) / 2, width: width * 0.52, height: 8)
        case .app:
            let size: CGFloat = 46
            let textStart = size + 14
            bar(y: center - size / 2, width: size, height: size, radius: 10)
            bar(x: textStart, y: center - 12, width: (width - textStart) * 0.68, height: 11)
            bar(x: textStart, y: center + 6, width: (width - textStart) * 0.44, height: 8)
        case .product(let showsPrice):
            let size: CGFloat = 52
            let spacing: CGFloat = 16
            let titleHeight = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight
            let subtitleHeight = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).lineHeight
            let priceWidth = showsPrice ? subtitleHeight * 1.5 : 0
            let textStart = size + spacing
            let textWidth = width - textStart - (showsPrice ? spacing + priceWidth : 0)
            let titleTop = center - (titleHeight + (showsPrice ? 2 : 1) * subtitleHeight + 2) / 2
            bar(y: center - size / 2, width: size, height: size, radius: 11)
            bar(x: textStart, y: titleTop + (titleHeight - 11) / 2, width: textWidth * 0.88, height: 11)
            let sellerTop = titleTop + titleHeight + 2
            bar(x: textStart, y: sellerTop + (subtitleHeight - 8) / 2, width: textWidth * 0.75, height: 8)
            if showsPrice {
                bar(x: textStart, y: sellerTop + subtitleHeight + (subtitleHeight - 8) / 2, width: textWidth * 0.55, height: 8)
                bar(x: max(0, width - priceWidth), y: center - 4, width: priceWidth, height: 8)
            }
        case .paragraph, .textBlock:
            let textStyle: UIFont.TextStyle = style == .paragraph ? .footnote : .body
            let pitch = UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: traitCollection).lineHeight
            let lineHeight = pitch * 0.56
            let widths: [CGFloat] = [0.96, 0.83, 0.91]
            for (index, y) in stride(from: (pitch - lineHeight) / 2, through: bounds.height - lineHeight, by: pitch).enumerated() {
                let fraction = y + pitch + lineHeight > bounds.height ? 0.56 : widths[index % widths.count]
                bar(y: y, width: width * fraction, height: lineHeight)
            }
        }
        let color = UIColor.label.withAlphaComponent(0.13)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shapes.frame = bounds
        shapes.path = path.cgPath
        shapes.fillColor = color.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }

    @objc private func reduceMotionChanged(_ notification: Notification) {
        updateAnimation()
    }

    private func updateAnimation() {
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else {
            shapes.removeAnimation(forKey: pulseKey)
            return
        }
        guard shapes.animation(forKey: pulseKey) == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.55
        pulse.toValue = 1
        pulse.duration = 0.85
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        shapes.add(pulse, forKey: pulseKey)
    }
}

@MainActor
final class LoadingSkeletonCell: UITableViewCell {
    static let reuseID = "loadingSkeleton"
    private static let padding: CGFloat = 12
    private let skeleton = LoadingSkeletonView()

    static func rowHeight(for style: LoadingSkeletonView.Style, traits: UITraitCollection) -> CGFloat {
        style.height(for: traits) + 2 * padding
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        skeleton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(skeleton)
        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            skeleton.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            skeleton.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            skeleton.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Self.padding),
            skeleton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Self.padding),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ style: LoadingSkeletonView.Style, label: String) {
        skeleton.style = style
        accessoryType = style == .disclosure ? .disclosureIndicator : .none
        isAccessibilityElement = !label.isEmpty
        accessibilityLabel = label
    }
}
