import UIKit
import ReaderCore

/// Finds the panels on a page image, off the main thread, and remembers the answer.
actor PanelAnalyzer {
    static let shared = PanelAnalyzer()

    private var cache: [String: PanelAnalysis] = [:]

    /// - Parameter key: anything that identifies the page (its URL), so a page is only analysed once.
    func analysis(for image: UIImage, key: String, rightToLeft: Bool) -> PanelAnalysis {
        let cacheKey = key + (rightToLeft ? "#rtl" : "#ltr")
        if let hit = cache[cacheKey] { return hit }
        let found = Self.analyse(image, rightToLeft: rightToLeft)
        if cache.count > 400 { cache.removeAll() }
        cache[cacheKey] = found
        return found
    }

    /// Shrinks the page to a small greyscale picture (the detector only needs the outlines) and analyses it.
    private static func analyse(_ image: UIImage, rightToLeft: Bool) -> PanelAnalysis {
        guard let small = thumbnail(of: image, longestSide: 720), let source = small.cgImage else {
            return PanelAnalysis(panels: [], confidence: 0.4, mode: .wholePage)
        }
        let width = source.width, height = source.height
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            let frame = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(gray: 1, alpha: 1)       // transparent pages count as white paper
            context.fill(frame)
            context.draw(source, in: frame)
            return true
        }
        guard drawn else { return PanelAnalysis(panels: [], confidence: 0.4, mode: .wholePage) }
        return PanelDetector.analyse(luma: pixels, width: width, height: height, rightToLeft: rightToLeft)
    }

    /// A small, upright copy: photos carry a rotation flag that a plain CGImage ignores.
    private static func thumbnail(of image: UIImage, longestSide: CGFloat) -> UIImage? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, longestSide / max(size.width, size.height))
        let target = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
