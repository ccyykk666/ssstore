import UIKit

@MainActor
final class LoadingSkeletonView: UIView {
    enum Style: Equatable {
        case line, detail, app, product, paragraph, control

        var height: CGFloat {
            switch self {
            case .line: 20
            case .detail, .control: 34
            case .app: 46
            case .product: 52
            case .paragraph: 66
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
            view.setNeedsLayout()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged(_:)),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: style.height) }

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
        case .detail:
            bar(y: center - 13, width: width * 0.64, height: 11)
            bar(y: center + 5, width: width * 0.42, height: 8)
        case .app, .product:
            let size = style == .app ? CGFloat(46) : 52
            let textStart = size + 14
            bar(y: center - size / 2, width: size, height: size, radius: 10)
            bar(x: textStart, y: center - 12, width: (width - textStart) * 0.68, height: 11)
            bar(x: textStart, y: center + 6, width: (width - textStart) * 0.44, height: 8)
        case .paragraph:
            let pitch = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection).lineHeight
            let lineHeight = pitch * 0.56
            let widths: [CGFloat] = [0.96, 0.83, 0.91, 0.56]
            for (index, y) in stride(from: (pitch - lineHeight) / 2, through: bounds.height - lineHeight, by: pitch).enumerated() {
                bar(y: y, width: width * widths[index % widths.count], height: lineHeight)
            }
        case .control:
            bar(y: center - 7, width: width, height: 5, radius: 2.5)
            bar(y: center + 3, width: width * 0.65, height: 5, radius: 2.5)
        }
        let color = style == .control ? UIColor.white.withAlphaComponent(0.8) : UIColor.label.withAlphaComponent(0.13)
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
    private static let padding: CGFloat = 11
    private let skeleton = LoadingSkeletonView()

    static func rowHeight(for style: LoadingSkeletonView.Style) -> CGFloat {
        style.height + 2 * padding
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
        isAccessibilityElement = !label.isEmpty
        accessibilityLabel = label
    }
}
