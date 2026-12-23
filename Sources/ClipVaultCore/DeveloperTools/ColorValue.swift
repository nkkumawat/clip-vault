import Foundation

/// An sRGB colour parsed from text such as `#1e90ff`, `rgb(30, 144, 255)` or `hsl(210, 100%, 56%)`.
public struct ColorValue: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
        self.alpha = min(max(alpha, 0), 1)
    }

    private static let hexPattern = try! NSRegularExpression(pattern: #"^#?([0-9a-fA-F]{3,4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$"#)
    private static let functionPattern = try! NSRegularExpression(
        pattern: #"^(rgba?|hsla?)\(\s*([\d.]+)(deg)?\s*[, ]\s*([\d.]+)(%?)\s*[, ]\s*([\d.]+)(%?)\s*(?:[,/]\s*([\d.]+)(%?)\s*)?\)$"#,
        options: [.caseInsensitive])

    /// Parses a string that is *entirely* a colour. A bare hex string needs the `#`
    /// unless `allowBareHex` is set, so ordinary words like "facade" are not colours.
    public init?(parsing text: String, allowBareHex: Bool = false) {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count <= 40 else { return nil }
        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)

        if let m = ColorValue.hexPattern.firstMatch(in: s, range: full) {
            guard s.hasPrefix("#") || allowBareHex else { return nil }
            var hex = ns.substring(with: m.range(at: 1))
            if hex.count <= 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard let value = UInt64(hex, radix: 16) else { return nil }
            if hex.count == 8 {
                self.init(red: Double((value >> 24) & 0xff) / 255, green: Double((value >> 16) & 0xff) / 255,
                          blue: Double((value >> 8) & 0xff) / 255, alpha: Double(value & 0xff) / 255)
            } else {
                self.init(red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
                          blue: Double(value & 0xff) / 255)
            }
            return
        }

        guard let m = ColorValue.functionPattern.firstMatch(in: s, range: full) else { return nil }
        func group(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
        guard let name = group(1)?.lowercased(), let a = group(2).flatMap(Double.init),
              let b = group(4).flatMap(Double.init), let c = group(6).flatMap(Double.init) else { return nil }
        var alpha = 1.0
        if let rawAlpha = group(8).flatMap(Double.init) { alpha = group(9) == "%" ? rawAlpha / 100 : rawAlpha }

        if name.hasPrefix("rgb") {
            let scaleB = group(5) == "%" ? 100.0 : 255.0
            let scaleC = group(7) == "%" ? 100.0 : 255.0
            guard a <= 255, b <= scaleB, c <= scaleC else { return nil }
            self.init(red: a / (group(5) == "%" ? 100 : 255), green: b / scaleB, blue: c / scaleC, alpha: alpha)
        } else {
            guard a <= 360, b <= 100, c <= 100 else { return nil }
            let rgb = ColorValue.rgb(hue: a, saturation: b / 100, lightness: c / 100)
            self.init(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: alpha)
        }
    }

    private static func rgb(hue: Double, saturation s: Double, lightness l: Double) -> (Double, Double, Double) {
        let c = (1 - abs(2 * l - 1)) * s
        let hp = (hue.truncatingRemainder(dividingBy: 360)) / 60
        let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (Double, Double, Double)
        switch hp {
        case 0..<1: (r, g, b) = (c, x, 0)
        case 1..<2: (r, g, b) = (x, c, 0)
        case 2..<3: (r, g, b) = (0, c, x)
        case 3..<4: (r, g, b) = (0, x, c)
        case 4..<5: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        let m = l - c / 2
        return (r + m, g + m, b + m)
    }

    private var bytes: (Int, Int, Int) {
        (Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    public var hex: String {
        let (r, g, b) = bytes
        let base = String(format: "#%02X%02X%02X", r, g, b)
        return alpha < 1 ? base + String(format: "%02X", Int((alpha * 255).rounded())) : base
    }

    public var rgbString: String {
        let (r, g, b) = bytes
        return alpha < 1 ? "rgba(\(r), \(g), \(b), \(ColorValue.trim(alpha)))" : "rgb(\(r), \(g), \(b))"
    }

    public var hslString: String {
        let maxV = max(red, green, blue), minV = min(red, green, blue)
        let l = (maxV + minV) / 2
        var h = 0.0, s = 0.0
        let d = maxV - minV
        if d > 0.00001 {
            s = d / (1 - abs(2 * l - 1))
            switch maxV {
            case red: h = ((green - blue) / d).truncatingRemainder(dividingBy: 6)
            case green: h = (blue - red) / d + 2
            default: h = (red - green) / d + 4
            }
            h *= 60
            if h < 0 { h += 360 }
        }
        let parts = "\(Int(h.rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%"
        return alpha < 1 ? "hsla(\(parts), \(ColorValue.trim(alpha)))" : "hsl(\(parts))"
    }

    private static func trim(_ value: Double) -> String {
        let s = String(format: "%.2f", value)
        return s.hasSuffix("0") ? String(s.dropLast()) : s
    }
}
