import UIKit
import ReaderCore

/// Finds the panels on a page image, off the main thread, and remembers the answer.
actor PanelAnalyzer {
    static let shared = PanelAnalyzer()

    private var cache: [String: [PanelRect]] = [:]

    /// - Parameter key: anything that identifies the page (its URL), so a page is only analysed once.
    func panels(for image: UIImage, key: String, rightToLeft: Bool) -> [PanelRect] {
        let cacheKey = key + (rightToLeft ? "#rtl" : "#ltr")
        if let hit = cache[cacheKey] { return hit }
        let found = Self.analyse(image, rightToLeft: rightToLeft)
        if cache.count > 400 { cache.removeAll() }
        cache[cacheKey] = found
        return found
    }

    /// Shrinks the page to a small greyscale picture (the detector only needs the outlines) and looks for panels.
    private static func analyse(_ image: UIImage, rightToLeft: Bool) -> [PanelRect] {
        guard let source = image.cgImage, source.width > 0, source.height > 0 else { return [] }
        let scale = min(1, 720 / Double(max(source.width, source.height)))
        let width = max(1, Int((Double(source.width) * scale).rounded()))
        let height = max(1, Int((Double(source.height) * scale).rounded()))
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
        guard drawn else { return [] }
        return PanelDetector.detect(luma: pixels, width: width, height: height, rightToLeft: rightToLeft)
    }
}
