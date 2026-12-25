import AppKit
import SwiftUI
import XCTest
@testable import Rapture

/// Off-screen pictures of SwiftUI views for a person to look at. A picture is
/// drawn from sample data in a borderless window that is never shown, so no
/// system permission is needed and nothing on this Mac is read or changed.
@MainActor
enum UIPicture {
    /// Set `TEST_RUNNER_RAPTURE_PICTURES_DIR=<folder>` on `xcodebuild test`.
    static var folder: URL? {
        ProcessInfo.processInfo.environment["RAPTURE_PICTURES_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func save(
        _ view: some View, size: CGSize, name: String,
        dark: Bool = false, settle: Duration = .milliseconds(700)
    ) async throws {
        let folder = try XCTUnwrap(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size)
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: settle)
        host.layoutSubtreeIfNeeded()
        try write(host, to: folder.appendingPathComponent(name + ".png"))
    }

    static func write(_ view: NSView, to url: URL) throws {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        // An alert draws no background of its own; put the window color behind it.
        let picture = NSImage(size: view.bounds.size)
        picture.addRepresentation(rep)
        let flat = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        flat.size = rep.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: flat)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            view.bounds.fill()
        }
        picture.draw(in: CGRect(origin: .zero, size: rep.size))
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(flat.representation(using: .png, properties: [:])).write(to: url)
    }

    /// The height a view wants at `width`, for views that size themselves.
    static func fittingSize(_ view: some View, width: CGFloat) -> CGSize {
        let host = NSHostingView(rootView: view.frame(width: width))
        return CGSize(width: width, height: max(40, host.fittingSize.height))
    }

    /// Runs `body`, which shows an `NSAlert`, saves a picture of the alert,
    /// and answers it with `answer` at once.
    static func saveAlert(name: String, answer: NSApplication.ModalResponse, dark: Bool = false, _ body: () -> Void) throws {
        let folder = try XCTUnwrap(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name + ".png")
        let timer = Timer(timeInterval: 0.25, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard let window = NSApp.modalWindow, let content = window.contentView else { return }
                timer.invalidate()
                try? write(content, to: url)
                NSApp.stopModal(withCode: answer)
            }
        }
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        defer { NSApp.appearance = nil }
        RunLoop.main.add(timer, forMode: .modalPanel)
        body()
        timer.invalidate()
    }
}
