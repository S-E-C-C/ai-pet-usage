import Foundation

/// Pure RGB colour checks used by the GUI appearance preferences.
public enum ColorLegibility {
    public static func clampedFontSize(_ points: Double, scale: Double) -> Double {
        guard points.isFinite, scale.isFinite else { return 9 }
        return max(9, points * scale)
    }

    public struct RGB: Equatable, Sendable {
        public let red: UInt8
        public let green: UInt8
        public let blue: UInt8

        public init(red: UInt8, green: UInt8, blue: UInt8) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        public init(hex: UInt32) {
            self.init(red: UInt8((hex >> 16) & 0xFF),
                      green: UInt8((hex >> 8) & 0xFF),
                      blue: UInt8(hex & 0xFF))
        }
    }

    public struct Lab: Equatable, Sendable {
        public let l: Double
        public let a: Double
        public let b: Double

        public init(l: Double, a: Double, b: Double) {
            self.l = l
            self.a = a
            self.b = b
        }
    }

    public enum Appearance: Sendable { case light, dark }
    public enum TextRole: Sendable { case main, secondary, badgeInk }

    public static func contrastRatio(_ a: RGB, _ b: RGB) -> Double {
        let la = relativeLuminance(a)
        let lb = relativeLuminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    public static func lab(_ rgb: RGB) -> Lab {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let r = linear(rgb.red), g = linear(rgb.green), b = linear(rgb.blue)
        let x = (r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / 0.95047
        let y = (r * 0.2126729 + g * 0.7151522 + b * 0.0721750)
        let z = (r * 0.0193339 + g * 0.1191920 + b * 0.9503041) / 1.08883
        func pivot(_ value: Double) -> Double {
            value > 216.0 / 24389.0 ? pow(value, 1.0 / 3.0) : (841.0 / 108.0) * value + 4.0 / 29.0
        }
        let fx = pivot(x), fy = pivot(y), fz = pivot(z)
        return Lab(l: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    /// Sharma et al.'s CIEDE2000, including the achromatic and hue-rotation cases.
    public static func deltaE2000(_ first: Lab, _ second: Lab) -> Double {
        let lBar = (first.l + second.l) / 2
        let c1 = hypot(first.a, first.b), c2 = hypot(second.a, second.b)
        let cBar = (c1 + c2) / 2
        let g = 0.5 * (1 - sqrt(pow(cBar, 7) / (pow(cBar, 7) + pow(25.0, 7))))
        let a1p = (1 + g) * first.a, a2p = (1 + g) * second.a
        let c1p = hypot(a1p, first.b), c2p = hypot(a2p, second.b)
        func hue(_ a: Double, _ b: Double, _ c: Double) -> Double {
            guard c != 0 else { return 0 }
            let angle = atan2(b, a) * 180 / .pi
            return angle >= 0 ? angle : angle + 360
        }
        let h1p = hue(a1p, first.b, c1p), h2p = hue(a2p, second.b, c2p)
        let dLp = second.l - first.l
        let dCp = c2p - c1p
        let dh: Double
        if c1p * c2p == 0 { dh = 0 }
        else if abs(h2p - h1p) <= 180 { dh = h2p - h1p }
        else { dh = h2p <= h1p ? h2p - h1p + 360 : h2p - h1p - 360 }
        let dHp = 2 * sqrt(c1p * c2p) * sin(dh * .pi / 360)
        let cBarP = (c1p + c2p) / 2
        let hBarP: Double
        if c1p * c2p == 0 { hBarP = h1p + h2p }
        else if abs(h1p - h2p) <= 180 { hBarP = (h1p + h2p) / 2 }
        else { hBarP = (h1p + h2p + (h1p + h2p < 360 ? 360 : -360)) / 2 }
        let t = 1 - 0.17 * cos((hBarP - 30) * .pi / 180)
            + 0.24 * cos(2 * hBarP * .pi / 180)
            + 0.32 * cos((3 * hBarP + 6) * .pi / 180)
            - 0.20 * cos((4 * hBarP - 63) * .pi / 180)
        let deltaTheta = 30 * exp(-pow((hBarP - 275) / 25, 2))
        let rc = 2 * sqrt(pow(cBarP, 7) / (pow(cBarP, 7) + pow(25.0, 7)))
        let sl = 1 + 0.015 * pow(lBar - 50, 2) / sqrt(20 + pow(lBar - 50, 2))
        let sc = 1 + 0.045 * cBarP
        let sh = 1 + 0.015 * cBarP * t
        let rt = -sin(2 * deltaTheta * .pi / 180) * rc
        return sqrt(pow(dLp / sl, 2) + pow(dCp / sc, 2) + pow(dHp / sh, 2)
                    + rt * (dCp / sc) * (dHp / sh))
    }

    public static func isUsable(_ color: RGB, role: TextRole, appearance: Appearance) -> Bool {
        return passesContrast(color, role: role, appearance: appearance)
            && passesSeverityDistance(color, appearance: appearance)
    }

    public static func passesContrast(_ color: RGB, role: TextRole, appearance: Appearance) -> Bool {
        let background = appearance == .light ? RGB(hex: 0xFFFFFF) : RGB(hex: 0x1E1E1E)
        let minimum = role == .secondary ? 3.0 : 4.5
        return contrastRatio(color, background) >= minimum
    }

    public static func passesSeverityDistance(_ color: RGB, appearance: Appearance) -> Bool {
        let warning = appearance == .light ? RGB(hex: 0xFF9500) : RGB(hex: 0xFF9F0A)
        let danger = appearance == .light ? RGB(hex: 0xFF3B30) : RGB(hex: 0xFF453A)
        // The menu-bar badge paints warn/danger with its own fixed colours (MenuBarBadge.swift `severityColor`),
        // so a look-alike of those is rejected too, in both appearances.
        let badgeWarn = RGB(hex: 0xFF9E26)
        let badgeDanger = RGB(hex: 0xF5524D)
        let c = lab(color)
        return [warning, danger, badgeWarn, badgeDanger].allSatisfy { deltaE2000(c, lab($0)) >= 15 }
    }

    private static func relativeLuminance(_ rgb: RGB) -> Double {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.red) + 0.7152 * linear(rgb.green) + 0.0722 * linear(rgb.blue)
    }
}
