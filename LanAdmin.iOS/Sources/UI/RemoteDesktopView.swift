import SwiftUI
import UIKit

final class RemoteDesktopCanvasUIView: UIView {
    var touchMode: Int = 0 { didSet { setNeedsDisplay() } } // 0 = Native Windows Touch, 1 = Trackpad Pointer
    var onNativeTouch: ((String, Double, Double, Int) -> Void)?
    var onMouseEvent: ((Int, Int, Double, Double, Int) -> Void)?

    private let bufferLock = NSLock()
    private var fbWidth = 0
    private var fbHeight = 0
    private var fbBytes: [UInt8] = []
    private var cachedImage: CGImage?

    private var zoomScale: CGFloat = 1.0
    private var panX: CGFloat = 0.0
    private var panY: CGFloat = 0.0
    private var displayedRect: CGRect = .zero

    private var cursorNormX: Double = 0.5
    private var cursorNormY: Double = 0.5

    // Gesture state
    private var nativeTouchActive = false
    private var lastMoveTime: CFTimeInterval = 0
    private var multiTouchActive = false
    private var pinchStartDist: CGFloat = 1
    private var pinchStartScale: CGFloat = 1
    private var lastTwoCenter: CGPoint = .zero
    private var multiStartTime: CFTimeInterval = 0
    private var multiMoved: CGFloat = 0

    // Trackpad state
    private var tpDownPoint: CGPoint = .zero
    private var tpLastPoint: CGPoint = .zero
    private var tpDownTime: CFTimeInterval = 0
    private var tpMoved: CGFloat = 0
    private var tpLastTapTime: CFTimeInterval = 0
    private var tpDragging = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func resetZoom() {
        zoomScale = 1.0
        panX = 0.0
        panY = 0.0
        setNeedsDisplay()
    }

    func applyFrame(_ sf: ScreenFrameData) {
        switch sf.format {
        case 4:
            // 64x64 lossless 4:4:4 dirty tiles Zlib
            let maxOut = max(sf.width * sf.height * 4 + 65536, 4 * 1024 * 1024)
            guard let unpacked = ZlibHelper.decompress(sf.imageData, maxOutputSize: maxOut), unpacked.count >= 2 else { return }
            applyDirtyTiles(width: sf.width, height: sf.height, data: unpacked)
        case 3:
            // Full lossless 4:4:4 RGBA Zlib
            let needed = sf.width * sf.height * 4
            guard needed > 0, let rgba = ZlibHelper.decompress(sf.imageData, maxOutputSize: needed + 1024), rgba.count >= needed else { return }
            applyFullRgba(width: sf.width, height: sf.height, data: rgba)
        default:
            // JPEG
            guard let uiImg = UIImage(data: sf.imageData), let cg = uiImg.cgImage else { return }
            applyFullCGImage(cg)
        }
    }

    private func ensureFramebufferLocked(w: Int, h: Int) {
        if fbWidth == w && fbHeight == h && fbBytes.count == w * h * 4 { return }
        fbWidth = w
        fbHeight = h
        fbBytes = [UInt8](repeating: 0, count: w * h * 4)
    }

    private func rebuildCGImageLocked() {
        guard fbWidth > 0, fbHeight > 0, fbBytes.count >= fbWidth * fbHeight * 4 else { return }
        let bytesPerRow = fbWidth * 4
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        let data = Data(fbBytes)
        if let provider = CGDataProvider(data: data as CFData) {
            cachedImage = CGImage(
                width: fbWidth,
                height: fbHeight,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        }
    }

    private func applyFullRgba(width: Int, height: Int, data: Data) {
        bufferLock.lock()
        ensureFramebufferLocked(w: width, h: height)
        data.copyBytes(to: &fbBytes, count: min(fbBytes.count, data.count))
        rebuildCGImageLocked()
        bufferLock.unlock()
        DispatchQueue.main.async { self.setNeedsDisplay() }
    }

    private func applyFullCGImage(_ cg: CGImage) {
        let w = cg.width
        let h = cg.height
        guard w > 0, h > 0 else { return }
        bufferLock.lock()
        ensureFramebufferLocked(w: w, h: h)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        fbBytes.withUnsafeMutableBytes { rawBuf in
            if let ctx = CGContext(
                data: rawBuf.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) {
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        cachedImage = cg
        bufferLock.unlock()
        DispatchQueue.main.async { self.setNeedsDisplay() }
    }

    private func applyDirtyTiles(width: Int, height: Int, data: Data) {
        bufferLock.lock()
        ensureFramebufferLocked(w: width, h: height)
        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let totalLen = data.count
            let tileCount = (Int(ptr[0]) << 8) | Int(ptr[1])
            var pos = 2
            var applied = 0
            while applied < tileCount && pos + 8 <= totalLen {
                let x = (Int(ptr[pos]) << 8) | Int(ptr[pos + 1])
                let y = (Int(ptr[pos + 2]) << 8) | Int(ptr[pos + 3])
                let tw = (Int(ptr[pos + 4]) << 8) | Int(ptr[pos + 5])
                let th = (Int(ptr[pos + 6]) << 8) | Int(ptr[pos + 7])
                pos += 8
                let byteLen = tw * th * 4
                if tw <= 0 || th <= 0 || tw > 64 || th > 64 || pos + byteLen > totalLen { break }
                let rowBytes = tw * 4
                for row in 0..<th {
                    let dstY = y + row
                    if dstY >= height { break }
                    let dstOff = (dstY * width + x) * 4
                    let srcOff = pos + row * rowBytes
                    let copyLen = min(rowBytes, (width - x) * 4)
                    if copyLen > 0 && dstOff + copyLen <= fbBytes.count {
                        for b in 0..<copyLen {
                            fbBytes[dstOff + b] = ptr[srcOff + b]
                        }
                    }
                }
                pos += byteLen
                applied += 1
            }
        }
        rebuildCGImageLocked()
        bufferLock.unlock()
        DispatchQueue.main.async { self.setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fill(bounds)

        bufferLock.lock()
        let img = cachedImage
        let bw = CGFloat(fbWidth)
        let bh = CGFloat(fbHeight)
        bufferLock.unlock()

        guard let cgImg = img, bw > 0, bh > 0, bounds.width > 0, bounds.height > 0 else { return }

        let baseScale = min(bounds.width / bw, bounds.height / bh)
        let totalScale = baseScale * zoomScale
        let sw = bw * totalScale
        let sh = bh * totalScale
        let left = (bounds.width - sw) / 2.0 + panX
        let top = (bounds.height - sh) / 2.0 + panY
        displayedRect = CGRect(x: left, y: top, width: sw, height: sh)

        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        let flippedRect = CGRect(x: left, y: bounds.height - top - sh, width: sw, height: sh)
        ctx.interpolationQuality = abs(totalScale - 1.0) < 0.01 ? .none : .high
        ctx.draw(cgImg, in: flippedRect)
        ctx.restoreGState()

        if touchMode == 1 {
            let cx = left + CGFloat(cursorNormX) * sw
            let cy = top + CGFloat(cursorNormY) * sh
            let path = UIBezierPath()
            path.move(to: CGPoint(x: cx, y: cy))
            path.addLine(to: CGPoint(x: cx, y: cy + 18))
            path.addLine(to: CGPoint(x: cx + 5, y: cy + 13))
            path.addLine(to: CGPoint(x: cx + 9, y: cy + 19))
            path.addLine(to: CGPoint(x: cx + 12, y: cy + 17))
            path.addLine(to: CGPoint(x: cx + 8, y: cy + 11.5))
            path.addLine(to: CGPoint(x: cx + 13.5, y: cy + 11.5))
            path.close()
            UIColor.white.setFill()
            UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1).setStroke()
            path.lineWidth = 1.6
            path.fill()
            path.stroke()
        }
    }

    private func clampPan() {
        let bw = CGFloat(max(fbWidth, 1))
        let bh = CGFloat(max(fbHeight, 1))
        let baseScale = min(bounds.width / bw, bounds.height / bh)
        let sw = bw * baseScale * zoomScale
        let sh = bh * baseScale * zoomScale
        let maxX = max(0, (sw - bounds.width) / 2.0)
        let maxY = max(0, (sh - bounds.height) / 2.0)
        panX = min(max(panX, -maxX), maxX)
        panY = min(max(panY, -maxY), maxY)
    }

    private func viewToNormalized(_ pt: CGPoint) -> (Double, Double) {
        guard displayedRect.width > 1, displayedRect.height > 1 else {
            return (Double(pt.x / max(bounds.width, 1)), Double(pt.y / max(bounds.height, 1)))
        }
        let nx = Double((pt.x - displayedRect.minX) / displayedRect.width)
        let ny = Double((pt.y - displayedRect.minY) / displayedRect.height)
        return (min(max(nx, 0.0), 1.0), min(max(ny, 0.0), 1.0))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let all = Array(event?.allTouches ?? touches)
        let now = CACurrentMediaTime()
        if all.count >= 2 {
            if nativeTouchActive {
                nativeTouchActive = false
                onNativeTouch?("win_touch_cancel", 0, 0, 0)
            }
            if tpDragging {
                tpDragging = false
                onMouseEvent?(2, 1, cursorNormX, cursorNormY, 0)
            }
            multiTouchActive = true
            multiStartTime = now
            multiMoved = 0
            let p0 = all[0].location(in: self)
            let p1 = all[1].location(in: self)
            pinchStartDist = max(hypot(p1.x - p0.x, p1.y - p0.y), 1)
            pinchStartScale = zoomScale
            lastTwoCenter = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
            return
        }

        multiTouchActive = false
        guard let t = touches.first else { return }
        let pt = t.location(in: self)
        let (nx, ny) = viewToNormalized(pt)

        if touchMode == 0 {
            cursorNormX = nx
            cursorNormY = ny
            nativeTouchActive = true
            lastMoveTime = now
            onNativeTouch?("win_touch_down", nx, ny, 0)
        } else {
            tpDownPoint = pt
            tpLastPoint = pt
            tpDownTime = now
            tpMoved = 0
            if now - tpLastTapTime < 0.42 {
                tpDragging = true
                onMouseEvent?(1, 1, cursorNormX, cursorNormY, 0)
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let all = Array(event?.allTouches ?? touches)
        let now = CACurrentMediaTime()
        if all.count >= 2 {
            let p0 = all[0].location(in: self)
            let p1 = all[1].location(in: self)
            let dist = max(hypot(p1.x - p0.x, p1.y - p0.y), 1)
            let center = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
            let dx = center.x - lastTwoCenter.x
            let dy = center.y - lastTwoCenter.y
            lastTwoCenter = center
            multiMoved += hypot(dx, dy)

            let ratio = dist / pinchStartDist
            if abs(ratio - 1.0) > 0.04 {
                zoomScale = min(max(pinchStartScale * ratio, 1.0), 4.0)
            }
            if zoomScale > 1.03 {
                panX += dx
                panY += dy
                clampPan()
                setNeedsDisplay()
            } else if touchMode == 1 && abs(dy) > 2 {
                onMouseEvent?(3, 0, cursorNormX, cursorNormY, Int(dy * 6))
            }
            return
        }

        if multiTouchActive { return }
        guard let t = touches.first else { return }
        let pt = t.location(in: self)

        if touchMode == 0 && nativeTouchActive {
            if now - lastMoveTime >= 0.008 {
                lastMoveTime = now
                let (nx, ny) = viewToNormalized(pt)
                cursorNormX = nx
                cursorNormY = ny
                onNativeTouch?("win_touch_move", nx, ny, 0)
            }
        } else if touchMode == 1 {
            let dx = pt.x - tpLastPoint.x
            let dy = pt.y - tpLastPoint.y
            tpLastPoint = pt
            tpMoved += hypot(dx, dy)
            cursorNormX = min(max(cursorNormX + Double(dx / max(displayedRect.width, 1)) * 1.35, 0), 1)
            cursorNormY = min(max(cursorNormY + Double(dy / max(displayedRect.height, 1)) * 1.35, 0), 1)
            if now - lastMoveTime >= 0.014 {
                lastMoveTime = now
                onMouseEvent?(0, 0, cursorNormX, cursorNormY, 0)
            }
            setNeedsDisplay()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let now = CACurrentMediaTime()
        let remaining = (event?.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled }
        if multiTouchActive {
            if remaining.isEmpty {
                if multiMoved < 16 && (now - multiStartTime) < 0.28 {
                    onMouseEvent?(1, 2, cursorNormX, cursorNormY, 0)
                    onMouseEvent?(2, 2, cursorNormX, cursorNormY, 0)
                }
                multiTouchActive = false
            }
            return
        }
        guard let t = touches.first else { return }
        let (nx, ny) = viewToNormalized(t.location(in: self))

        if touchMode == 0 && nativeTouchActive {
            nativeTouchActive = false
            cursorNormX = nx
            cursorNormY = ny
            onNativeTouch?("win_touch_up", nx, ny, 0)
        } else if touchMode == 1 {
            if tpDragging {
                tpDragging = false
                tpLastTapTime = 0
                onMouseEvent?(2, 1, cursorNormX, cursorNormY, 0)
            } else if tpMoved < 14 && (now - tpDownTime) < 0.35 {
                onMouseEvent?(1, 1, cursorNormX, cursorNormY, 0)
                onMouseEvent?(2, 1, cursorNormX, cursorNormY, 0)
                tpLastTapTime = now
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if nativeTouchActive {
            nativeTouchActive = false
            onNativeTouch?("win_touch_cancel", 0, 0, 0)
        }
        if tpDragging {
            tpDragging = false
            onMouseEvent?(2, 1, cursorNormX, cursorNormY, 0)
        }
    }
}

struct RemoteDesktopRepresentable: UIViewRepresentable {
    @ObservedObject var client: RemoteSessionClient
    var touchMode: Int
    var resetZoomToken: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RemoteDesktopCanvasUIView {
        let v = RemoteDesktopCanvasUIView()
        v.touchMode = touchMode
        v.onNativeTouch = { [weak client] action, x, y, pid in
            client?.sendNativeTouch(action: action, xNorm: x, yNorm: y, pointerId: pid)
        }
        v.onMouseEvent = { [weak client] act, btn, x, y, wheel in
            client?.sendMouse(action: act, button: btn, xNorm: x, yNorm: y, wheelDelta: wheel)
        }
        client.onScreenFrame = { [weak v] sf in
            v?.applyFrame(sf)
        }
        return v
    }

    func updateUIView(_ uiView: RemoteDesktopCanvasUIView, context: Context) {
        uiView.touchMode = touchMode
        if context.coordinator.lastResetToken != resetZoomToken {
            context.coordinator.lastResetToken = resetZoomToken
            uiView.resetZoom()
        }
    }

    final class Coordinator {
        var lastResetToken: Int = 0
    }
}
