import Combine
import Foundation
import Nuke
import SwiftUI
import UIImageColors
import UIKit

// MARK: - Palette

/// Dynamic color palette extracted from an anime cover.
///
/// Every color is backed by a dynamic `UIColor` so SwiftUI resolves the light variant on light
/// interfaces and the dark variant on dark interfaces. The accent and its foreground guarantee a
/// WCAG 2.1 contrast ratio of at least 4.5:1 in both modes.
struct DynamicCoverPalette: Hashable, Sendable {
    /// Dominant color of the cover, tuned for large tinted areas.
    let dominant: Color
    /// Secondary color of the cover, used for gradients and secondary badges.
    let secondary: Color
    /// Readable accent color for buttons, tags, progress bars and the floating resume button.
    let accent: Color
    /// Tinted page background derived from the dominant color.
    let background: Color
    /// Text and icon color drawn on top of `accent` (contrast >= 4.5:1).
    let onAccent: Color
    /// Alias of `accent` for screens that use the primary naming.
    let primary: Color
    /// Alias of `onAccent` for screens that use the primary naming.
    let onPrimary: Color
    /// Alias of `secondary` for screens that use the secondary accent naming.
    let secondaryAccent: Color
    /// Gradient stops for the immersive header banner.
    let bannerGradient: [Color]

    init(
        dominant: Color,
        secondary: Color,
        accent: Color,
        background: Color,
        onAccent: Color,
        primary: Color? = nil,
        onPrimary: Color? = nil,
        secondaryAccent: Color? = nil,
        bannerGradient: [Color]? = nil
    ) {
        self.dominant = dominant
        self.secondary = secondary
        self.accent = accent
        self.background = background
        self.onAccent = onAccent
        self.primary = primary ?? accent
        self.onPrimary = onPrimary ?? onAccent
        self.secondaryAccent = secondaryAccent ?? secondary
        self.bannerGradient = bannerGradient ?? [dominant, secondary, background]
    }
}

// MARK: - Extraction service

private struct DynamicCoverRGB: Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
}

private struct DynamicCoverRawPalette: Sendable {
    var dominant: DynamicCoverRGB
    var secondary: DynamicCoverRGB
    var accent: DynamicCoverRGB
}

/// Extracts the dominant, secondary and accent colors of a cover with UIImageColors.
///
/// Images are loaded through the shared Nuke pipeline, downsampled to keep extraction fast,
/// and results are cached in memory by cover URL. Concurrent requests for the same URL share
/// a single extraction task.
@MainActor
enum DynamicCoverThemeExtractor {
    private static var cache: [String: DynamicCoverPalette] = [:]
    private static var inFlight: [String: Task<DynamicCoverRawPalette?, Never>] = [:]

    /// Returns the cached palette for a cover URL, if it was already extracted.
    static func cachedPalette(for url: URL?) -> DynamicCoverPalette? {
        guard let url else { return nil }
        return cache[url.absoluteString]
    }

    /// Returns the palette for a cover URL, extracting it on a background task when needed.
    @discardableResult
    static func palette(for url: URL?) async -> DynamicCoverPalette? {
        guard let url else { return nil }
        let key = url.absoluteString
        if let cached = cache[key] { return cached }

        let task: Task<DynamicCoverRawPalette?, Never>
        if let existing = inFlight[key] {
            task = existing
        } else {
            let created: Task<DynamicCoverRawPalette?, Never> = Task.detached(priority: .utility) {
                await DynamicCoverThemeExtractor.extractRaw(from: url)
            }
            inFlight[key] = created
            task = created
        }

        let raw = await task.value
        inFlight.removeValue(forKey: key)
        guard let raw else { return nil }
        let built = buildPalette(from: raw)
        cache[key] = built
        return built
    }

    /// Removes every cached palette.
    static func clearCache() {
        cache.removeAll()
        inFlight.removeAll()
    }

    // MARK: - Raw extraction (off the main actor)

    nonisolated private static func extractRaw(from url: URL) async -> DynamicCoverRawPalette? {
        let loaded: UIImage
        do {
            loaded = try await ImagePipeline.shared.image(for: url)
        } catch {
            return nil
        }
        guard let resized = downsample(loaded, maxSide: 240) else { return nil }

        if let colors = resized.getColors() {
            let background = rgb(from: colors.background)
            let primary = rgb(from: colors.primary)
            let secondary = rgb(from: colors.secondary)
            let detail = rgb(from: colors.detail)
            let average = averageColor(of: resized)

            let dominant = background ?? primary ?? secondary ?? detail ?? average
            guard let dominant else { return nil }
            let secondaryColor = secondary ?? detail ?? primary ?? dominant
            let vividCandidates = [primary, detail, secondary].compactMap { $0 }
            let accent = vividCandidates.max { saturationScore($0) < saturationScore($1) } ?? dominant
            return DynamicCoverRawPalette(dominant: dominant, secondary: secondaryColor, accent: accent)
        }

        guard let average = averageColor(of: resized) else { return nil }
        return DynamicCoverRawPalette(dominant: average, secondary: average, accent: average)
    }

    nonisolated private static func downsample(_ image: UIImage, maxSide: CGFloat) -> UIImage? {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longest = max(pixelWidth, pixelHeight)
        guard longest > 0, pixelWidth > 0, pixelHeight > 0 else { return nil }
        let ratio = min(1, maxSide / longest)
        let targetSize = CGSize(
            width: max(1, (pixelWidth * ratio).rounded()),
            height: max(1, (pixelHeight * ratio).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    nonisolated private static func rgb(from color: UIColor?) -> DynamicCoverRGB? {
        guard let color else { return nil }
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        if color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            return DynamicCoverRGB(
                red: min(max(Double(red), 0), 1),
                green: min(max(Double(green), 0), 1),
                blue: min(max(Double(blue), 0), 1)
            )
        }
        // Fallback for grayscale or extended color spaces: render the color into a 1x1 sRGB pixel.
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return DynamicCoverRGB(
            red: Double(pixel[0]) / 255.0,
            green: Double(pixel[1]) / 255.0,
            blue: Double(pixel[2]) / 255.0
        )
    }

    nonisolated private static func averageColor(of image: UIImage) -> DynamicCoverRGB? {
        guard let cgImage = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let alpha = Double(pixel[3]) / 255.0
        guard alpha > 0.01 else { return nil }
        return DynamicCoverRGB(
            red: Double(pixel[0]) / 255.0,
            green: Double(pixel[1]) / 255.0,
            blue: Double(pixel[2]) / 255.0
        )
    }

    nonisolated private static func saturationScore(_ color: DynamicCoverRGB) -> Double {
        let maximum = max(color.red, color.green, color.blue)
        let minimum = min(color.red, color.green, color.blue)
        let saturation = maximum <= 0.0001 ? 0 : (maximum - minimum) / maximum
        let luminance = relativeLuminance(color)
        // Favor vivid colors with a mid-range luminance so the accent remains visible on both themes.
        let midWeight = max(1 - abs(luminance - 0.42) * 1.3, 0)
        return saturation * 0.75 + midWeight * 0.25
    }

    // MARK: - Contrast and color math

    /// WCAG 2.1 relative luminance of an sRGB color in 0...1.
    nonisolated private static func relativeLuminance(_ color: DynamicCoverRGB) -> Double {
        func channel(_ value: Double) -> Double {
            let clamped = min(max(value, 0), 1)
            return clamped <= 0.03928 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(color.red) + 0.7152 * channel(color.green) + 0.0722 * channel(color.blue)
    }

    /// WCAG 2.1 contrast ratio between two opaque colors, in 1...21.
    nonisolated private static func contrastRatio(_ first: DynamicCoverRGB, _ second: DynamicCoverRGB) -> Double {
        let luminanceA = relativeLuminance(first)
        let luminanceB = relativeLuminance(second)
        let lighter = max(luminanceA, luminanceB)
        let darker = min(luminanceA, luminanceB)
        return (lighter + 0.05) / (darker + 0.05)
    }

    nonisolated private static func rgbToHSL(_ color: DynamicCoverRGB) -> (hue: Double, saturation: Double, lightness: Double) {
        let red = min(max(color.red, 0), 1)
        let green = min(max(color.green, 0), 1)
        let blue = min(max(color.blue, 0), 1)
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum
        let lightness = (maximum + minimum) / 2
        guard delta > 0.0001 else { return (0, 0, lightness) }
        let saturation = lightness > 0.5 ? delta / (2 - maximum - minimum) : delta / (maximum + minimum)
        var hue: Double
        if maximum == red {
            hue = (green - blue) / delta + (green < blue ? 6 : 0)
        } else if maximum == green {
            hue = (blue - red) / delta + 2
        } else {
            hue = (red - green) / delta + 4
        }
        hue /= 6
        return (hue, saturation, lightness)
    }

    nonisolated private static func hslToRGB(hue: Double, saturation: Double, lightness: Double) -> DynamicCoverRGB {
        let normalizedHue = hue - floor(hue)
        let clampedSaturation = min(max(saturation, 0), 1)
        let clampedLightness = min(max(lightness, 0), 1)
        guard clampedSaturation > 0.0001 else {
            return DynamicCoverRGB(red: clampedLightness, green: clampedLightness, blue: clampedLightness)
        }
        let q = clampedLightness < 0.5
            ? clampedLightness * (1 + clampedSaturation)
            : clampedLightness + clampedSaturation - clampedLightness * clampedSaturation
        let p = 2 * clampedLightness - q
        func channel(_ input: Double) -> Double {
            var value = input
            if value < 0 { value += 1 }
            if value > 1 { value -= 1 }
            if value < 1.0 / 6.0 { return p + (q - p) * 6.0 * value }
            if value < 0.5 { return q }
            if value < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - value) * 6.0 }
            return p
        }
        return DynamicCoverRGB(
            red: min(max(channel(normalizedHue + 1.0 / 3.0), 0), 1),
            green: min(max(channel(normalizedHue), 0), 1),
            blue: min(max(channel(normalizedHue - 1.0 / 3.0), 0), 1)
        )
    }

    /// Returns the accent fill and its foreground for one interface style.
    ///
    /// Light mode darkens the accent until its contrast against white reaches 4.5:1; dark mode
    /// lightens it until its contrast against black reaches 4.5:1. The foreground (white or ink)
    /// is then chosen and the fill is nudged again so foreground-on-fill also reaches 4.5:1.
    nonisolated private static func accessibleAccent(
        from raw: DynamicCoverRGB,
        darkMode: Bool
    ) -> (fill: DynamicCoverRGB, foreground: DynamicCoverRGB) {
        let minimumContrast = 4.5
        let white = DynamicCoverRGB(red: 1, green: 1, blue: 1)
        let ink = DynamicCoverRGB(red: 0.055, green: 0.055, blue: 0.075)
        let pageBackground = darkMode ? DynamicCoverRGB(red: 0, green: 0, blue: 0) : white

        let hsl = rgbToHSL(raw)
        let saturation = min(max(hsl.saturation, 0.48), 0.94)
        var lightness = darkMode
            ? min(max(hsl.lightness, 0.58), 0.80)
            : min(max(hsl.lightness, 0.32), 0.46)
        var candidate = hslToRGB(hue: hsl.hue, saturation: saturation, lightness: lightness)

        if darkMode {
            while contrastRatio(candidate, pageBackground) < minimumContrast && lightness < 0.93 {
                lightness += 0.01
                candidate = hslToRGB(hue: hsl.hue, saturation: saturation, lightness: lightness)
            }
        } else {
            while contrastRatio(candidate, pageBackground) < minimumContrast && lightness > 0.08 {
                lightness -= 0.01
                candidate = hslToRGB(hue: hsl.hue, saturation: saturation, lightness: lightness)
            }
        }

        var foreground = contrastRatio(candidate, white) >= contrastRatio(candidate, ink) ? white : ink
        if contrastRatio(candidate, foreground) < minimumContrast {
            if foreground == white {
                while contrastRatio(candidate, white) < minimumContrast && lightness > 0.05 {
                    lightness -= 0.01
                    candidate = hslToRGB(hue: hsl.hue, saturation: saturation, lightness: lightness)
                }
            } else {
                while contrastRatio(candidate, ink) < minimumContrast && lightness < 0.96 {
                    lightness += 0.01
                    candidate = hslToRGB(hue: hsl.hue, saturation: saturation, lightness: lightness)
                }
            }
            foreground = contrastRatio(candidate, white) >= contrastRatio(candidate, ink) ? white : ink
        }
        return (candidate, foreground)
    }

    nonisolated private static func tone(
        from color: DynamicCoverRGB,
        saturationRange: ClosedRange<Double>,
        lightnessRange: ClosedRange<Double>
    ) -> DynamicCoverRGB {
        let hsl = rgbToHSL(color)
        let saturation = min(max(hsl.saturation, saturationRange.lowerBound), saturationRange.upperBound)
        let lightness = min(max(hsl.lightness, lightnessRange.lowerBound), lightnessRange.upperBound)
        return hslToRGB(hue: hsl.hue, saturation: saturation, lightness: lightness)
    }

    nonisolated private static func blend(
        rgb: DynamicCoverRGB,
        with other: DynamicCoverRGB,
        amount: Double
    ) -> DynamicCoverRGB {
        let t = min(max(amount, 0), 1)
        return DynamicCoverRGB(
            red: rgb.red * (1 - t) + other.red * t,
            green: rgb.green * (1 - t) + other.green * t,
            blue: rgb.blue * (1 - t) + other.blue * t
        )
    }

    nonisolated private static func dynamicColor(light: DynamicCoverRGB, dark: DynamicCoverRGB) -> Color {
        let dynamic = UIColor { traits in
            let variant = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat(variant.red),
                green: CGFloat(variant.green),
                blue: CGFloat(variant.blue),
                alpha: 1
            )
        }
        return Color(uiColor: dynamic)
    }

    // MARK: - Palette assembly (main actor)

    private static func buildPalette(from raw: DynamicCoverRawPalette) -> DynamicCoverPalette {
        let lightAccent = accessibleAccent(from: raw.accent, darkMode: false)
        let darkAccent = accessibleAccent(from: raw.accent, darkMode: true)

        let dominantLight = tone(from: raw.dominant, saturationRange: 0.35...0.72, lightnessRange: 0.38...0.55)
        let dominantDark = tone(from: raw.dominant, saturationRange: 0.38...0.78, lightnessRange: 0.24...0.40)
        let secondaryLight = tone(from: raw.secondary, saturationRange: 0.28...0.62, lightnessRange: 0.46...0.62)
        let secondaryDark = tone(from: raw.secondary, saturationRange: 0.32...0.68, lightnessRange: 0.38...0.54)

        // Tinted surfaces: a light cover tint on light interfaces, a deep cover tint on dark ones.
        let backgroundLight = blend(rgb: raw.dominant, with: DynamicCoverRGB(red: 1, green: 1, blue: 1), amount: 0.88)
        let backgroundDark = blend(rgb: raw.dominant, with: DynamicCoverRGB(red: 0.02, green: 0.02, blue: 0.03), amount: 0.80)

        let dominant = dynamicColor(light: dominantLight, dark: dominantDark)
        let secondary = dynamicColor(light: secondaryLight, dark: secondaryDark)
        let accent = dynamicColor(light: lightAccent.fill, dark: darkAccent.fill)
        let background = dynamicColor(light: backgroundLight, dark: backgroundDark)
        let onAccent = dynamicColor(light: lightAccent.foreground, dark: darkAccent.foreground)

        return DynamicCoverPalette(
            dominant: dominant,
            secondary: secondary,
            accent: accent,
            background: background,
            onAccent: onAccent,
            primary: accent,
            onPrimary: onAccent,
            secondaryAccent: secondary,
            bannerGradient: [dominant, secondary, background]
        )
    }
}

// MARK: - Loader

/// Observable helper for screens that load a palette outside of a view task.
@MainActor
final class DynamicCoverThemeLoader: ObservableObject {
    @Published private(set) var palette: DynamicCoverPalette?

    func load(for url: URL?) async {
        guard let url else {
            palette = nil
            return
        }
        if let cached = DynamicCoverThemeExtractor.cachedPalette(for: url) {
            if palette != cached {
                palette = cached
            }
            return
        }
        let extracted = await DynamicCoverThemeExtractor.palette(for: url)
        guard !Task.isCancelled else { return }
        palette = extracted
    }
}
