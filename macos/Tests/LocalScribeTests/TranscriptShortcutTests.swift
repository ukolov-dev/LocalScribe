import AppKit
import Carbon.HIToolbox
import XCTest
@testable import LocalScribe

final class TranscriptShortcutTests: XCTestCase {
    @MainActor
    func testSelectAllSupportsControlAndCommandWithoutTakingOtherShortcuts() async throws {
        func key(_ modifiers: NSEvent.ModifierFlags, _ character: String, _ keyCode: Int) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                          timestamp: 0, windowNumber: 0, context: nil, characters: character,
                                          charactersIgnoringModifiers: character, isARepeat: false,
                                          keyCode: UInt16(keyCode)))
        }

        XCTAssertTrue(ContentView.isTranscriptSelectAll(try key(.control, "a", kVK_ANSI_A)))
        XCTAssertTrue(ContentView.isTranscriptSelectAll(try key(.control, "ф", kVK_ANSI_A)))
        XCTAssertTrue(ContentView.isTranscriptSelectAll(try key(.command, "a", kVK_ANSI_A)))
        XCTAssertFalse(ContentView.isTranscriptSelectAll(try key([.control, .shift], "A", kVK_ANSI_A)))
        XCTAssertFalse(ContentView.isTranscriptSelectAll(try key([.command, .option], "a", kVK_ANSI_A)))
        XCTAssertFalse(ContentView.isTranscriptSelectAll(try key(.control, "e", kVK_ANSI_E)))
    }
}
