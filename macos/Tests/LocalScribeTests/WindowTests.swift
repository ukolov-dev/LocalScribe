import AppKit
import XCTest
@testable import LocalScribe

final class WindowTests: XCTestCase {
    @MainActor func testDesktopWidgetOpensFloatingMiniModeAndReturnsToTheExistingPanel() async throws {
        guard #available(macOS 15.0, *) else { throw XCTSkip("Meeting recording requires macOS 15") }
        let app = NSApplication.shared
        let existingWindows = Set(app.windows.map(ObjectIdentifier.init))
        let delegate = AppDelegate()
        let panel = try XCTUnwrap(app.windows.first {
            $0 is NSPanel && !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            if let item = delegate.statusItem { NSStatusBar.system.removeStatusItem(item) }
            panel.close()
        }

        let valid = try XCTUnwrap(URL(string: "localscribe://mini"))
        let invalid = try XCTUnwrap(URL(string: "localscribe://mini?start=true"))
        delegate.application(app, open: [invalid])
        XCTAssertFalse(app.windows.contains {
            $0.isVisible && !existingWindows.contains(ObjectIdentifier($0))
        })
        delegate.application(app, open: [valid])
        let mini = try XCTUnwrap(app.windows.first {
            $0 is NSPanel && $0 !== panel && !existingWindows.contains(ObjectIdentifier($0))
        } as? NSPanel)
        defer { mini.close() }

        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(mini.isVisible)
        XCTAssertEqual(mini.level, .floating)
        XCTAssertFalse(mini.hidesOnDeactivate)
        XCTAssertLessThan(mini.frame.width, panel.frame.width)
        XCTAssertLessThan(mini.frame.height, panel.frame.height)

        _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: true)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(mini.isVisible)

        mini.close()
        delegate.showMiniMode()
        XCTAssertTrue(mini.isVisible, "Reopening mini mode must reuse the panel after the close button")
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor func testReopeningShowsTheExistingPanelWithoutTogglingItHidden() async throws {
        let app = NSApplication.shared
        let existingWindows = Set(app.windows.map(ObjectIdentifier.init))
        let delegate = AppDelegate()
        let panel = try XCTUnwrap(app.windows.first {
            $0 is NSPanel && !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            if let item = delegate.statusItem { NSStatusBar.system.removeStatusItem(item) }
            panel.orderOut(nil); panel.close()
        }

        XCTAssertFalse(panel.isVisible, "Initial launch keeps the panel hidden")
        _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false)
        XCTAssertTrue(panel.isVisible, "Reopening must show the existing panel")
        _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: true)
        XCTAssertTrue(panel.isVisible, "Repeated reopen must not hide the panel")

        panel.orderOut(nil)
        _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false)
        XCTAssertTrue(panel.isVisible, "Reopening must recover a hidden panel again")
    }
}
