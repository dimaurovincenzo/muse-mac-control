import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import MuseMacControlPlatform

struct InputTests {
    @Test func specialKeysAndModifiersMap() throws {
        let flags = try ModifierSet.parse(["cmd", "alt", "shift", "ctrl", "fn"])
        #expect(flags.contains(.maskCommand))
        #expect(flags.contains(.maskAlternate))
        #expect(flags.contains(.maskShift))
        #expect(flags.contains(.maskControl))
        #expect(flags.contains(.maskSecondaryFn))
        #expect(ModifierSet.names(flags) == ["command", "control", "option", "shift", "fn"])

        let expected: [(String, Int)] = [
            ("return", kVK_Return), ("enter", kVK_Return),
            ("tab", kVK_Tab), ("space", kVK_Space),
            ("delete", kVK_Delete), ("backspace", kVK_Delete),
            ("forward_delete", kVK_ForwardDelete), ("del", kVK_ForwardDelete),
            ("escape", kVK_Escape), ("esc", kVK_Escape),
            ("up", kVK_UpArrow), ("down", kVK_DownArrow),
            ("left", kVK_LeftArrow), ("right", kVK_RightArrow),
            ("home", kVK_Home), ("end", kVK_End),
            ("page_up", kVK_PageUp), ("page_down", kVK_PageDown),
            ("f1", kVK_F1), ("f2", kVK_F2), ("f3", kVK_F3), ("f4", kVK_F4),
            ("f5", kVK_F5), ("f6", kVK_F6), ("f7", kVK_F7), ("f8", kVK_F8),
            ("f9", kVK_F9), ("f10", kVK_F10), ("f11", kVK_F11), ("f12", kVK_F12),
        ]
        for (name, code) in expected {
            let resolved = try #require(KeyCodeMap.resolve(key: name, modifiers: .maskCommand, layoutData: nil))
            #expect(resolved.method == KeyResolutionMethod.specialKey)
            #expect(resolved.keyCode == UInt16(code))
            #expect(resolved.flags.contains(.maskCommand))
        }
    }

    @Test func usANSIFallbackResolvesLettersAndSlash() throws {
        let slash = try #require(KeyCodeMap.resolve(key: "/", modifiers: .maskCommand, layoutData: nil))
        #expect(slash.method == KeyResolutionMethod.usANSIFallback)
        #expect(slash.keyCode == UInt16(kVK_ANSI_Slash))
        #expect(slash.flags.contains(.maskCommand))
        #expect(!slash.flags.contains(.maskShift))

        let question = try #require(KeyCodeMap.resolve(key: "?", modifiers: [], layoutData: nil))
        #expect(question.keyCode == UInt16(kVK_ANSI_Slash))
        #expect(question.flags.contains(.maskShift))

        let lower = try #require(KeyCodeMap.resolve(key: "c", modifiers: .maskCommand, layoutData: nil))
        #expect(lower.keyCode == UInt16(kVK_ANSI_C))
        #expect(lower.flags == .maskCommand)
        let upper = try #require(KeyCodeMap.resolve(key: "C", modifiers: .maskCommand, layoutData: nil))
        #expect(upper.keyCode == UInt16(kVK_ANSI_C))
        #expect(upper.flags.contains(.maskCommand))
        #expect(upper.flags.contains(.maskShift))
    }

    @Test func activeLayoutRoundTripsASCIIWhenDataExists() throws {
        guard let layout = KeyboardLayout.currentLayoutData() else {
            print("keyboard layout data unavailable; skipped UCKeyTranslate checks")
            return
        }
        for character in ["c", "v", "a", "z", "/"] {
            let resolved = try #require(
                KeyCodeMap.resolve(key: character, modifiers: .maskCommand, layoutData: layout)
            )
            #expect(resolved.method == KeyResolutionMethod.layout)
            #expect(resolved.flags.contains(.maskCommand))
            let produced = KeyboardLayout.translate(
                keyCode: resolved.keyCode,
                modifierBits: resolved.layoutModifierBits,
                layout: layout
            )
            #expect(produced == character)
        }
    }

    @Test func unicodeChunksKeepGraphemesAndSurrogates() {
        let text = "città è é ì ò ù € 😀👍👨‍👩‍👧‍👦"
        let chunks = UnicodeChunker.chunks(text, maxUTF16Units: 16)
        #expect(chunks.joined() == text)
        for chunk in chunks {
            let units = Array(chunk.utf16)
            #expect(units.count <= 16 || chunk.count == 1)
            if let first = units.first {
                #expect(!UTF16.isTrailSurrogate(first))
            }
            if let last = units.last {
                #expect(!UTF16.isLeadSurrogate(last))
            }
        }
        let tight = UnicodeChunker.chunks("àèéìòù€😀", maxUTF16Units: 1)
        #expect(tight.joined() == "àèéìòù€😀")
        #expect(tight.contains("😀"))
        #expect(tight.contains("€"))
        #expect(tight.contains("à"))
    }

    @Test func keyboardEventsAreBuiltAndNotPosted() throws {
        let resolved = try #require(KeyCodeMap.resolve(key: "c", modifiers: .maskCommand, layoutData: nil))
        let plan = KeyPlan(method: resolved.method, keyCode: resolved.keyCode, flags: resolved.flags, chunks: [])
        let events = KeyboardInput.makeEvents(plan)
        #expect(events.count == 2)
        #expect(events[0].type == .keyDown)
        #expect(events[1].type == .keyUp)
        #expect(events[0].getIntegerValueField(.keyboardEventKeycode) == Int64(resolved.keyCode))
        #expect(events[0].flags.contains(.maskCommand))

        let textPlan = try KeyboardInput.plan(
            KeyboardRequest(action: .typeText, text: "àèéìòù€😀"),
            layoutData: nil
        )
        #expect(textPlan.method == KeyResolutionMethod.unicode)
        let typed = KeyboardInput.makeEvents(textPlan)
        let downs = typed.filter { $0.type == .keyDown }
        let joined = downs.map { KeyboardInput.unicodeString(of: $0) }.joined()
        #expect(joined == "àèéìòù€😀")
        #expect(typed.count == 16)
    }

    @Test func typeTextEmitsOneKeyPairPerCharacter() throws {
        let plan = try KeyboardInput.plan(
            KeyboardRequest(action: .typeText, text: "25+17="),
            layoutData: nil
        )
        #expect(plan.chunks == ["2", "5", "+", "1", "7", "="])
        let events = KeyboardInput.makeEvents(plan)
        #expect(events.count == 12)
        #expect(events.filter { $0.type == .keyDown }.count == 6)
        #expect(events.filter { $0.type == .keyUp }.count == 6)
        let typed = events.filter { $0.type == .keyDown }.map { KeyboardInput.unicodeString(of: $0) }.joined()
        #expect(typed == "25+17=")

        let mixed = try KeyboardInput.plan(
            KeyboardRequest(action: .typeText, text: "a\nb\tc\r"),
            layoutData: nil
        )
        let mixedEvents = KeyboardInput.makeEvents(mixed)
        #expect(mixedEvents.count == 12)
        #expect(mixedEvents[2].getIntegerValueField(.keyboardEventKeycode) == 36)
        #expect(mixedEvents[3].getIntegerValueField(.keyboardEventKeycode) == 36)
        #expect(mixedEvents[6].getIntegerValueField(.keyboardEventKeycode) == 48)
        #expect(mixedEvents[7].getIntegerValueField(.keyboardEventKeycode) == 48)
        #expect(mixedEvents[10].getIntegerValueField(.keyboardEventKeycode) == 36)
        #expect(KeyboardInput.unicodeString(of: mixedEvents[0]) == "a")
    }

    @Test func mousePlansMapImageCoordinatesAndBuildEventsWithoutPosting() throws {
        let mapping = ImageMapping(
            logicalBounds: CGRect(x: -200, y: 0, width: 200, height: 100),
            imageWidth: 100,
            imageHeight: 50
        )
        let move = try MouseInput.plan(
            MouseRequest(action: .move, x: 10, y: 4, imageMapping: mapping)
        )
        #expect(move.count == 1)
        expectPoint(try #require(move[0].position), CGPoint(x: -180, y: 8))

        let click = try MouseInput.plan(MouseRequest(action: .click, x: 12, y: 20, button: .right))
        let clickEvents = MouseInput.makeEvents(click)
        #expect(clickEvents.map(\.type) == [.mouseMoved, .rightMouseDown, .rightMouseUp])
        #expect(clickEvents[1].location == CGPoint(x: 12, y: 20))
        #expect(clickEvents[1].getIntegerValueField(.mouseEventClickState) == 1)

        let triple = try MouseInput.plan(MouseRequest(action: .tripleClick, x: 1, y: 2))
        let states = triple.compactMap { step -> Int64? in
            if case .down(let clickState) = step.kind { return clickState }
            return nil
        }
        #expect(states == [1, 2, 3])

        let drag = try MouseInput.plan(
            MouseRequest(action: .drag, fromX: 0, fromY: 0, toX: 30, toY: 0)
        )
        #expect(drag.first?.kind == .move)
        #expect(drag.last?.position == CGPoint(x: 30, y: 0))
        let dragged = drag.filter {
            if case .drag = $0.kind { return true }
            return false
        }
        #expect(!dragged.isEmpty)
        for step in dragged {
            let point = try #require(step.position)
            #expect(abs(point.y) < 0.001)
            #expect(point.x >= -0.001 && point.x <= 30.001)
        }
        let dragEvents = MouseInput.makeEvents(drag)
        #expect(dragEvents.contains { $0.type == .leftMouseDragged })
        #expect(dragEvents.contains { $0.type == .leftMouseUp })

        let scroll = try MouseInput.plan(
            MouseRequest(action: .scroll, deltaX: 4, deltaY: -6, scrollUnit: .pixel)
        )
        let scrollEvents = MouseInput.makeEvents(scroll)
        #expect(scrollEvents.count == 1)
        #expect(scrollEvents[0].type == .scrollWheel)
        #expect(scrollEvents[0].getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -6)
        #expect(scrollEvents[0].getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 4)
    }
}

private func expectPoint(_ actual: CGPoint, _ expected: CGPoint, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(abs(actual.x - expected.x) < 0.001, sourceLocation: sourceLocation)
    #expect(abs(actual.y - expected.y) < 0.001, sourceLocation: sourceLocation)
}
