import Foundation
import CoreGraphics
import ImageIO

/// Složí obraz z celých JPEG snímků a záplat (MsgType.Frame / FramePatch).
/// Používá jen CoreGraphics → funkční na iOS i macOS. Není thread-safe –
/// používejte z jednoho vlákna (přijímací smyčka).
public final class FrameCompositor {
    private var ctx: CGContext?
    public private(set) var width: Int = 0
    public private(set) var height: Int = 0
    /// Rozměr obrazu se změnil (klient má přeuložit zobrazení).
    public private(set) var sizeChanged = false

    public init() {}

    private static func decodeJpeg(_ data: Data) -> CGImage? {
        let src = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary)
        guard let src else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    private static func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private func ensureContext(width w: Int, height h: Int) {
        if ctx == nil || width != w || height != h {
            ctx = Self.makeContext(width: w, height: h)
            width = w
            height = h
            sizeChanged = true
        } else {
            sizeChanged = false
        }
    }

    /// Celý JPEG snímek (MsgType.Frame) – nahradí celý obraz.
    @discardableResult
    public func applyFullFrame(_ jpeg: Data) -> Bool {
        guard let img = Self.decodeJpeg(jpeg), img.width > 0, img.height > 0 else { return false }
        let newCtx = Self.makeContext(width: img.width, height: img.height)
        guard let newCtx else { return false }
        newCtx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        let changed = (ctx == nil || width != img.width || height != img.height)
        ctx = newCtx
        width = img.width
        height = img.height
        sizeChanged = changed
        return true
    }

    /// Záplata (MsgType.FramePatch): překresli jen změněné obdélníky.
    /// `reset` = klient má začít od prázdného obrazu dané velikosti.
    @discardableResult
    public func applyPatch(_ patch: (width: Int, height: Int, reset: Bool, rects: [Bin.PatchRect])) -> Bool {
        guard patch.width > 0, patch.height > 0 else { return false }
        if patch.reset || ctx == nil || width != patch.width || height != patch.height {
            // nový základ: vyžádej si celý obraz – zatím nech prázdné plátno správné velikosti
            ensureContext(width: patch.width, height: patch.height)
            if patch.reset {
                ctx?.clear(CGRect(x: 0, y: 0, width: patch.width, height: patch.height))
            }
        }
        guard let ctx else { return false }
        for rect in patch.rects {
            guard let img = Self.decodeJpeg(rect.jpeg),
                  rect.x >= 0, rect.y >= 0, rect.w > 0, rect.h > 0,
                  rect.x + rect.w <= width, rect.y + rect.h <= height else { continue }
            // server posílá souřadnice s počátkem vlevo nahoře, CGContext má počátek vlevo dole
            ctx.draw(img, in: CGRect(x: rect.x, y: height - rect.y - rect.h, width: rect.w, height: rect.h))
        }
        return true
    }

    /// Aktuální složený obraz (kopie pro zobrazení).
    public func currentImage() -> CGImage? {
        ctx?.makeImage()
    }

    public func reset() {
        ctx = nil
        width = 0
        height = 0
        sizeChanged = false
    }
}
