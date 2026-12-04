import SwiftUI
import UIKit
import RSCore

/// Kreslí obraz a mění doteky na myš/klávesnici.
struct ScreenUIView: UIViewRepresentable {
    @ObservedObject var engine: ScreenEngine

    func makeUIView(context: Context) -> ScreenTouchView {
        let v = ScreenTouchView()
        v.engine = engine
        return v
    }

    func updateUIView(_ v: ScreenTouchView, context: Context) {
        v.engine = engine
        v.image = engine.frame
        v.showCursor = engine.showCursor
        v.directTouch = engine.directTouch
        v.dragMode = engine.dragMode
        v.setNeedsDisplay()
    }
}

final class ScreenTouchView: UIView, UIGestureRecognizerDelegate {
    var engine: ScreenEngine?
    var image: CGImage? { didSet { setNeedsDisplay() } }
    var showCursor = true
    var directTouch = true
    var dragMode = false {
        didSet { if !dragMode { releaseDrag() } }
    }

    private var zoomScale: CGFloat = 1
    private var zoomCenter: CGPoint = .zero
    private var baseScale: CGFloat = 1
    private var panTranslation: CGPoint = .zero
    private var lastScrollPoint: CGPoint = .zero
    private var trackpadLast: CGPoint = .zero
    private var dragActive = false
    private var dragPointNorm: CGPoint = .zero

    private let tap1 = UITapGestureRecognizer()
    private let tap2 = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private let pan1 = UIPanGestureRecognizer()
    private let pan2 = UIPanGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let longPress = UILongPressGestureRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        contentMode = .redraw
        isMultipleTouchEnabled = true

        tap1.numberOfTouchesRequired = 1
        tap1.numberOfTapsRequired = 1
        tap2.numberOfTouchesRequired = 2
        tap2.numberOfTapsRequired = 1
        doubleTap.numberOfTouchesRequired = 1
        doubleTap.numberOfTapsRequired = 2
        tap1.require(toFail: doubleTap)

        pan1.minimumNumberOfTouches = 1
        pan1.maximumNumberOfTouches = 1
        pan2.minimumNumberOfTouches = 2
        pan2.maximumNumberOfTouches = 2
        pinch.delegate = self
        longPress.minimumPressDuration = 0.45
        longPress.numberOfTouchesRequired = 1

        [tap1, tap2, doubleTap, pan1, pan2, pinch, longPress].forEach {
            $0.delegate = self
            addGestureRecognizer($0)
        }
        tap1.addTarget(self, action: #selector(onTap1))
        tap2.addTarget(self, action: #selector(onTap2))
        doubleTap.addTarget(self, action: #selector(onDoubleTap))
        pan1.addTarget(self, action: #selector(onPan1(_:)))
        pan2.addTarget(self, action: #selector(onPan2(_:)))
        pinch.addTarget(self, action: #selector(onPinch(_:)))
        longPress.addTarget(self, action: #selector(onLongPress(_:)))
    }

    required init?(coder: NSCoder) { fatalError() }

    // ---------- geometrie ----------

    /// Obraz aspect-fit uvnitř bounds, se zoomem a posunem.
    private var imageRect: CGRect {
        guard let image, bounds.width > 0, bounds.height > 0 else { return .zero }
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        let fit = min(bounds.width / iw, bounds.height / ih)
        baseScale = fit
        let s = fit * zoomScale
        let w = iw * s, h = ih * s
        let cx = bounds.midX + zoomCenter.x
        let cy = bounds.midY + zoomCenter.y
        return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }

    private func normalize(_ p: CGPoint) -> CGPoint? {
        let r = imageRect
        guard r.width > 0 else { return nil }
        let nx = min(max((p.x - r.minX) / r.width, 0), 1)
        let ny = min(max((p.y - r.minY) / r.height, 0), 1)
        return CGPoint(x: nx, y: ny)
    }

    private func clampZoomCenter() {
        let r = imageRect
        let maxX = max(0, (r.width - bounds.width) / 2)
        let maxY = max(0, (r.height - bounds.height) / 2)
        zoomCenter.x = min(max(zoomCenter.x, -maxX), maxX)
        zoomCenter.y = min(max(zoomCenter.y, -maxY), maxY)
    }

    // ---------- kreslení ----------

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), let image else { return }
        let r = imageRect
        ctx.draw(image, in: r)
        // kurzor Macu (PNG v bodech → škálujeme na přenesený obraz)
        if showCursor, let png = engine?.cursorPNG, let cur = UIImage(data: png)?.cgImage,
           let pos = engine?.cursorPos {
            let pxPerPt = (r.width / CGFloat(image.width)) * 1.5 // body→pixely přibližně
            let cw = CGFloat(cur.width) * pxPerPt, ch = CGFloat(cur.height) * pxPerPt
            let cx = r.minX + pos.x * r.width
            let cy = r.minY + pos.y * r.height
            ctx.draw(cur, in: CGRect(x: cx, y: cy, width: cw, height: ch))
        }
    }

    // ---------- gesto: kliknutí ----------

    @objc private func onTap1(_ g: UITapGestureRecognizer) {
        guard let e = engine, let p = normalize(g.location(in: self)) else { return }
        e.cursorPos = p
        e.session.mouseButton(0, down: true, clicks: 1, x: Float(p.x), y: Float(p.y))
        e.session.mouseButton(0, down: false, clicks: 1, x: Float(p.x), y: Float(p.y))
        setNeedsDisplay()
    }

    @objc private func onDoubleTap(_ g: UITapGestureRecognizer) {
        guard let e = engine, let p = normalize(g.location(in: self)) else { return }
        e.cursorPos = p
        e.session.mouseButton(0, down: true, clicks: 2, x: Float(p.x), y: Float(p.y))
        e.session.mouseButton(0, down: false, clicks: 2, x: Float(p.x), y: Float(p.y))
        setNeedsDisplay()
    }

    @objc private func onTap2(_ g: UITapGestureRecognizer) {
        guard let e = engine, let p = normalize(g.location(in: self)) else { return }
        e.cursorPos = p
        e.session.mouseButton(1, down: true, clicks: 1, x: Float(p.x), y: Float(p.y))
        e.session.mouseButton(1, down: false, clicks: 1, x: Float(p.x), y: Float(p.y))
        setNeedsDisplay()
    }

    // ---------- gesto: posun / tažení ----------

    @objc private func onPan1(_ g: UIPanGestureRecognizer) {
        guard let e = engine else { return }
        let p = g.location(in: self)
        if dragActive {
            // tažení s drženým levým tlačítkem (zapnuté long-pressem nebo dragMode)
            if g.state == .ended || g.state == .cancelled {
                if let n = normalize(p) {
                    e.session.mouseButton(0, down: false, clicks: 1, x: Float(n.x), y: Float(n.y))
                }
                dragActive = false
            } else if let n = normalize(p) {
                e.cursorPos = n
                dragPointNorm = n
                e.session.mouseMove(x: Float(n.x), y: Float(n.y))
                setNeedsDisplay()
            }
            return
        }

        switch g.state {
        case .began:
            if dragMode {
                // v režimu tažení začni držet levé tlačítko hned
                guard let n = normalize(p) else { return }
                dragActive = true
                dragPointNorm = n
                e.cursorPos = n
                e.session.mouseButton(0, down: true, clicks: 1, x: Float(n.x), y: Float(n.y))
            } else {
                trackpadLast = p
            }
        case .changed:
            if directTouch {
                if let n = normalize(p) {
                    e.cursorPos = n
                    e.session.mouseMove(x: Float(n.x), y: Float(n.y))
                    setNeedsDisplay()
                }
            } else {
                let dx = (p.x - trackpadLast.x) * 2.0 / max(1, imageRect.width)
                let dy = (p.y - trackpadLast.y) * 2.0 / max(1, imageRect.height)
                e.cursorPos = CGPoint(x: min(max(e.cursorPos.x + dx, 0), 1),
                                      y: min(max(e.cursorPos.y + dy, 0), 1))
                e.session.mouseMove(x: Float(e.cursorPos.x), y: Float(e.cursorPos.y))
                trackpadLast = p
                setNeedsDisplay()
            }
        default:
            break
        }
    }

    private func releaseDrag() {
        guard dragActive, let e = engine else { return }
        e.session.mouseButton(0, down: false, clicks: 1,
                              x: Float(dragPointNorm.x), y: Float(dragPointNorm.y))
        dragActive = false
    }

    @objc private func onLongPress(_ g: UILongPressGestureRecognizer) {
        guard let e = engine else { return }
        let p = g.location(in: self)
        switch g.state {
        case .began:
            guard !dragActive, pan1.state != .changed, let n = normalize(p) else { return }
            pan1.isEnabled = false // při držení tlačítka už neposírej pohyb dvojnásobně
            dragActive = true
            dragPointNorm = n
            e.cursorPos = n
            e.session.mouseButton(0, down: true, clicks: 1, x: Float(n.x), y: Float(n.y))
            e.session.mouseMove(x: Float(n.x), y: Float(n.y))
            setNeedsDisplay()
        case .changed:
            if let n = normalize(p) {
                dragPointNorm = n
                e.cursorPos = n
                e.session.mouseMove(x: Float(n.x), y: Float(n.y))
                setNeedsDisplay()
            }
        case .ended, .cancelled:
            pan1.isEnabled = true
            if dragActive {
                if let n = normalize(p) {
                    e.session.mouseButton(0, down: false, clicks: 1, x: Float(n.x), y: Float(n.y))
                }
                dragActive = false
            }
        default:
            break
        }
    }

    /// Dvoupalcové tažení = kolečko (fallback i na scrollování), se zoom>1 posun obrazu.
    @objc private func onPan2(_ g: UIPanGestureRecognizer) {
        guard let e = engine else { return }
        let p = g.location(in: self)
        switch g.state {
        case .began:
            lastScrollPoint = p
        case .changed:
            if zoomScale > 1.01 {
                let t = g.translation(in: self)
                zoomCenter.x += t.x - panTranslation.x
                zoomCenter.y += t.y - panTranslation.y
                panTranslation = t
                clampZoomCenter()
                setNeedsDisplay()
            } else {
                let dyPoints: CGFloat = p.y - lastScrollPoint.y
                lastScrollPoint = p
                // ~35 bodů = jeden zub kolečka (120 unit)
                let units = Int((dyPoints * 120.0 / 35.0).rounded())
                if units != 0 {
                    let clamped = max(-30_000, min(30_000, units))
                    e.session.scroll(dy: Int16(clamped))
                }
            }
        case .ended, .cancelled:
            panTranslation = .zero
        default:
            break
        }
    }

    @objc private func onPinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            pinchBase = zoomScale
        case .changed:
            zoomScale = min(max(pinchBase * g.scale, 1), 5)
            clampZoomCenter()
            setNeedsDisplay()
        default:
            break
        }
    }

    private var pinchBase: CGFloat = 1

    // ---------- koordinace gest ----------

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if g is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer { return true }
        if (g is UILongPressGestureRecognizer && other is UIPanGestureRecognizer)
            || (g is UIPanGestureRecognizer && other is UILongPressGestureRecognizer) { return true }
        return false
    }

}