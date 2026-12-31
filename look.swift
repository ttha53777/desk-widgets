import AppKit

/// The notch's size and where it sits. `y` below zero is above the screen.
struct Shape: Equatable {
    var w: CGFloat, h: CGFloat = 32, r: CGFloat = 13, y: CGFloat = 0, open = false
    static let open = Shape(w: 520, h: 152, r: 38, open: true)
}

/// Everything the graphics system can draw and animate by itself: the black outline, the line along the edge and the music bars.
/// The web page in the middle only has the words and buttons.
final class NotchLook: NSView {
    static let size = NSSize(width: 560, height: 164)
    private let outline = CAShapeLayer(), track = CAShapeLayer(), fill = CAShapeLayer(), knob = CAShapeLayer(), bars = CALayer()
    private let front = Untouchable()
    private(set) var shape = Shape(w: 134)
    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(page: NSView) {
        let all = NSRect(origin: .zero, size: NotchLook.size)
        super.init(frame: all)
        wantsLayer = true; layer?.backgroundColor = .black
        for v in [page, front] { v.wantsLayer = true; v.frame = all; addSubview(v) }

        for l in [track, fill] { l.fillColor = nil; l.lineCap = .round; l.opacity = 0; l.lineWidth = 1.8 }
        track.strokeColor = .white; fill.strokeEnd = 0; fill.shadowOffset = .zero; fill.shadowRadius = 4
        knob.path = CGPath(ellipseIn: CGRect(x: -6, y: -6, width: 12, height: 12), transform: nil); knob.fillColor = .white; knob.opacity = 0
        bars.bounds = CGRect(x: 0, y: 0, width: 20, height: 14); bars.anchorPoint = CGPoint(x: 0, y: 1); bars.opacity = 0
        for i in 0..<5 {
            let b = CALayer(); b.frame = CGRect(x: CGFloat(i) * 4.35, y: 0, width: 2.6, height: 14); b.cornerRadius = 1.3
            b.setValue(0.22, forKeyPath: "transform.scale.y"); bars.addSublayer(b)
        }
        for l in [track, fill, bars, knob] { front.layer?.addSublayer(l) }
        layer?.mask = outline
        for (l, k, v) in targets(shape) { l.setValue(v, forKey: k) }
        setScale(2)
    }
    required init?(coder: NSCoder) { fatalError() }
    func setScale(_ s: CGFloat) { for l in [outline, track, fill, knob, bars] + (bars.sublayers ?? []) { l.contentsScale = s } }

    // MARK: Shape
    /// The outline, with the small curves where it meets the top of the screen.
    static func path(_ s: Shape) -> CGPath {
        let W = size.width, H = size.height, l = (W - s.w) / 2, m = (W + s.w) / 2, t = H - s.y, b = t - s.h, r = s.r, e: CGFloat = 9, k: CGFloat = 0.36, p = CGMutablePath()
        p.move(to: CGPoint(x: l - e, y: t + 20)); p.addLine(to: CGPoint(x: l - e, y: t))
        p.addCurve(to: CGPoint(x: l, y: t - e), control1: CGPoint(x: l - e * 0.45, y: t), control2: CGPoint(x: l, y: t - e * 0.45))
        p.addLine(to: CGPoint(x: l, y: b + r))
        p.addCurve(to: CGPoint(x: l + r, y: b), control1: CGPoint(x: l, y: b + r * k), control2: CGPoint(x: l + r * k, y: b))
        p.addLine(to: CGPoint(x: m - r, y: b))
        p.addCurve(to: CGPoint(x: m, y: b + r), control1: CGPoint(x: m - r * k, y: b), control2: CGPoint(x: m, y: b + r * k))
        p.addLine(to: CGPoint(x: m, y: t - e))
        p.addCurve(to: CGPoint(x: m + e, y: t), control1: CGPoint(x: m, y: t - e * 0.45), control2: CGPoint(x: m + e * 0.45, y: t))
        p.addLine(to: CGPoint(x: m + e, y: t + 20)); p.closeSubpath()
        return p
    }
    /// The line just inside the bottom edge, from the left corner to the right one.
    static func edge(_ s: Shape) -> CGPath {
        let i: CGFloat = s.open ? 4.9 : 1.5, l = (size.width - s.w) / 2 + i, m = (size.width + s.w) / 2 - i, b = size.height - s.y - s.h + i, q = s.r - i, k: CGFloat = 0.36, p = CGMutablePath()
        p.move(to: CGPoint(x: l, y: b + q))
        p.addCurve(to: CGPoint(x: l + q, y: b), control1: CGPoint(x: l, y: b + q * k), control2: CGPoint(x: l + q * k, y: b))
        p.addLine(to: CGPoint(x: m - q, y: b))
        p.addCurve(to: CGPoint(x: m, y: b + q), control1: CGPoint(x: m - q * k, y: b), control2: CGPoint(x: m, y: b + q * k))
        return p
    }
    private func targets(_ s: Shape) -> [(CALayer, String, Any)] {
        let line = NotchLook.edge(s), out = NotchLook.path(s), width: CGFloat = s.open ? 3 : 1.8, tall = s.h > 40
        let at = CGPoint(x: (NotchLook.size.width + s.w) / 2 - (tall ? 42 : 33), y: NotchLook.size.height - s.y - (tall ? 31 : 9))
        return [(outline, "path", out), (track, "path", line), (fill, "path", line), (track, "lineWidth", width), (fill, "lineWidth", width), (bars, "position", at)]
    }
    func morph(to s: Shape) {
        guard s != shape else { return }
        shape = s
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (l, k, v) in targets(s) {
            let a = CASpringAnimation(keyPath: k)
            a.fromValue = (l.presentation() ?? l).value(forKey: k)   // from wherever it is, so reversing halfway stays smooth
            a.toValue = v; a.stiffness = s.open ? 560 : 700; a.damping = s.open ? 41 : 52; a.duration = a.settlingDuration
            l.setValue(v, forKey: k)
            if !still { l.add(a, forKey: k) }
        }
        fill.shadowOpacity = s.open ? 0.9 : 0
        CATransaction.commit()
    }

    // MARK: Edge line and music bars
    func line(shown: Bool, color: CGColor) {
        track.opacity = shown ? 0.15 : 0; fill.opacity = shown ? 1 : 0
        fill.strokeColor = color; fill.shadowColor = color
    }
    func progress(_ f: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fill.removeAnimation(forKey: "sweep"); fill.strokeEnd = min(1, max(0, f)); fill.isHidden = f <= 0.002
        CATransaction.commit()
    }
    func sweep() {
        progress(1)
        let a = CABasicAnimation(keyPath: "strokeEnd")
        a.fromValue = 0; a.toValue = 1; a.duration = 0.7; a.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.15, 1)
        if !still { fill.add(a, forKey: "sweep") }
    }
    /// The handle that shows up when you touch the line. The spot is measured from the top left, like in the page.
    func handle(_ at: CGPoint?) {
        knob.opacity = at == nil ? 0 : 1
        guard shape.open else { return }
        track.lineWidth = at == nil ? 3 : 5; fill.lineWidth = track.lineWidth
        guard let at else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        knob.position = CGPoint(x: at.x, y: NotchLook.size.height - at.y); CATransaction.commit()
    }
    private var dancing = false
    func music(shown: Bool, playing: Bool, color: CGColor) {
        bars.opacity = shown ? 1 : 0
        for b in bars.sublayers ?? [] { b.backgroundColor = color }
        let dance = shown && playing && !still
        guard dance != dancing else { return }
        dancing = dance
        for (i, b) in (bars.sublayers ?? []).enumerated() {
            guard dance else { b.removeAnimation(forKey: "dance"); continue }
            let a = CABasicAnimation(keyPath: "transform.scale.y")
            a.fromValue = 0.22; a.toValue = 1; a.duration = [0.9, 0.62, 0.78, 0.55, 0.95][i]; a.autoreverses = true; a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); a.isRemovedOnCompletion = false
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 20, preferred: 15)   // plenty for bars this small
            b.add(a, forKey: "dance")
        }
    }
}

/// Lets every click through to the page below.
final class Untouchable: NSView { override func hitTest(_ p: NSPoint) -> NSView? { nil } }
