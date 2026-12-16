import SwiftUI
import UIKit

/// The accent colour pulled from the playing song's cover (Android's "mood colour"):
/// the play button, progress, chips and header tint all follow it.
@MainActor
final class AccentStore: ObservableObject {
    static let shared = AccentStore()
    nonisolated static let fallback = Color(red: 0.545, green: 0.361, blue: 0.965)   // Stash violet

    @Published private(set) var color: Color = AccentStore.fallback
    /// A dark, low-alpha version for backgrounds and header tints.
    @Published private(set) var tint: Color = AccentStore.fallback.opacity(0.25)

    private var cache: [String: UIColor] = [:]
    private var currentURL: String?
    private var lastPicked: UIColor?
    /// "Album colours: Neutral": controls stay white instead of following the cover.
    var neutral = !((UserDefaults.standard.object(forKey: "albumColours") as? Bool) ?? true) {
        didSet { apply(lastPicked) }
    }

    func update(artURL: String?) {
        guard let artURL, artURL != currentURL else {
            if artURL == nil { apply(nil) }
            return
        }
        currentURL = artURL
        if let hit = cache[artURL] { apply(hit); return }
        Task {
            let image = await ImageCache.shared.image(for: artURL)
            let picked = image.flatMap(Self.vibrant)
            if let picked { cache[artURL] = picked }
            if currentURL == artURL { apply(picked) }
        }
    }

    private func apply(_ ui: UIColor?) {
        lastPicked = ui
        withAnimation(.easeInOut(duration: 0.6)) {
            if neutral {
                color = Color(white: 0.9)
                tint = Color(white: 0.5).opacity(0.18)
            } else if let ui {
                color = Color(uiColor: ui)
                tint = Color(uiColor: ui).opacity(0.28)
            } else {
                color = Self.fallback
                tint = Self.fallback.opacity(0.25)
            }
        }
    }

    /// Most saturated well-lit colour in a 24×24 thumbnail, lifted so it reads on black.
    nonisolated static func vibrant(_ image: UIImage) -> UIColor? {
        // Draw into a known RGBA layout (UIKit's own renderer may hand back BGRA).
        let w = 24, h = 24, bpr = w * 4
        guard let source = image.cgImage,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let raw = ctx.data else { return nil }
        let ptr = raw.assumingMemoryBound(to: UInt8.self)
        let bpp = 4
        var best: (score: CGFloat, h: CGFloat, s: CGFloat, b: CGFloat)?
        var sumH: [CGFloat] = Array(repeating: 0, count: 12)
        var bucketS: [CGFloat] = Array(repeating: 0, count: 12)
        for y in 0..<h {
            for x in 0..<w {
                let o = y * bpr + x * bpp
                let c = UIColor(red: CGFloat(ptr[o]) / 255, green: CGFloat(ptr[o + 1]) / 255,
                                blue: CGFloat(ptr[o + 2]) / 255, alpha: 1)
                var hu: CGFloat = 0, sa: CGFloat = 0, br: CGFloat = 0, al: CGFloat = 0
                c.getHue(&hu, saturation: &sa, brightness: &br, alpha: &al)
                guard br > 0.18, sa > 0.2 else { continue }
                let bucket = min(Int(hu * 12), 11)
                sumH[bucket] += sa * br
                bucketS[bucket] += 1
                let score = sa * 0.7 + br * 0.3
                if best == nil || score > best!.score { best = (score, hu, sa, br) }
            }
        }
        // Prefer the hue that covers the most of the cover, coloured by its best pixel.
        guard let top = sumH.indices.max(by: { sumH[$0] < sumH[$1] }), sumH[top] > 0 else {
            return UIColor(white: 0.85, alpha: 1)
        }
        let hue = (CGFloat(top) + 0.5) / 12
        let pickedHue = best.map { abs($0.h - hue) < 1.0 / 12 ? $0.h : hue } ?? hue
        let pickedSat = max(0.55, min(0.9, best?.s ?? 0.7))
        let pickedBri = max(0.75, min(0.95, (best?.b ?? 0.8) + 0.1))
        return UIColor(hue: pickedHue, saturation: pickedSat, brightness: pickedBri, alpha: 1)
    }
}

/// Small in-memory image cache shared by the accent picker and Now Playing artwork.
actor ImageCache {
    static let shared = ImageCache()
    private var store: [String: UIImage] = [:]
    private var order: [String] = []

    func image(for urlString: String) async -> UIImage? {
        if let hit = store[urlString] { return hit }
        let image: UIImage?
        if urlString.hasPrefix("/") {
            image = UIImage(contentsOfFile: urlString)
        } else if let url = URL(string: urlString), let data = try? await HTTP.getOK(url) {
            image = UIImage(data: data)
        } else {
            image = nil
        }
        if let image {
            store[urlString] = image
            order.append(urlString)
            if order.count > 60 { store[order.removeFirst()] = nil }
        }
        return image
    }
}
