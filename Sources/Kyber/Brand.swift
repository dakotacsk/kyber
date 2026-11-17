import AppKit
import CoreText
import KyberCore
import SwiftUI

/// kyber. design tokens (see the design language board).
enum Brand {
    static let orange = Color(hex: 0xFF5A1F)
    static let orangeInk = Color(hex: 0xB8400F)
    static let cobalt = Color(hex: 0x3F5BFF)
    static let cream = Color(hex: 0xFFF7EF)
    static let sand = Color(hex: 0xFBEFE3)
    static let ink = Color(hex: 0x22201E)
    static let muted = Color(hex: 0x6E655D)
    static let line = Color(hex: 0xEFE2D4)
    static let border = Color(hex: 0xE6D8C9)
    static let track = Color(hex: 0xF5EBDF)
    static let dim = Color(hex: 0xC9BDB1)
    static let scale = Color(hex: 0x9C9189)
    static let live = Color(hex: 0x2FA866)
    static let liveText = Color(hex: 0x1F7A4A)
    static let check = Color(hex: 0xF2A23A)
    static let checkText = Color(hex: 0x9A5800)
    static let lost = Color(hex: 0xE5483A)
    static let lostText = Color(hex: 0xC33A2B)
    static let checkBackground = Color(hex: 0xFFE9D2)
    static let errorBackground = Color(hex: 0xFDE4E0)

    /// a cobalt, b orange, c magenta, d teal.
    private static let accentHex: [Side: UInt32] = [.a: 0x3F5BFF, .b: 0xFF5A1F, .c: 0xD43D8C, .d: 0x14897D]
    private static let softHex: [Side: UInt32] = [.a: 0xE2E7FF, .b: 0xFFE3D6, .c: 0xFADDEB, .d: 0xD5EEEA]

    static func accent(_ side: Side) -> Color { Color(hex: accentHex[side]!) }
    static func accentSoft(_ side: Side) -> Color { Color(hex: softHex[side]!) }
    static func onAccent(_ side: Side) -> Color { side == .b ? ink : .white }
    static func accentNS(_ side: Side) -> NSColor { NSColor(hex: accentHex[side]!) }

    // MARK: Fonts

    private static var postScriptNames: [String: String] = [:]

    /// Registers the bundled Bricolage Grotesque and Figtree files and remembers their PostScript names.
    static func registerFonts() {
        for file in ["BricolageGrotesque-ExtraBold", "BricolageGrotesque-Bold", "Figtree-Regular", "Figtree-SemiBold"] {
            guard let url = resourceURL(file, ext: "ttf", subdirectory: "Fonts") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            if let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
               let name = descriptors.first.flatMap({ CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }) {
                postScriptNames[file] = name
            }
        }
    }

    /// Display face (wordmark, readouts). Falls back to SF Rounded heavy.
    static func display(_ size: CGFloat, heavy: Bool = true) -> Font {
        if let name = postScriptNames[heavy ? "BricolageGrotesque-ExtraBold" : "BricolageGrotesque-Bold"] {
            return .custom(name, fixedSize: size)
        }
        return .system(size: size, weight: heavy ? .heavy : .bold, design: .rounded)
    }

    /// Text face (labels, meta). Falls back to the system font.
    static func text(_ size: CGFloat, semibold: Bool = false) -> Font {
        if let name = postScriptNames[semibold ? "Figtree-SemiBold" : "Figtree-Regular"] {
            return .custom(name, fixedSize: size)
        }
        return .system(size: size, weight: semibold ? .semibold : .regular)
    }

    // MARK: Images

    static let logo: NSImage? = resourceURL("kyber-logo", ext: "png").flatMap { NSImage(contentsOf: $0) }

    /// Menu bar icon: the logo, faded when idle, with a state dot (FR-19).
    static func menuIcon(dot: NSColor?, idle: Bool) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let rect = NSRect(x: 1, y: 1, width: 16, height: 16)
            NSGraphicsContext.current?.imageInterpolation = .high
            let clip = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            NSGraphicsContext.saveGraphicsState()
            clip.addClip()
            if let logo {
                logo.draw(in: rect, from: .zero, operation: .sourceOver, fraction: idle ? 0.45 : 1)
            } else {
                NSColor(hex: 0xFF5A1F).withAlphaComponent(idle ? 0.45 : 1).setFill()
                rect.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            if let dot {
                let d = NSRect(x: 12, y: 0, width: 7, height: 7)
                NSColor.windowBackgroundColor.setFill()
                NSBezierPath(ovalIn: d.insetBy(dx: -1, dy: -1)).fill()
                dot.setFill()
                NSBezierPath(ovalIn: d).fill()
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func resourceURL(_ name: String, ext: String, subdirectory: String? = nil) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subdirectory) { return url }
        // `swift run` during development: look next to the package.
        let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        let url = (subdirectory.map { dev.appendingPathComponent($0) } ?? dev).appendingPathComponent("\(name).\(ext)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

enum SystemLinks {
    static let bluetooth = URL(string: "x-apple.systempreferences:com.apple.Bluetooth-Settings.extension")!
    static let audioCapture = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
    static func open(_ url: URL) { NSWorkspace.shared.open(url) }
}
