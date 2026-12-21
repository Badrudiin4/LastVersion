import SwiftUI
import ReaderCore
import ReaderPersistence
import ReaderRuntime

extension SourceManifest {
    /// Paperback sources carry "1.2.3" packed into one integer (1_002_003); show it the way people write it.
    var displayVersion: String {
        guard engine == .paperback else { return "v\(version)" }
        return "v\(version / 1_000_000).\((version / 1_000) % 1_000).\(version % 1_000)"
    }

    /// Paperback sources that publish "needs a browser check" (and any source that already hit one).
    var announcesVerification: Bool { capabilities.contains("challenge") }

    var languageName: String {
        if lang == "multi" { return "Multiple languages" }
        return Locale.current.localizedString(forLanguageCode: lang)?.capitalized ?? lang.uppercased()
    }

    /// The website a browser check would be for.
    var siteHost: String? { homepage.flatMap { URL(string: $0)?.host } }
}

/// Per-source settings: verify access to the site, clear what was cached, reset the source's choices.
struct SourceSettingsSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let source: InstalledSource

    @State private var verifying: VerifyRequest?
    @State private var notice: String?
    @State private var confirmingReset = false

    private var manifest: SourceManifest { source.manifest }
    private var blocked: Bool { app.challengedSources[source.id] != nil }

    private var status: VerificationStatus {
        guard let host = manifest.siteHost else { return .none }
        return VerificationStore.shared.status(forHost: host)
    }

    var body: some View {
        let _ = app.verificationVersion          // refresh when a site is verified or forgotten
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                sourceCard
                verifySection
                maintenanceSection
                if let notice {
                    Text(notice).font(.app(14)).foregroundStyle(Theme.textSecondary).padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 40)
        }
        .background(Theme.bgBase.ignoresSafeArea())
        .verificationSheet($verifying)
        .confirmationDialog("Reset settings for \(manifest.name)?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { resetSettings() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It goes back to showing in For you and in search, and the site's verification and cached data are cleared.")
        }
    }

    // MARK: Pieces

    private var header: some View {
        ZStack {
            Text("Source Settings").font(.app(20, .semibold)).foregroundStyle(.white)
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

    private var sourceCard: some View {
        HStack(spacing: 16) {
            Text(String(manifest.name.prefix(1)).uppercased())
                .font(.app(26, .semibold)).foregroundStyle(Theme.accent)
                .frame(width: 64, height: 64)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(manifest.name).font(.app(22, .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(manifest.displayVersion).font(.app(17)).foregroundStyle(Theme.textSecondary)
                }
                Text(manifest.languageName).font(.app(17)).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(18).glassCard(corner: 30)
    }

    private var verifySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("Verify Access")
            VStack(alignment: .leading, spacing: 0) {
                statusRow
                divider
                Button { startVerification() } label: {
                    rowLabel("Re-Verify \(manifest.name) Access", icon: "checkmark.shield")
                }
                .disabled(manifest.siteHost == nil && !blocked)
            }
            .glassCard(corner: 30)
            Text("Open this if \(manifest.name) fails to load.")
                .font(.app(14)).foregroundStyle(Theme.textSecondary).padding(.horizontal, 8)
        }
    }

    private var statusRow: some View {
        HStack(spacing: 12) {
            Image(systemName: statusIcon).font(.system(size: 18, weight: .semibold)).foregroundStyle(statusTint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(statusTitle).font(.app(16, .medium)).foregroundStyle(.white)
                if let detail = statusDetail {
                    Text(detail).font(.app(13)).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
    }

    private var maintenanceSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { clearCache() } label: { rowLabel("Clear Source Cache", icon: nil) }
            divider
            Button { confirmingReset = true } label: { rowLabel("Reset Settings", icon: nil) }
        }
        .glassCard(corner: 30)
    }

    private var divider: some View {
        Rectangle().fill(Theme.stroke).frame(height: 1).padding(.leading, 20)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text).font(.app(17, .semibold)).foregroundStyle(Theme.textSecondary).padding(.horizontal, 8)
    }

    private func rowLabel(_ text: String, icon: String?) -> some View {
        HStack(spacing: 12) {
            Text(text).font(.app(18, .medium)).foregroundStyle(Theme.accent)
            Spacer()
            if let icon { Image(systemName: icon).foregroundStyle(Theme.accent) }
        }
        .padding(.horizontal, 20).frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: Status

    private var statusIcon: String {
        switch status {
        case .verified: return "checkmark.seal.fill"
        case .expired: return "clock.badge.exclamationmark"
        case .none: return blocked ? "exclamationmark.shield.fill" : "shield"
        }
    }

    private var statusTint: Color {
        switch status {
        case .verified: return Theme.accent
        case .expired: return .orange
        case .none: return blocked ? .orange : Theme.textSecondary
        }
    }

    private var statusTitle: String {
        switch status {
        case .verified: return blocked ? "Verified, but the site asked again" : "Verified"
        case .expired: return "Verification expired"
        case .none: return blocked ? "Needs verification" : (manifest.announcesVerification ? "Not verified yet" : "No check needed so far")
        }
    }

    private var statusDetail: String? {
        switch status {
        case .verified(let until):
            guard let until else { return manifest.siteHost }
            return "Good until \(until.formatted(date: .abbreviated, time: .shortened))"
        case .expired: return "Verify again to keep \(manifest.name) loading."
        case .none: return manifest.siteHost.map { "Site: \($0)" }
        }
    }

    // MARK: Actions

    private func startVerification() {
        notice = nil
        Task {
            do { verifying = try await app.makeVerifyRequest(sourceId: source.id) }
            catch { notice = error.localizedDescription }
        }
    }

    private func clearCache() {
        Task {
            await app.runtime.clearCache(for: source.id)
            await ImageLoader.shared.clearMemory()
            app.runtimeEpoch += 1
            notice = "Cached pages and covers for \(manifest.name) were cleared."
        }
    }

    private func resetSettings() {
        app.scope.setBrowse(source.id, true)
        app.scope.setSearch(source.id, true)
        if app.scope.selected(source.section) == source.id { app.scope.select(nil, for: source.section) }
        forgetVerification()
        Task {
            await app.runtime.clearCache(for: source.id)
            await ImageLoader.shared.clearMemory()
            app.runtimeEpoch += 1
            notice = "\(manifest.name) was reset."
        }
    }

    /// Forgets the verified session and the site's cookies, so the next request starts fresh.
    private func forgetVerification() {
        VerificationStore.shared.clearChallenge(sourceId: source.id)
        guard let host = manifest.siteHost else { return }
        let domain = VerificationStore.baseDomain(of: host)
        VerificationStore.shared.remove(domain: domain)
        let jar = HTTPCookieStorage.shared
        for cookie in jar.cookies ?? [] where VerificationStore.host(cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                                                                      isCoveredBy: domain) {
            jar.deleteCookie(cookie)
        }
    }
}
