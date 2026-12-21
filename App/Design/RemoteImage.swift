import SwiftUI
import UIKit

/// Loads and caches images. Network requests come pre-authorised from the extension runtime
/// (declared hosts only, with the source's headers); file URLs are downloaded chapters.
actor ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSURL, UIImage>()

    func clearMemory() { cache.removeAllObjects() }

    func image(for request: URLRequest) async -> UIImage? {
        guard let url = request.url else { return nil }
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        let loaded: UIImage?
        if url.isFileURL {
            loaded = UIImage(contentsOfFile: url.path)
        } else {
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return nil }
            loaded = UIImage(data: data)
        }
        guard let loaded else { return nil }
        cache.setObject(loaded, forKey: url as NSURL)
        return loaded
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
        .task(id: "\(url?.absoluteString ?? "")|\(app.runtimeEpoch)") {
            guard let url, let request = app.gateway.imageRequest(url: url, sourceId: sourceId) else { return }
            let loaded = await ImageLoader.shared.image(for: request)
            withAnimation(.easeIn(duration: 0.2)) { image = loaded }
        }
    }
}
