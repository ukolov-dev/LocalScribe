import AppKit
import XCTest
@testable import LocalScribe

final class WindowTests: XCTestCase {
    @MainActor func testBackspaceClearsOnlyWhenNotEditingText() throws {
        _ = NSApplication.shared
        let panel = TrayPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        var clears = 0
        panel.clearTranscript = { clears += 1; return true }
        let backspace = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51))

        XCTAssertTrue(panel.handleBackspace(backspace))
        XCTAssertEqual(clears, 1)
        let editor = NSTextView(frame: panel.frame)
        panel.contentView = editor
        XCTAssertTrue(panel.makeFirstResponder(editor))
        XCTAssertFalse(panel.handleBackspace(backspace))
        XCTAssertEqual(clears, 1)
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
