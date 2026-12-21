import SwiftUI
import WebKit
import ReaderCore
import ReaderRuntime

/// Everything the verification sheet needs: which source, and where / as which browser to open.
struct VerifyRequest: Identifiable {
    let id = UUID()
    let sourceId: SourceID
    let sourceName: String
    let target: VerificationTarget
}

enum VerifyEvent {
    case loading
    case waiting
    case cleared([HTTPCookie])
    case failed(String)
}

// MARK: - Sheet

/// Opens the site in an in-app browser so the person can pass its "checking your browser" page themselves.
/// When the site hands out its clearance cookie, the cookie and the browser identity it was earned with are
/// kept, and the source works again. Nothing is solved automatically.
struct VerifyAccessSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: VerifyRequest
    let onFinish: (Bool) -> Void

    enum Phase: Equatable { case loading, waiting, verified, failed(String) }

    @State private var phase: Phase = .loading
    @State private var reloadToken = 0
    @State private var captureToken = 0
    @State private var finished = false

    private var host: String { request.target.url.host ?? request.target.domain }

    var body: some View {
        VStack(spacing: 14) {
            header
            siteCard
            webArea
            footer
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
        .background(Theme.bgBase.ignoresSafeArea())
        .interactiveDismissDisabled(true)           // the page scrolls and drags; only the close button leaves
        .onDisappear { if !finished { onFinish(false) } }
    }

    // MARK: Pieces

    private var header: some View {
        ZStack {
            Text("Verify Access").font(.app(20, .semibold)).foregroundStyle(.white)
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 52, height: 52).background(Color.black.opacity(0.55), in: Circle())
                        .overlay(Circle().stroke(Theme.stroke, lineWidth: 1))
                }
                .accessibilityLabel("Close")
                Spacer()
            }
        }
        .padding(.top, 14)
    }

    private var siteCard: some View {
        HStack(spacing: 14) {
            Text(String(request.sourceName.prefix(1)).uppercased())
                .font(.app(20, .semibold)).foregroundStyle(Theme.accent)
                .frame(width: 48, height: 48)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 3) {
                Text(request.sourceName).font(.app(17, .medium)).foregroundStyle(.white).lineLimit(1)
                Label(host, systemImage: "lock.fill").font(.app(13)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer()
        }
        .padding(14).glassCard(corner: 26)
    }

    private var webArea: some View {
        VerifyWebView(target: request.target, reloadToken: reloadToken, captureToken: captureToken, onEvent: handle)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
            .overlay {
                if phase == .verified {
                    ZStack {
                        Color.black.opacity(0.55)
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(Theme.accent)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: phase)
    }

    @ViewBuilder private var footer: some View {
        switch phase {
        case .loading:
            HStack(spacing: 10) {
                ProgressView().tint(Theme.accent)
                Text("Loading \(host)…").font(.app(15)).foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: 54)
        case .waiting:
            VStack(spacing: 12) {
                Text("Finish the check above. This window closes by itself once the site lets you through.")
                    .font(.app(14)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    pill("Reload", icon: "arrow.clockwise", filled: false) { reloadToken += 1 }
                    pill("I'm through", icon: "checkmark", filled: true) { captureToken += 1 }
                }
            }
        case .verified:
            Label("Verified. Taking you back…", systemImage: "checkmark.circle.fill")
                .font(.app(16, .medium)).foregroundStyle(Theme.accent).frame(maxWidth: .infinity, minHeight: 54)
        case .failed(let message):
            VStack(spacing: 12) {
                Text(message).font(.app(14)).foregroundStyle(.orange).multilineTextAlignment(.center)
                pill("Try again", icon: "arrow.clockwise", filled: true) { reloadToken += 1 }
            }
        }
    }

    private func pill(_ title: String, icon: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.app(16, .semibold))
                .foregroundStyle(filled ? Theme.accentInk : .white)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(filled ? Theme.accent : Color.white.opacity(0.08), in: Capsule())
        }
    }

    // MARK: Events

    private func handle(_ event: VerifyEvent) {
        guard !finished else { return }
        switch event {
        case .loading: if phase != .verified { phase = .loading }
        case .waiting: if phase != .verified { phase = .waiting }
        case .failed(let message): if phase != .verified { phase = .failed(message) }
        case .cleared(let cookies): complete(with: cookies)
        }
    }

    /// Keeps the clearance: cookies go to the app's cookie jar (which every request already uses), and the
    /// browser identity they were earned with is remembered so requests present the same one.
    private func complete(with cookies: [HTTPCookie]) {
        guard !finished else { return }
        finished = true
        for cookie in cookies { HTTPCookieStorage.shared.setCookie(cookie) }
        let clearance = cookies.first { $0.name == "cf_clearance" }
        let expiry = clearance?.expiresDate ?? Date().addingTimeInterval(6 * 3600)
        VerificationStore.shared.record(VerifiedSession(domain: request.target.domain,
                                                        userAgent: request.target.userAgent,
                                                        verifiedAt: Date(), expiresAt: expiry))
        phase = .verified
        Task {
            try? await Task.sleep(for: .seconds(0.9))
            onFinish(true)
            dismiss()
        }
    }
}

// MARK: - Web view

struct VerifyWebView: UIViewRepresentable {
    let target: VerificationTarget
    let reloadToken: Int
    let captureToken: Int
    let onEvent: (VerifyEvent) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()       // nothing from this page lingers in the app
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.customUserAgent = target.userAgent                  // the clearance is tied to this identity
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.isOpaque = false
        web.backgroundColor = UIColor(Theme.bgBase)
        web.scrollView.backgroundColor = UIColor(Theme.bgBase)
        context.coordinator.attach(web)
        web.load(URLRequest(url: target.url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply(reloadToken: reloadToken, captureToken: captureToken)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) { coordinator.detach() }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        var parent: VerifyWebView
        private weak var web: WKWebView?
        private var lastStatus: Int?
        private var done = false
        private var poll: Task<Void, Never>?
        private var reloadSeen = 0
        private var captureSeen = 0

        init(_ parent: VerifyWebView) { self.parent = parent }

        func attach(_ web: WKWebView) {
            self.web = web
            web.configuration.websiteDataStore.httpCookieStore.add(self)
            // Some checks finish without a navigation, so look again every moment until they are through.
            poll = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1.5))
                    await self?.check(force: false)
                }
            }
        }

        func detach() {
            poll?.cancel(); poll = nil
            web?.configuration.websiteDataStore.httpCookieStore.remove(self)
            web?.stopLoading()
        }

        func apply(reloadToken: Int, captureToken: Int) {
            if reloadToken != reloadSeen {
                reloadSeen = reloadToken
                done = false; lastStatus = nil
                Task { self.parent.onEvent(.loading) }          // not during a view update
                web?.load(URLRequest(url: parent.target.url))
            }
            if captureToken != captureSeen {
                captureSeen = captureToken
                Task { await self.check(force: true) }
            }
        }

        // MARK: Navigation

        private func allows(host: String?) -> Bool {
            guard let host else { return false }
            return VerificationStore.host(host, isCoveredBy: parent.target.domain)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
            if navigationAction.targetFrame?.isMainFrame ?? true {
                // The page itself may only stay on the site being verified, over https.
                decisionHandler(url.scheme == "about" || (url.scheme == "https" && allows(host: url.host)) ? .allow : .cancel)
            } else {
                decisionHandler(.allow)                          // the check's own frames (e.g. its widget)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
                lastStatus = http.statusCode
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            if !done { parent.onEvent(.loading) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !done else { return }
            parent.onEvent(.waiting)
            Task { await self.check(force: false) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            fail(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }

        private func fail(_ error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            guard !done else { return }
            parent.onEvent(.failed(error.localizedDescription))
        }

        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor in await self.check(force: false) }
        }

        // MARK: Deciding that the check is through

        /// Through = the site handed out its clearance cookie, or the page now loads normally (2xx, on the
        /// site, no check wording left). `force` is the person saying they are through.
        func check(force: Bool) async {
            guard !done, let web else { return }
            let all = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
            let mine = all.filter {
                allows(host: $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
            }
            var passed = force || mine.contains { $0.name == "cf_clearance" }
            if !passed {
                let probe = await pageText(of: web)
                let okStatus = lastStatus.map { (200..<300).contains($0) } ?? false
                let onSite = allows(host: web.url?.host)
                passed = okStatus && onSite && !ChallengeDetector.looksLikeChallengePage(probe)
            }
            guard passed, !done else { return }
            done = true
            parent.onEvent(.cleared(mine))
        }

        private func pageText(of web: WKWebView) async -> String {
            let script = "(document.title || '') + ' ' + ((document.body && document.body.innerText) || '').slice(0, 600)"
            return (try? await web.evaluateJavaScript(script)) as? String ?? ""
        }
    }
}

// MARK: - Presenting it

private struct VerificationSheetModifier: ViewModifier {
    @Environment(AppState.self) private var app
    @Binding var request: VerifyRequest?

    func body(content: Content) -> some View {
        content.sheet(item: $request) { req in
            VerifyAccessSheet(request: req) { ok in app.verificationFinished(req, success: ok) }
                .presentationDetents([.large])
                .presentationCornerRadius(44)
                .presentationBackground(Theme.bgBase)
        }
    }
}

extension View {
    /// Shows the verification sheet whenever `request` is set. Attach it to the view that is closest to
    /// where the person is: a sheet cannot be shown from behind another sheet or a full-screen cover.
    func verificationSheet(_ request: Binding<VerifyRequest?>) -> some View {
        modifier(VerificationSheetModifier(request: request))
    }
}

// MARK: - Banner

/// Shown above any screen when a source is blocked by a browser check. One tap opens the verification sheet.
struct VerificationBanner: View {
    @Environment(AppState.self) private var app
    @State private var names: [String: String] = [:]

    private var firstId: SourceID? { app.challengedSources.keys.sorted().first }

    var body: some View {
        if let id = firstId {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.shield.fill").font(.system(size: 20)).foregroundStyle(Color.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(names[id] ?? "A source") needs a quick check")
                        .font(.app(15, .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text("Its site wants to confirm you're a person.")
                        .font(.app(12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                Button { app.beginVerification(sourceId: id) } label: {
                    Text("Verify").font(.app(15, .semibold)).foregroundStyle(Theme.accentInk)
                        .padding(.horizontal, 16).frame(height: 38).background(Theme.accent, in: Capsule())
                }
                Button { VerificationStore.shared.clearChallenge(sourceId: id) } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.bgBase.opacity(0.92), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Color.orange.opacity(0.35), lineWidth: 1))
            .padding(.horizontal, 12).padding(.top, 6)
            .transition(.move(edge: .top).combined(with: .opacity))
            .task(id: app.challengedSources.keys.sorted()) {
                let installed = (try? await app.db.installedSources()) ?? []
                names = Dictionary(installed.map { ($0.id, $0.manifest.name) }, uniquingKeysWith: { first, _ in first })
            }
        }
    }
}
