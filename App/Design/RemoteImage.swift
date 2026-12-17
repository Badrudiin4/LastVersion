import SwiftUI
import UIKit

/// Minimal image loader. NOTE: this talks to the network directly, outside the extension host's
/// rate limiter and domain allowlist. Phase 2 replaces `fetch` with the Networking module.
actor ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSURL, UIImage>()

    func image(for url: URL, headers: [String: String]) async -> UIImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        var request = URLRequest(url: url)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
              let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

struct RemoteImage: View {
    @Environment(AppState.self) private var app
    let url: URL?
    let sourceId: String
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.card)
            if let image {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            } else {
                Image(systemName: "photo").foregroundStyle(Theme.textSecondary)
            }
        }
        .clipped()
        .task(id: url) {
            guard let url else { return }
            let headers = app.gateway.imageHeaders(for: sourceId)
            let loaded = await ImageLoader.shared.image(for: url, headers: headers)
            withAnimation(.easeIn(duration: 0.2)) { image = loaded }
        }
    }
}
