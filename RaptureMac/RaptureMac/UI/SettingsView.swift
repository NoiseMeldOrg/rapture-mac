import AppKit
import SwiftUI

/// Settings tabs, from the questions people have: where are my notes, what
/// comes from my phone, what else can it do, and everything technical. The
/// selection lives on `AppState` so the menu's "Settings…" always opens on
/// General and a `Fix` can open the tab that solves a problem.
enum SettingsTab: Hashable { case general, phone, extras, advanced }

struct SettingsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
        TabView(selection: $appState.settingsTab) {
            SettingsGeneralView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)

            SettingsPhoneView()
                .tabItem { Label("Phone", systemImage: "iphone") }
                .tag(SettingsTab.phone)

            SettingsTriageView()
                .tabItem { Label("Extras", systemImage: "sparkles") }
                .tag(SettingsTab.extras)

            SettingsAdvancedView()
                .tabItem { Label("Advanced", systemImage: "wrench.and.screwdriver") }
                .tag(SettingsTab.advanced)
        }
        .padding(20)
        .frame(width: 640, height: 600)
        .task {
            // LSUIElement quirk: ensure the window comes to front when opened from the menu bar.
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

/// The one line of help under a control.
struct SettingHelp: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Whether something in Settings works: a sign and one line.
struct SettingStatus: View {
    enum Tone { case good, waiting, problem }
    let tone: Tone
    let text: String

    var body: some View {
        Label {
            Text(text)
                .font(.callout)
                .foregroundStyle(tone == .problem ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            switch tone {
            case .good: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
            case .problem: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
    }
}

/// A switch with its line of help, as one row.
struct SettingToggle: View {
    let title: String
    let help: String
    @Binding var isOn: Bool

    init(_ title: String, help: String, isOn: Binding<Bool>) {
        self.title = title
        self.help = help
        self._isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                SettingHelp(help)
            }
        }
    }
}
