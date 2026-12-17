import SwiftUI
import ReaderCore
import ReaderPersistence

struct ExtensionsView: View {
    @Environment(AppState.self) private var app
    @State private var sources: [InstalledSource] = []
    @State private var repos: [RepoInfo] = []
    @State private var pending: InstalledSource?
    @State private var repoURL = ""
    @State private var repoError: String?

    var body: some View {
        List {
            Section {
                if sources.isEmpty {
                    Text("No sources installed. Add a repository below to get started.")
                        .foregroundStyle(Theme.textSecondary)
                }
                ForEach(sources, id: \.manifest.id) { src in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(src.manifest.name).font(.app(17, .medium))
                            Text("\(src.manifest.kind.displayName) · \(src.manifest.lang.uppercased()) · v\(src.manifest.version)")
                                .font(.app(13)).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { src.enabled },
                            set: { on in
                                if on { pending = src }            // never enabled without explicit approval
                                else { Task { await setEnabled(src, false) } }
                            })).labelsHidden()
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { Task { await remove(src) } }
                    }
                }
            } header: { Text("Sources") }

            Section {
                ForEach(repos) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name).font(.app(16, .medium))
                        Text(r.url).font(.app(12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) {
                            Task { try? await app.db.removeRepo(url: r.url); await reload() }
                        }
                    }
                }
                TextField("https://example.com/index.json", text: $repoURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                Button("Add repository") { Task { await addRepo() } }
                    .disabled(repoURL.trimmingCharacters(in: .whitespaces).isEmpty)
                if let repoError { Text(repoError).font(.app(13)).foregroundStyle(.red) }
            } header: { Text("Repositories") } footer: {
                Text("Repositories are saved now; downloading and verifying source packages from them arrives in Phase 3. Only add repositories you trust.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Extensions")
        .task { await reload() }
        .alert("Enable \(pending?.manifest.name ?? "source")?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("Enable") {
                if let p = pending { Task { await setEnabled(p, true) } }
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text("This source's code runs inside the app and may contact: \(pending?.manifest.domains.joined(separator: ", ") ?? "—"). Only enable sources you trust.")
        }
    }

    private func reload() async {
        sources = (try? await app.db.installedSources()) ?? []
        repos = (try? await app.db.repos()) ?? []
        app.installedSourceCount = sources.count
    }

    private func setEnabled(_ src: InstalledSource, _ on: Bool) async {
        try? await app.db.setSourceEnabled(src.manifest.id, on)
        await reload()
    }

    private func remove(_ src: InstalledSource) async {
        try? await app.db.removeSource(src.manifest.id)
        await reload()
    }

    private func addRepo() async {
        let text = repoURL.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), url.scheme == "https", url.host != nil else {
            repoError = "Enter a valid https:// URL."; return
        }
        repoError = nil
        try? await app.db.addRepo(url: text, name: url.host ?? text)
        repoURL = ""
        await reload()
    }
}
