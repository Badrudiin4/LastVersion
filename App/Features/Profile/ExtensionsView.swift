import SwiftUI
import ReaderCore
import ReaderPersistence
import ReaderRuntime

private enum ExtensionsTab: Hashable { case installed, available, repositories }

struct ExtensionsView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var section: SourceKind = .manga
    @State private var tab: ExtensionsTab = .installed
    @State private var sources: [InstalledSource] = []
    @State private var repos: [RepoInfo] = []
    @State private var reviewing: InstalledSource?
    @State private var settingsSource: InstalledSource?
    @State private var verifying: VerifyRequest?
    @State private var verifyNotice: String?
    @State private var repoURL = ""
    @State private var repoError: String?
    @State private var listings: [RepoListing] = []
    @State private var loadingAvailable = false
    @State private var installing: Set<String> = []
    @State private var installError: [String: String] = [:]
    @State private var query = ""
    @AppStorage("extensions.showAdult") private var showAdult = false

    private var inSection: [InstalledSource] { sources.filter { $0.section == section } }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(spacing: 14) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").font(.system(size: 20, weight: .semibold))
                            .frame(width: 54, height: 54).background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    Text("Extensions").font(.app(26, .semibold))
                    Spacer()
                }
                .padding(12).glassCard(corner: 38)

                PillSelector(items: [PillItem(id: ExtensionsTab.installed, title: "Installed"),
                                     PillItem(id: .available, title: "Available"),
                                     PillItem(id: .repositories, title: "Repos")],
                             selection: $tab)

                switch tab {
                case .installed:
                    PillSelector(items: [PillItem(id: SourceKind.manga, title: "Manga", icon: "book.closed"),
                                         PillItem(id: SourceKind.comic, title: "Comics", icon: "text.bubble")],
                                 selection: $section)
                    installed
                case .available:
                    available
                case .repositories:
                    repositories
                }
            }
            .padding(16).padding(.bottom, 40)
        }
        .appScreen()
        .task { await reload() }
        .task(id: tab) { if tab == .available { await loadAvailable() } }
        .sheet(item: $reviewing) { src in
            PermissionReviewSheet(source: src) { await afterChange() }
                .presentationDetents([.large])
                .presentationBackground(Theme.bgBase)
        }
        .sheet(item: $settingsSource) { src in
            SourceSettingsSheet(source: src)
                .presentationDetents([.large])
                .presentationCornerRadius(44)
                .presentationBackground(Theme.bgBase)
        }
        .verificationSheet($verifying)
        .alert("Couldn't open verification", isPresented: Binding(
            get: { verifyNotice != nil }, set: { if !$0 { verifyNotice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(verifyNotice ?? "") }
    }

    // MARK: Installed

    @ViewBuilder private var installed: some View {
        if inSection.isEmpty {
            EmptyState(icon: "puzzlepiece.extension",
                       title: "No \(section.displayName.lowercased()) sources",
                       message: sources.isEmpty
                           ? "Add a repository, then install a source. Nothing is installed or enabled automatically."
                           : "Sources you move to \(section.displayName) appear here. Use the menu on a source to change its section.")
        } else {
            ForEach(inSection) { src in sourceCard(src) }
        }
    }

    private func sourceCard(_ src: InstalledSource) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Text(String(src.manifest.name.prefix(1)).uppercased())
                    .font(.app(22, .semibold)).foregroundStyle(Theme.accent)
                    .frame(width: 56, height: 56).background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 6) {
                    Text(src.manifest.name).font(.app(19, .medium)).lineLimit(1)
                    HStack(spacing: 6) {
                        badge(src.manifest.lang.uppercased())
                        badge(src.manifest.displayVersion, tint: true)
                        if src.needsPermissionReview { badge("Review needed", warning: true) }
                        switch verificationState(of: src) {
                        case .verified: badge("Verified", tint: true)
                        case .needed: badge("Needs verification", warning: true)
                        case nil: EmptyView()
                        }
                    }
                }
                Spacer(minLength: 6)
                Toggle("", isOn: Binding(
                    get: { src.enabled },
                    set: { on in
                        if !on { Task { await setEnabled(src, false) } }
                        else if src.needsPermissionReview { reviewing = src }
                        else { Task { await setEnabled(src, true) } }
                    })).labelsHidden().tint(Theme.accent)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { ForEach(src.manifest.types, id: \.self) { badge($0.title) } }
            }
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Menu {
                            Picker("Library section", selection: Binding(
                                get: { src.section }, set: { new in Task { await move(src, to: new) } })) {
                                Text("Manga").tag(SourceKind.manga)
                                Text("Comics").tag(SourceKind.comic)
                            }
                        } label: {
                            Label("Section: \(src.section.displayName)", systemImage: "square.grid.2x2")
                                .font(.app(14, .medium)).padding(.horizontal, 14).frame(height: 38)
                                .background(Color.white.opacity(0.07), in: Capsule())
                        }
                        Menu {
                            Toggle("Show in For you", isOn: Binding(
                                get: { app.scope.inBrowse(src.id) }, set: { app.scope.setBrowse(src.id, $0) }))
                            Toggle("Include in search", isOn: Binding(
                                get: { app.scope.inSearch(src.id) }, set: { app.scope.setSearch(src.id, $0) }))
                        } label: {
                            Label("Show in…", systemImage: "line.3.horizontal.decrease.circle")
                                .font(.app(14, .medium)).padding(.horizontal, 14).frame(height: 38)
                                .background(Color.white.opacity(0.07), in: Capsule())
                        }
                        Button { reviewing = src } label: {
                            Label("Permissions", systemImage: "lock.shield")
                                .font(.app(14, .medium)).padding(.horizontal, 14).frame(height: 38)
                                .background(Color.white.opacity(0.07), in: Capsule())
                        }
                        if let state = verificationState(of: src) {
                            Button { startVerification(src) } label: {
                                Label(state == .verified ? "Re-verify" : "Verify", systemImage: "checkmark.shield")
                                    .font(.app(14, .semibold))
                                    .foregroundStyle(state == .verified ? Color.white : Theme.accentInk)
                                    .padding(.horizontal, 14).frame(height: 38)
                                    .background(state == .verified ? Color.white.opacity(0.07) : Theme.accent, in: Capsule())
                            }
                        }
                        Button { settingsSource = src } label: {
                            Label("Settings", systemImage: "gearshape")
                                .font(.app(14, .medium)).padding(.horizontal, 14).frame(height: 38)
                                .background(Color.white.opacity(0.07), in: Capsule())
                        }
                    }
                }
                Menu {
                    Button("Source Settings", systemImage: "gearshape") { settingsSource = src }
                    Button("Remove", systemImage: "trash", role: .destructive) { Task { await remove(src) } }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 38, height: 38).background(Color.white.opacity(0.07), in: Circle())
                }
            }
            .foregroundStyle(.white)
        }
        .padding(18).glassCard(corner: 30)
    }

    private func badge(_ text: String, tint: Bool = false, warning: Bool = false) -> some View {
        Text(text).font(.app(12, .medium))
            .foregroundStyle(warning ? Color.orange : (tint ? Theme.accent : .white.opacity(0.8)))
            .padding(.horizontal, 10).frame(height: 26)
            .background((warning ? Color.orange : tint ? Theme.accent : Color.white).opacity(0.14), in: Capsule())
    }

    // MARK: Verification

    private enum VerificationState { case verified, needed }

    /// nil = this source has never needed a browser check.
    private func verificationState(of src: InstalledSource) -> VerificationState? {
        _ = app.verificationVersion                      // re-render when a site is verified or forgotten
        if let host = src.manifest.siteHost, case .verified = VerificationStore.shared.status(forHost: host) {
            return .verified
        }
        if src.manifest.announcesVerification || app.challengedSources[src.id] != nil { return .needed }
        return nil
    }

    private func startVerification(_ src: InstalledSource) {
        Task {
            do { verifying = try await app.makeVerifyRequest(sourceId: src.id) }
            catch { verifyNotice = error.localizedDescription }
        }
    }

    // MARK: Available

    private var availableItems: [(entry: IndexEntry, repo: RepoInfo, key: String?)] {
        var out: [(IndexEntry, RepoInfo, String?)] = []
        for l in listings {
            guard let index = l.index else { continue }
            for e in index.extensions { out.append((e, l.repo, index.signingKey)) }
        }
        let q = query.trimmingCharacters(in: .whitespaces)
        return out.filter { q.isEmpty || $0.0.name.localizedCaseInsensitiveContains(q) || $0.0.id.localizedCaseInsensitiveContains(q) }
            .map { (entry: $0.0, repo: $0.1, key: $0.2) }
    }

    @ViewBuilder private var available: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.accent)
            TextField("Search extensions", text: $query).autocorrectionDisabled()
            if loadingAvailable { ProgressView().tint(Theme.accent) }
            else { Button { Task { await loadAvailable() } } label: { Image(systemName: "arrow.clockwise") } }
        }
        .font(.app(17)).padding(.horizontal, 20).frame(height: 54).glassCard(corner: 27)

        ToggleRow(title: "Show adult sources", isOn: $showAdult).padding(.horizontal, 6)
        ForEach(listings.filter { $0.error != nil }) { l in
            Text("\(l.repo.name): \(l.error ?? "")").font(.app(13)).foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if repos.isEmpty {
            EmptyState(icon: "tray", title: "No repositories", message: "Add a repository on the Repos tab first.",
                       actionTitle: "Add a repository") { tab = .repositories }
        } else if availableItems.isEmpty && !loadingAvailable {
            EmptyState(icon: "puzzlepiece.extension", title: "Nothing available",
                       message: "Your repositories don't list any extensions yet.")
        }
        ForEach(availableItems.filter { showAdult || !($0.entry.adult ?? false) }, id: \.entry.id) { item in
            availableCard(item.entry, item.repo, item.key)
        }
    }

    private func availableCard(_ e: IndexEntry, _ repo: RepoInfo, _ key: String?) -> some View {
        let installedVersion = sources.first { $0.id == e.id }?.manifest.version
        let busy = installing.contains(e.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Text(String(e.name.prefix(1)).uppercased()).font(.app(22, .semibold)).foregroundStyle(Theme.accent)
                    .frame(width: 56, height: 56).background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 6) {
                    Text(e.name).font(.app(19, .medium)).lineLimit(1)
                    HStack(spacing: 6) {
                        badge(e.lang.uppercased())
                        if e.engine == .paperback { badge("Paperback", tint: true) } else { badge("v\(e.version)", tint: true) }
                        if e.needsVerification == true { badge("Needs verification", warning: true) }
                        if e.sha256 == nil { badge("No checksum", warning: true) }
                        else { badge(key == nil ? "Unsigned" : "Signed", warning: key == nil) }
                    }
                }
                Spacer(minLength: 6)
                Button { Task { await install(e, repo, key) } } label: {
                    Group {
                        if busy { ProgressView().tint(Theme.accentInk) }
                        else if let v = installedVersion, v >= e.version { Image(systemName: "checkmark") }
                        else { Image(systemName: installedVersion == nil ? "arrow.down" : "arrow.triangle.2.circlepath") }
                    }
                    .font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.accentInk)
                    .frame(width: 54, height: 54).background(Theme.accent.opacity(installedVersion.map { $0 >= e.version } ?? false ? 0.4 : 1), in: Circle())
                }
                .disabled(busy || (installedVersion.map { $0 >= e.version } ?? false))
            }
            if e.engine == .paperback {
                Text("Contacts: any public website. This format can't list its sites in advance.")
                    .font(.app(12)).foregroundStyle(Theme.textSecondary)
            } else if let domains = e.domains, !domains.isEmpty {
                Text("Contacts: " + domains.joined(separator: ", ")).font(.app(12)).foregroundStyle(Theme.textSecondary).lineLimit(2)
            }
            if let notes = e.notes { Text(notes).font(.app(12)).foregroundStyle(.orange) }
            if let err = installError[e.id] { Text(err).font(.app(13)).foregroundStyle(.red) }
        }
        .padding(18).glassCard(corner: 30)
    }

    // MARK: Repositories

    @ViewBuilder private var repositories: some View {
        ForEach(repos) { r in
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.name).font(.app(17, .medium))
                    Text(r.url).font(.app(12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    if let fp = r.keyFingerprint {
                        Text("Signing key \(fp.prefix(16))…").font(.app(11)).foregroundStyle(Theme.accent)
                    }
                }
                Spacer()
                Button { Task { try? await app.db.removeRepo(url: r.url); await reload() } } label: {
                    Image(systemName: "trash").foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(18).glassCard(corner: 26)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("Add repository").font(.app(18, .medium)).foregroundStyle(Theme.accent)
            TextField("https://…/index.json or a Paperback repo folder", text: $repoURL)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .font(.app(16)).padding(.horizontal, 16).frame(height: 50)
                .background(Color.white.opacity(0.06), in: Capsule())
            if let repoError { Text(repoError).font(.app(13)).foregroundStyle(.red) }
            Button { Task { await addRepo() } } label: {
                Text("Add").font(.app(16, .semibold)).foregroundStyle(Theme.accentInk)
                    .frame(maxWidth: .infinity, minHeight: 48).background(Theme.accent, in: Capsule())
            }
            .disabled(repoURL.trimmingCharacters(in: .whitespaces).isEmpty)
            Text("Extensions you install are verified against the repository's checksum (and signature, if it signs) and start disabled. You can also open a link like reader://add-repo?url=https://… (you will be asked to confirm). Only add repositories you trust.")
                .font(.app(13)).foregroundStyle(Theme.textSecondary)
        }
        .padding(20).glassCard(corner: 30)
    }

    // MARK: Actions

    private func reload() async {
        sources = (try? await app.db.installedSources()) ?? []
        repos = (try? await app.db.repos()) ?? []
        app.installedSourceCount = sources.count
    }

    /// After anything that changes which sources may run: reload, re-prepare the runtime, retry blocked images.
    private func afterChange() async {
        await reload()
        await app.runtime.prepare()
        app.runtimeEpoch += 1
    }

    private func loadAvailable() async {
        loadingAvailable = true
        defer { loadingAvailable = false }
        await reload()
        listings = await app.repos.listings()
        repos = (try? await app.db.repos()) ?? repos      // picks up names and pinned keys
    }

    private func install(_ e: IndexEntry, _ repo: RepoInfo, _ key: String?) async {
        installing.insert(e.id); installError[e.id] = nil
        defer { installing.remove(e.id) }
        do {
            try await app.repos.install(e, from: repo, signingKey: key)
            await app.runtime.evict(e.id)
            await afterChange()
        } catch {
            installError[e.id] = error.localizedDescription
        }
    }

    private func setEnabled(_ src: InstalledSource, _ on: Bool) async {
        try? await app.db.setSourceEnabled(src.id, on)
        await afterChange()
    }

    private func move(_ src: InstalledSource, to new: SourceKind) async {
        try? await app.db.setSourceSection(src.id, new)
        await reload()
    }

    private func remove(_ src: InstalledSource) async {
        await app.downloads.deleteFiles(sourceId: src.id)
        await app.runtime.evict(src.id)
        try? await app.repos.uninstall(src.id)
        await afterChange()
    }

    private func addRepo() async {
        let text = repoURL.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), url.scheme == "https", url.host != nil else {
            repoError = "Enter a valid https:// URL."; return
        }
        repoError = nil
        let resolved = await app.repos.resolveRepositoryURL(url)
        try? await app.db.addRepo(url: resolved, name: url.host ?? text)
        repoURL = ""
        await reload()
    }
}

struct PermissionReviewSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let source: InstalledSource
    let onChange: () async -> Void

    private var m: SourceManifest { source.manifest }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(m.name).font(.app(26, .semibold))
                    Text("v\(m.version)\(m.author.map { " · by \($0)" } ?? "")")
                        .font(.app(15)).foregroundStyle(Theme.textSecondary)
                }

                SettingsCard("What it does") {
                    ForEach(m.types, id: \.self) { t in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.app(16, .medium))
                            Text(t.summary).font(.app(14)).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }

                SettingsCard("It is asking for") {
                    if m.permissions.isEmpty { Text("No special permissions.").font(.app(15)).foregroundStyle(Theme.textSecondary) }
                    ForEach(m.permissions, id: \.self) { p in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: p.icon).frame(width: 28).foregroundStyle(p.isSensitive ? Color.orange : Theme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(p.title).font(.app(16, .medium))
                                    if source.grantedPermissions.contains(p) {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                                    }
                                }
                                Text(p.detail).font(.app(14)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                }

                if !m.domains.isEmpty {
                    let any = m.domains.contains("*")
                    SettingsCard("Websites it can contact",
                                 footer: any ? "This extension format can't list its sites in advance, so it may contact any public website. Addresses on your local network and raw IP addresses are always blocked."
                                             : "Requests to any other address are blocked, including redirects.") {
                        ForEach(m.domains, id: \.self) { Text($0 == "*" ? "Any public website" : $0).font(.app(15, .medium)) }
                    }
                }
                if m.engine == .paperback {
                    Text("This is a third-party Paperback source. It was downloaded without a checksum, so only install it from a repository you trust.")
                        .font(.app(13)).foregroundStyle(.orange)
                }

                Text("This extension's code runs inside the app, isolated from your library and files except through the permissions above. Only continue if you trust where it came from.")
                    .font(.app(13)).foregroundStyle(Theme.textSecondary)

                if source.enabled && !source.needsPermissionReview {
                    Button { Task { try? await app.db.revokePermissions(source.id); await onChange(); dismiss() } } label: {
                        Text("Revoke and disable").font(.app(17, .semibold)).foregroundStyle(.red)
                            .frame(maxWidth: .infinity, minHeight: 54).background(Color.red.opacity(0.14), in: Capsule())
                    }
                } else {
                    Button { Task { await grant() } } label: {
                        Text("Allow and enable").font(.app(17, .semibold)).foregroundStyle(Theme.accentInk)
                            .frame(maxWidth: .infinity, minHeight: 54).background(Theme.accent, in: Capsule())
                    }
                }
                Button("Cancel") { dismiss() }
                    .font(.app(16, .medium)).foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity)
            }
            .padding(20).padding(.bottom, 30)
        }
    }

    private func grant() async {
        try? await app.db.grantPermissions(source.id, Set(m.permissions))
        try? await app.db.setSourceEnabled(source.id, true)
        await onChange()
        dismiss()
    }
}
