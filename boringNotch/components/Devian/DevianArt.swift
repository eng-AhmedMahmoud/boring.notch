//
//  DevianArt.swift
//  boringNotch
//
//  Devian's images, decoded once per screen scale and reused: sprite frames
//  and props from the asset catalog, glyphs drawn from SF Symbols and text.
//

import AppKit

@MainActor
enum DevianArt {
    /// Devya silver (#D6DCE4), the accent devya.dev uses for Devian.
    static let silver = NSColor(srgbRed: 214 / 255, green: 220 / 255, blue: 228 / 255, alpha: 1)

    private static var cache: [String: CGImage] = [:]

    static func frame(_ ref: DevianFrameRef, scale: CGFloat) -> CGImage? {
        catalogImage(ref.imageName, size: NSSize(width: 26, height: 32), scale: scale)
    }

    static func prop(_ prop: DevianProp, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
        switch prop {
        case .keyboard:
            let size = CGSize(width: 14, height: 5)
            return catalogImage("Devian/prop_keyboard", size: size, scale: scale).map { ($0, size) }
        case .lantern:
            let size = CGSize(width: 7, height: 11)
            return catalogImage("Devian/prop_lantern", size: size, scale: scale).map { ($0, size) }
        case .coffee:
            let size = CGSize(width: 8, height: 7)
            return symbol("cup.and.saucer.fill", size: size, scale: scale).map { ($0, size) }
        }
    }

    static func glyph(_ glyph: DevianGlyph, size: CGFloat, scale: CGFloat) -> CGImage? {
        let box = CGSize(width: size, height: size)
        switch glyph {
        case .z: return text("z", size: box, scale: scale)
        case .alert: return text("!", size: box, scale: scale)
        case .question: return text("?", size: box, scale: scale)
        case .ellipsis: return text("…", size: box, scale: scale)
        case .asterisk: return text("*", size: box, scale: scale)
        case .code: return text("</>", size: CGSize(width: size * 1.8, height: size), scale: scale)
        case .heart: return symbol("heart.fill", size: box, scale: scale)
        case .sparkle: return symbol("sparkle", size: box, scale: scale)
        case .note: return symbol("music.note", size: box, scale: scale)
        case .moon: return symbol("moon.stars.fill", size: box, scale: scale)
        case .sunrise: return symbol("sunrise.fill", size: box, scale: scale)
        case .bolt: return symbol("bolt.fill", size: box, scale: scale)
        case .popper: return symbol("party.popper.fill", size: box, scale: scale)
        case .sun: return symbol("sun.max.fill", size: box, scale: scale)
        case .star: return symbol("star.fill", size: box, scale: scale)
        case .steam: return steam(size: CGSize(width: size * 0.5, height: size), scale: scale)
        }
    }

    /// Point size of a glyph image (the code glyph is wider).
    static func glyphSize(_ glyph: DevianGlyph, size: CGFloat) -> CGSize {
        switch glyph {
        case .code: CGSize(width: size * 1.8, height: size)
        case .steam: CGSize(width: size * 0.5, height: size)
        default: CGSize(width: size, height: size)
        }
    }

    static func flush() {
        cache.removeAll()
    }

    // MARK: Rendering

    private static func catalogImage(_ name: String, size: NSSize, scale: CGFloat) -> CGImage? {
        let key = "\(name)@\(scale)"
        if let cached = cache[key] { return cached }
        guard let image = NSImage(named: name) else { return nil }
        var rect = NSRect(origin: .zero, size: size)
        let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: AffineTransform(scale: scale)])
        cache[key] = cg
        return cg
    }

    private static func symbol(_ name: String, size: CGSize, scale: CGFloat) -> CGImage? {
        let key = "sf:\(name):\(size.width)x\(size.height)@\(scale)"
        if let cached = cache[key] { return cached }
        let config = NSImage.SymbolConfiguration(pointSize: size.height * 0.85, weight: .bold)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else {
            return nil
        }
        let image = render(size: size, scale: scale) { rect in
            let fit = base.size
            let ratio = min(rect.width / fit.width, rect.height / fit.height, 1)
            let drawn = CGSize(width: fit.width * ratio, height: fit.height * ratio)
            base.draw(in: CGRect(x: (rect.width - drawn.width) / 2, y: (rect.height - drawn.height) / 2,
                                 width: drawn.width, height: drawn.height))
            silver.set()
            rect.fill(using: .sourceAtop)
        }
        cache[key] = image
        return image
    }

    private static func text(_ string: String, size: CGSize, scale: CGFloat) -> CGImage? {
        let key = "txt:\(string):\(size.width)x\(size.height)@\(scale)"
        if let cached = cache[key] { return cached }
        let base = NSFont.systemFont(ofSize: size.height * 0.9, weight: .heavy)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: base.pointSize) } ?? base
        let attributed = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: silver])
        let image = render(size: size, scale: scale) { rect in
            let bounds = attributed.size()
            attributed.draw(at: CGPoint(x: (rect.width - bounds.width) / 2, y: (rect.height - bounds.height) / 2))
        }
        cache[key] = image
        return image
    }

    private static func steam(size: CGSize, scale: CGFloat) -> CGImage? {
        let key = "steam:\(size.width)x\(size.height)@\(scale)"
        if let cached = cache[key] { return cached }
        let image = render(size: size, scale: scale) { rect in
            let path = NSBezierPath()
            path.move(to: CGPoint(x: rect.midX, y: 0))
            path.curve(to: CGPoint(x: rect.midX, y: rect.height),
                       controlPoint1: CGPoint(x: rect.maxX, y: rect.height * 0.35),
                       controlPoint2: CGPoint(x: rect.minX, y: rect.height * 0.65))
            path.lineWidth = max(0.8, rect.width * 0.28)
            path.lineCapStyle = .round
            silver.withAlphaComponent(0.8).setStroke()
            path.stroke()
        }
        cache[key] = image
        return image
    }

    private static func render(size: CGSize, scale: CGFloat, draw: (CGRect) -> Void) -> CGImage? {
        let width = max(1, Int((size.width * scale).rounded(.up)))
        let height = max(1, Int((size.height * scale).rounded(.up)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}
