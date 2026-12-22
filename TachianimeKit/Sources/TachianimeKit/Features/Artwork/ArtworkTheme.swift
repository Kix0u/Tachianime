import Foundation
import SwiftUI
import UIKit

/// Dominant colors extracted from an artwork, used to tint the anime detail screen.
struct ArtworkPalette: Hashable, Sendable {
    var primary: Color
    var secondary: Color
    var background: Color
}

/// Extracts a small color palette from a cover image with an on-device k-means pass.
/// Results are cached in memory by URL.
enum ArtworkThemeExtractor {
    @MainActor private static var cache: [String: ArtworkPalette] = [:]

    @MainActor
    static func cachedPalette(for url: URL) -> ArtworkPalette? {
        cache[url.absoluteString]
    }

    @MainActor
    static func extract(from url: URL) async -> ArtworkPalette? {
        let key = url.absoluteString
        if let cached = cache[key] { return cached }
        let palette = await Task.detached(priority: .utility) { () -> ArtworkPalette? in
            return await extractPalette(url: url)
        }.value
        if let palette {
            cache[key] = palette
        }
        return palette
    }

    @MainActor
    static func clearCache() {
        cache.removeAll()
    }

    private struct Cluster {
        var red: Double
        var green: Double
        var blue: Double
        var weight: Double
    }

    private struct Sample {
        var red: Double
        var green: Double
        var blue: Double
        var saturation: Double
        var luminance: Double
    }

    private static func extractPalette(url: URL) async -> ArtworkPalette? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Tachianime/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        guard let image = UIImage(data: data) else { return nil }
        return palette(from: image)
    }

    private static func palette(from image: UIImage) -> ArtworkPalette? {
        guard let pixels = downsampledPixels(from: image, side: 44), !pixels.isEmpty else { return nil }

        // Seed clusters from the most colorful samples, then refine with k-means.
        let sorted = pixels.sorted { $0.saturation > $1.saturation }
        var clusters: [Cluster] = []
        let step = max(sorted.count / 5, 1)
        for index in stride(from: 0, to: min(sorted.count, step * 5), by: step) {
            let sample = sorted[index]
            clusters.append(Cluster(red: sample.red, green: sample.green, blue: sample.blue, weight: 0))
        }
        if clusters.isEmpty {
            let average = pixels.reduce((0.0, 0.0, 0.0)) { ($0.0 + $1.red, $0.1 + $1.green, $0.2 + $1.blue) }
            let count = Double(pixels.count)
            return ArtworkPalette(
                primary: Color(.sRGB, red: average.0 / count, green: average.1 / count, blue: average.2 / count, opacity: 1),
                secondary: Color(.sRGB, red: average.0 / count, green: average.1 / count, blue: average.2 / count, opacity: 1),
                background: Color(.sRGB, red: average.0 / count * 0.35, green: average.1 / count * 0.35, blue: average.2 / count * 0.35, opacity: 1)
            )
        }

        for _ in 0..<8 {
            var sums = clusters.map { _ in (r: 0.0, g: 0.0, b: 0.0, count: 0.0) }
            for sample in pixels {
                var bestIndex = 0
                var bestDistance = Double.greatestFiniteMagnitude
                for (index, cluster) in clusters.enumerated() {
                    let dr = sample.red - cluster.red
                    let dg = sample.green - cluster.green
                    let db = sample.blue - cluster.blue
                    // Weight distance slightly toward vivid pixels so accents survive.
                    let distance = dr * dr + dg * dg + db * db
                    if distance < bestDistance {
                        bestDistance = distance
                        bestIndex = index
                    }
                }
                sums[bestIndex].r += sample.red
                sums[bestIndex].g += sample.green
                sums[bestIndex].b += sample.blue
                sums[bestIndex].count += 1
            }
            for index in clusters.indices where sums[index].count > 0 {
                let count = sums[index].count
                clusters[index].red = sums[index].r / count
                clusters[index].green = sums[index].g / count
                clusters[index].blue = sums[index].b / count
                clusters[index].weight = count
            }
        }

        let ranked = clusters.sorted { $0.weight > $1.weight }
        guard let first = ranked.first else { return nil }

        func saturation(_ cluster: Cluster) -> Double {
            let maxValue = max(cluster.red, cluster.green, cluster.blue)
            let minValue = min(cluster.red, cluster.green, cluster.blue)
            return maxValue <= 0.0001 ? 0 : (maxValue - minValue) / maxValue
        }

        // Primary: the most saturated cluster with meaningful weight, else the dominant one.
        let totalWeight = max(ranked.reduce(0.0) { $0 + $1.weight }, 1)
        let candidates = ranked.filter { $0.weight / totalWeight >= 0.08 }
        let vivid = (candidates.isEmpty ? ranked : candidates).max { saturation($0) * 0.7 + ($0.weight / totalWeight) * 0.6 < saturation($1) * 0.7 + ($1.weight / totalWeight) * 0.6 } ?? first
        let second = ranked.first { cluster in
            let dr = cluster.red - vivid.red
            let dg = cluster.green - vivid.green
            let db = cluster.blue - vivid.blue
            return dr * dr + dg * dg + db * db > 0.04
        } ?? first

        let primary = enhance(color: vivid, saturationBoost: 1.18, minimumBrightness: 0.34)
        let secondary = enhance(color: second, saturationBoost: 1.05, minimumBrightness: 0.28)
        let base = enhance(color: first, saturationBoost: 0.9, minimumBrightness: 0.16)
        let background = blend(base, with: .black, amount: 0.55)

        return ArtworkPalette(primary: primary, secondary: secondary, background: background)
    }

    private static func enhance(color cluster: Cluster, saturationBoost: Double, minimumBrightness: Double) -> Color {
        var red = cluster.red
        var green = cluster.green
        var blue = cluster.blue
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        red = luminance + (red - luminance) * saturationBoost
        green = luminance + (green - luminance) * saturationBoost
        blue = luminance + (blue - luminance) * saturationBoost
        let bright = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        if bright < minimumBrightness {
            let lift = minimumBrightness - bright
            red += lift
            green += lift
            blue += lift
        }
        return Color(
            .sRGB,
            red: min(max(red, 0), 1),
            green: min(max(green, 0), 1),
            blue: min(max(blue, 0), 1),
            opacity: 1
        )
    }

    private static func blend(_ color: Color, with other: Color, amount: Double) -> Color {
        let first = UIColor(color)
        let second = UIColor(other)
        var r1: CGFloat = 0
        var g1: CGFloat = 0
        var b1: CGFloat = 0
        var a1: CGFloat = 0
        var r2: CGFloat = 0
        var g2: CGFloat = 0
        var b2: CGFloat = 0
        var a2: CGFloat = 0
        first.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        second.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let t = CGFloat(min(max(amount, 0), 1))
        return Color(
            .sRGB,
            red: Double(r1 * (1 - t) + r2 * t),
            green: Double(g1 * (1 - t) + g2 * t),
            blue: Double(b1 * (1 - t) + b2 * t),
            opacity: 1
        )
    }

    private static func downsampledPixels(from image: UIImage, side: Int) -> [Sample]? {
        let size = CGSize(width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cgImage = resized.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var samples: [Sample] = []
        samples.reserveCapacity(width * height)
        for index in stride(from: 0, to: data.count, by: 4) {
            let alpha = Double(data[index + 3]) / 255.0
            if alpha < 0.5 { continue }
            let red = Double(data[index]) / 255.0
            let green = Double(data[index + 1]) / 255.0
            let blue = Double(data[index + 2]) / 255.0
            let maxValue = max(red, green, blue)
            let minValue = min(red, green, blue)
            let saturation = maxValue <= 0.0001 ? 0 : (maxValue - minValue) / maxValue
            let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            // Ignore pure black / pure white pixels that would flatten the palette.
            if luminance < 0.04 || luminance > 0.97 { continue }
            samples.append(Sample(red: red, green: green, blue: blue, saturation: saturation, luminance: luminance))
        }
        return samples
    }
}

/// Small observable helper for screens that want to load a palette outside of a view task.
@MainActor
final class ArtworkThemeLoader: ObservableObject {
    @Published private(set) var palette: ArtworkPalette?

    func load(for url: URL?) async {
        guard let url else {
            palette = nil
            return
        }
        if let cached = ArtworkThemeExtractor.cachedPalette(for: url) {
            palette = cached
            return
        }
        palette = await ArtworkThemeExtractor.extract(from: url)
    }
}
