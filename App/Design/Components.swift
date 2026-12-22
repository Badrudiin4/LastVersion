import SwiftUI
import ReaderCore

// MARK: Header

struct AvatarBadge: View {
    let count: Int
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Circle().fill(Color.white.opacity(0.08))
                .frame(width: 60, height: 60)
                .overlay(Image(systemName: "person.fill").font(.system(size: 24)).foregroundStyle(.white.opacity(0.85)))
            if count > 0 {
                Text("\(count)").font(.app(13, .bold)).foregroundStyle(Theme.accentInk)
                    .frame(minWidth: 22, minHeight: 22).background(Theme.accent, in: Circle())
                    .offset(x: 4, y: -4)
            }
        }
    }
}

struct CircleIconButton: View {
    let system: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 20, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 54, height: 54)
                .background(Color.white.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
    }
}

struct ScreenHeader<Trailing: View>: View {
    @Environment(AppState.self) private var app
    let title: String
    let subtitle: String
    let trailing: Trailing

    init(title: String, subtitle: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title; self.subtitle = subtitle; self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 16) {
            Button { app.showProfile = true } label: { AvatarBadge(count: app.installedSourceCount) }
                .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.app(26, .semibold))
                if !subtitle.isEmpty { Text(subtitle).font(.app(15)).foregroundStyle(Theme.textSecondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(16)
        .glassCard(corner: 38)
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(title: String, subtitle: String) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

// MARK: Pills

struct PillItem<ID: Hashable>: Identifiable {
    let id: ID
    let title: String
    var icon: String? = nil
}

struct PillSelector<ID: Hashable>: View {
    let items: [PillItem<ID>]
    @Binding var selection: ID

    var body: some View {
        HStack(spacing: 10) {
            ForEach(items) { item in
                let selected = item.id == selection
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { selection = item.id }
                } label: {
                    HStack(spacing: 8) {
                        if let icon = item.icon { Image(systemName: icon).font(.system(size: 17, weight: .semibold)) }
                        Text(item.title).font(.app(17, .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(selected ? Theme.accentInk : .white.opacity(0.85))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(selected ? Theme.accent : Color.white.opacity(0.06), in: Capsule())
                    .overlay(Capsule().stroke(Theme.stroke, lineWidth: selected ? 0 : 1))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct Chip: View {
    let title: String
    var icon: String? = nil
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.app(16, .medium))
            .foregroundStyle(selected ? Theme.accentInk : .white.opacity(0.85))
            .padding(.horizontal, 20).frame(height: 48)
            .background(selected ? Theme.accent : Color.white.opacity(0.06), in: Capsule())
            .overlay(Capsule().stroke(Theme.stroke, lineWidth: selected ? 0 : 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: Tab bar

struct FloatingTabBar: View {
    @Binding var selection: AppTab
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            ForEach(AppTab.allCases) { tab in
                let selected = tab == selection
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { selection = tab }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: tab.icon).font(.system(size: 20, weight: .medium))
                        if selected { Text(tab.title).font(.app(17, .semibold)).lineLimit(1) }
                    }
                    .foregroundStyle(selected ? Theme.accentInk : Theme.textSecondary)
                    .padding(.horizontal, selected ? 18 : 13)
                    .frame(height: 56)
                    .background {
                        if selected { Capsule().fill(Theme.accent).matchedGeometryEffect(id: "pill", in: ns) }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
            }
        }
        .padding(8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }
}

// MARK: Small pieces

struct RatingChip: View {
    let score: Double
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "star.fill").foregroundStyle(Theme.accent)
            Text(String(format: "%.1f", score)).font(.app(15, .medium))
        }
        .padding(.horizontal, 14).frame(height: 36)
        .background(Color.white.opacity(0.08), in: Capsule())
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(.app(26, .medium)).foregroundStyle(Theme.accent)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 38)).foregroundStyle(Theme.accent)
            Text(title).font(.app(20, .semibold))
            Text(message).font(.app(15)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.app(16, .semibold)).foregroundStyle(Theme.accentInk)
                    .padding(.horizontal, 24).frame(height: 48)
                    .background(Theme.accent, in: Capsule())
                    .padding(.top, 4)
            }
        }
        .padding(28).frame(maxWidth: .infinity).glassCard(corner: 32)
    }
}

struct CoverCard: View {
    let manga: Manga
    var width: CGFloat = 150
    var badge: Int = 0
    var caption: String? = nil
    /// Tighter padding, corners and type for three or four covers per row.
    var compact = false
    var showTitle = true
    var showRating = true

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            RemoteImage(url: manga.coverURL, sourceId: manga.key.sourceId)
                .frame(width: width, height: width * 1.42)
                .clipShape(RoundedRectangle(cornerRadius: compact ? 14 : 22, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text("\(badge)").font(.app(compact ? 11 : 13, .bold)).foregroundStyle(Theme.accentInk)
                            .padding(.horizontal, compact ? 7 : 9).frame(height: compact ? 20 : 24)
                            .background(Theme.accent, in: Capsule()).padding(compact ? 5 : 8)
                    }
                }
            if showTitle {
                Text(manga.title).font(.app(compact ? 12 : 15, .medium)).lineLimit(2).multilineTextAlignment(.leading)
                    .frame(width: width, alignment: .leading)
            }
            if let caption { Text(caption).font(.app(compact ? 11 : 12)).foregroundStyle(Theme.textSecondary).lineLimit(1).frame(width: width, alignment: .leading) }
            if showRating, let rating = manga.rating { RatingChip(score: rating) }
        }
        .padding(compact ? 6 : 10)
        .glassCard(corner: compact ? 20 : 28)
    }
}

extension View {
    func mangaDestination() -> some View {
        navigationDestination(for: Manga.self) { DetailView(key: $0.key, seed: $0) }
    }
}
