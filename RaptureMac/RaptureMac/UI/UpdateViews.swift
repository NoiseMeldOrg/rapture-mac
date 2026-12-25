import AppKit
import SwiftUI

/// "A new version of Rapture is ready.", with a button, or what the update is
/// waiting for. The same line in the menu and in Settings → General; nothing
/// when there is nothing to say.
struct UpdateLine: View {
    enum Style { case menu, settings }
    let updater: UpdaterController
    let style: Style

    var body: some View {
        if let text = UpdateWords.line(updater.updates) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .frame(width: 16)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if updater.updates.phase == .idle {
                    Button("Update") { updater.showUpdate() }
                        .controlSize(style == .menu ? .small : .regular)
                        .help("See what's new and install it")
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .accessibilityElement(children: .contain)
        }
    }
}

/// The small window after Install while a note is still being saved.
struct UpdateWaitView: View {
    @Environment(AppState.self) private var appState
    @Environment(UpdaterController.self) private var updater

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                Text(updater.updates.phase == .restarting ? UpdateWords.restarting : UpdateWords.finishing)
                    .fixedSize(horizontal: false, vertical: true)
                SettingHelp(UpdateWords.arrivingNotes)
                if updater.updates.offersQuit {
                    SettingHelp(appState.work.counts[.folderMove] == nil ? UpdateWords.wayOut : UpdateWords.wayOutOfAMove)
                        .padding(.top, 10)
                    Button("Quit Now") { updater.updates.quitNow() }
                        .padding(.top, 4)
                }
            }
        }
        .padding(24)
        .frame(width: 440, alignment: .leading)
    }
}

/// Rapture's menu bar icon with a dot: a new version is ready. Drawn from the
/// icon itself and still a template, so macOS colors it like the others.
enum UpdateMark {
    @MainActor static let icon: NSImage = {
        guard let plain = NSImage(named: "MenuBarIcon") else { return NSImage() }
        let dot: CGFloat = 7, gap: CGFloat = 1.5
        let size = NSSize(width: plain.size.width + 4, height: plain.size.height)
        let marked = NSImage(size: size, flipped: false) { _ in
            plain.draw(in: NSRect(origin: .zero, size: plain.size))
            let spot = NSRect(x: size.width - dot, y: size.height - dot, width: dot, height: dot)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: spot.insetBy(dx: -gap, dy: -gap)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: spot).fill()
            return true
        }
        marked.isTemplate = true
        return marked
    }()
}
