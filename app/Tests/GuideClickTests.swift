import SwiftUI
import XCTest
@testable import Recorder

/// B-024: a click or drag on the guide target, sent to the picker view as real mouse events, places a mark.
@MainActor
extension GuideSessionTests {
    private func hosted(_ mode: Manifest.Capture.Mode) throws -> (PickerModel, NSWindow) {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let model = PickerModel(screen: screen)
        model.mode = mode
        // Another app's window on top; the test runner has one (Xcode or the terminal) whenever it runs on a desktop.
        if mode == .window { model.picked = try XCTUnwrap(model.topWindow(), "no window to guide") }
        model.rect = CGRect(x: 200, y: 150, width: 600, height: 400)
        model.guide = session()
        let view = NSHostingView(rootView: PickerView(model: model))
        view.frame = CGRect(origin: .zero, size: model.bounds.size)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = view
        window.orderFront(nil)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        return (model, window)
    }

    /// Sends a press at `from`, drags through `path`, releases at the last point. Points are display-local (top-left).
    private func mouse(_ window: NSWindow, _ points: [CGPoint]) {
        let h = window.contentView!.bounds.height
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: p.x, y: h - p.y), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        window.sendEvent(event(.leftMouseDown, points[0]))
        for p in points.dropFirst() { window.sendEvent(event(.leftMouseDragged, p)) }
        window.sendEvent(event(.leftMouseUp, points[points.count - 1]))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    func testClickingTheTargetPlacesMarksInEveryMode() throws {
        for mode in [Manifest.Capture.Mode.window, .area, .screen] {
            let (model, window) = try hosted(mode)
            defer { window.orderOut(nil) }
            let r = try XCTUnwrap(model.selection)
            let guide = try XCTUnwrap(model.guide)

            model.tool = .point
            mouse(window, [CGPoint(x: r.minX + 50, y: r.minY + 60)])
            XCTAssertEqual(guide.marks.last?.kind, .click, "\(mode): Point click")

            model.tool = .draw
            mouse(window, [CGPoint(x: r.minX + 100, y: r.minY + 300), CGPoint(x: r.minX + 140, y: r.minY + 320),
                           CGPoint(x: r.minX + 180, y: r.minY + 300)])
            XCTAssertEqual(guide.marks.last?.kind, .drawing, "\(mode): Draw stroke")

            model.tool = .label
            mouse(window, [CGPoint(x: r.minX + 300, y: r.minY + 200)])
            XCTAssertEqual(guide.marks.last?.kind, .label, "\(mode): Label click")
            XCTAssertNotNil(model.editing, "\(mode): label box open")
        }
    }

    /// The picker panel is non-opaque with a clear background, and macOS sends a click on a fully transparent pixel
    /// to the window below. `sendEvent` above skips that routing, so this checks the pixels: none in the target may be clear.
    func testTheTargetIsNotClickThroughWhileGuiding() throws {
        for mode in [Manifest.Capture.Mode.window, .area, .screen] {
            let (model, window) = try hosted(mode)
            defer { window.orderOut(nil) }
            let r = try XCTUnwrap(model.selection)
            let view = try XCTUnwrap(window.contentView)
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / view.bounds.width
            for p in [CGPoint(x: r.midX, y: r.midY), CGPoint(x: r.minX + 40, y: r.maxY - 40)] {
                let alpha = try XCTUnwrap(rep.colorAt(x: Int(p.x * scale), y: Int(p.y * scale))).alphaComponent
                XCTAssertGreaterThan(alpha, 0, "\(mode): target pixel at \(p) is clear, so the click goes to the app below")
            }
        }
    }
}
