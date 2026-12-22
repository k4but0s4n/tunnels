import SwiftUI
import TunnelsCore

// The terminal's themes as samples to pick from: all of them in Settings ›
// Appearance, and for one host beside the list of hosts.

/// Which of them are shown.
enum ThemesShown: String, CaseIterable {
    case all = "All", dark = "Dark", light = "Light"

    var own: [TerminalTheme] { TerminalTheme.own.filter { self == .all || $0.isDark == (self == .dark) } }
    var dark: [TerminalTheme] { self == .light ? [] : TerminalTheme.dark }
    var light: [TerminalTheme] { self == .dark ? [] : TerminalTheme.light }
    /// With the first one, which has no colours of its own.
    var count: Int { 1 + own.count + dark.count + light.count }
}

struct ThemeFilter: View {
    @Binding var shown: ThemesShown

    var body: some View {
        HStack(spacing: 0) { ForEach(ThemesShown.allCases, id: \.self) { choice($0) } }
            .fixedSize()
            .padding(2).background(Tint.well, in: Capsule())
    }

    private func choice(_ c: ThemesShown) -> some View {
        Button { shown = c } label: {
            Text(c.rawValue).font(.system(size: 12, weight: shown == c ? .semibold : .regular)).foregroundStyle(Tint.text)
                .padding(.horizontal, 12).frame(height: 24)
                .background { if shown == c { Capsule().fill(Tint.segment).shadow(color: .black.opacity(0.16), radius: 1, y: 1) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show \(c.rawValue.lowercased()) themes")
        .accessibilityAddTraits(shown == c ? .isSelected : [])
    }
}

struct ThemeGrid: View {
    /// The one before the themes: "Same as the app", "As in Settings".
    struct First {
        let name: String
        let halves: [TerminalTheme]
        let on: Bool
        let pick: () -> Void
    }

    let shown: ThemesShown
    let columns: Int
    let gap: CGFloat
    let rowGap: CGFloat
    /// Between the groups and their titles.
    let spacing: CGFloat
    let first: First
    /// The theme with the tick; nil or another name for none.
    let chosen: String?
    let pick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            grid {
                tile(first.name, first.halves, on: first.on, pick: first.pick)
                ForEach(shown.own) { theme($0) }
            }
            if !shown.dark.isEmpty { section("Dark", shown.dark) }
            if !shown.light.isEmpty { section("Light", shown.light) }
        }
    }

    private func grid<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: columns), spacing: rowGap, content: content)
    }

    @ViewBuilder private func section(_ title: String, _ list: [TerminalTheme]) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim).accessibilityAddTraits(.isHeader)
        grid { ForEach(list) { theme($0) } }
    }

    private func theme(_ t: TerminalTheme) -> some View { tile(t.name, [t], on: chosen == t.name) { pick(t.name) }.id(t.name) }

    private func tile(_ name: String, _ halves: [TerminalTheme], on: Bool, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            VStack(spacing: 7) {
                HStack(spacing: 0) { ForEach(halves) { ThemeSample(theme: $0) } }
                    .frame(height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).inset(by: on ? -3 : -1)
                        .strokeBorder(on ? Tint.blue : Tint.edge, lineWidth: on ? 3 : 1))
                HStack(spacing: 4) {
                    if on { Icon(.check, 13, weight: 2.6).foregroundStyle(Tint.blue) }
                    Text(name).font(.system(size: 12.5, weight: on ? .semibold : .regular)).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private func color(_ hex: String) -> Color {
    let c = TerminalTheme.rgb(hex) ?? (0, 0, 0)
    return Color(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
}

/// A few words and the six colours of a theme.
private struct ThemeSample: View {
    let theme: TerminalTheme

    private func word(_ t: String, _ hex: String) -> Text { Text(t).foregroundColor(color(hex)) }

    var body: some View {
        let a = theme.ansi, fg = theme.foreground
        // Drawn at its own width and cut off, like a terminal's edge.
        Color.clear
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    word("web-1", a[2]).fontWeight(.semibold) + word(" ~/app", a[4]) + word(" $ ls", fg)
                    word("src", a[6]) + word(" README", fg) + word(" run", a[3])
                }
                .font(.system(size: 10, design: .monospaced))
                .fixedSize()
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: 4) { ForEach(1..<7, id: \.self) { Capsule().fill(color(a[$0])).frame(height: 5) } }
            }
            .padding(.vertical, 10).padding(.horizontal, 10)
            .background(color(theme.background))
            .clipped()
    }
}

// MARK: - One host's

/// The Theme line of a host's details: its theme, and a click to pick another.
struct HostThemeRow: View {
    let host: HostList.Host
    @ObservedObject private var model = TerminalModel.shared
    @Environment(\.colorScheme) private var scheme
    @State private var open = false

    static let asInSettings = "As in Settings"

    var body: some View {
        let own = host.saved?.theme
        let theme = TerminalTheme.named(own ?? model.themeName, dark: scheme == .dark)
        let name = own ?? Self.asInSettings
        HStack(spacing: 8) {
            Text("Theme").foregroundStyle(Tint.dim).frame(width: 92, alignment: .leading).accessibilityHidden(true)
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    HStack(spacing: 2) { ForEach([1, 2, 4], id: \.self) { Circle().fill(color(theme.ansi[$0])).frame(width: 4, height: 4) } }
                        .frame(width: 26, height: 17)
                        .background(color(theme.background), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).inset(by: -1).strokeBorder(Tint.edge))
                    Text(name).fontWeight(.medium).foregroundStyle(Tint.text).lineLimit(1).truncationMode(.tail)
                    Icon(.down, 13).foregroundStyle(Tint.dim)
                }
                .padding(.leading, 6).padding(.trailing, 9)
                .frame(height: 28)
                .background(Tint.card, in: Capsule())
                .overlay(Capsule().strokeBorder(open ? Tint.blue : Tint.edge))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.leading, -6)
            .help("Pick a theme for this host")
            .accessibilityLabel("Theme for \(host.name): \(name)")
            .popover(isPresented: $open, arrowEdge: .leading) { HostThemePicker(host: host) }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12.5))
        .frame(minHeight: 28)
    }
}

/// Stays open, so that several can be tried.
private struct HostThemePicker: View {
    let host: HostList.Host
    @ObservedObject private var model = TerminalModel.shared
    @State private var shown = ThemesShown.all

    var body: some View {
        let own = host.saved?.theme
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Theme for \(host.name)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text)
                    .lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                ThemeFilter(shown: $shown)
            }
            .padding(EdgeInsets(top: 12, leading: 14, bottom: 10, trailing: 12))
            ScrollViewReader { scroll in
                ScrollView {
                    ThemeGrid(shown: shown, columns: 2, gap: 12, rowGap: 12, spacing: 10,
                              first: .init(name: HostThemeRow.asInSettings, halves: settings, on: own == nil) { model.setTheme(nil, for: host) },
                              chosen: own) { model.setTheme($0, for: host) }
                        .padding(EdgeInsets(top: 4, leading: 14, bottom: 14, trailing: 14))
                }
                .onAppear { if let own { DispatchQueue.main.async { scroll.scrollTo(own, anchor: .center) } } }
            }
            Rule()
            Text(host.themeNote).font(.system(size: 12)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.vertical, 9)
        }
        .frame(width: 332, height: 430)
        .presentationBackground(Tint.window)
    }

    /// The colours of the theme in Settings.
    private var settings: [TerminalTheme] {
        TerminalTheme.all.first { $0.name == model.themeName }.map { [$0] } ?? [.appLight, .appDark]
    }
}
