import AppKit
import Carbon
import CoreAudio

private func media(_ code: Int, down: Bool = true, repeated: Bool = false,
                   modifiers: NSEvent.ModifierFlags = [], subtype: Int16 = 8) -> NSEvent {
    let data = (code << 16) | ((down ? 0x0a : 0x0b) << 8) | (repeated ? 1 : 0)
    // Round-trip through CGEvent, as the real event tap does.
    let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: modifiers,
                                  timestamp: 0, windowNumber: 0, context: nil,
                                  subtype: subtype, data1: data, data2: -1)!
    return NSEvent(cgEvent: event.cgEvent!)!
}

private func function(_ code: Int, down: Bool = true, repeated: Bool = false,
                      modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: modifiers,
                    timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: repeated, keyCode: UInt16(code))!
}

@main struct KeyboardTests {
    static func main() {
        let keyboard = KeyboardController()
        var available: Set<Feature> = [.brightness, .volume]
        var brightness: [Double] = [], volume: [Double] = [], actions: [String] = []
        var muteCount = 0
        keyboard.canHandleMediaKey = { available.contains($0) }
        keyboard.onBrightness = { brightness.append($0) }
        keyboard.onVolume = { volume.append($0) }
        keyboard.onMute = { muteCount += 1 }
        keyboard.onKeyboardAction = { actions.append($0) }

        assert(keyboard.handleMediaKey(media(0)))
        assert(keyboard.handleMediaKey(media(1)))
        assert(keyboard.handleMediaKey(media(0, repeated: true)))
        assert(keyboard.handleMediaKey(media(1, modifiers: .shift)))
        assert(volume == [5, -5, 5, -1])
        assert(keyboard.handleMediaKey(media(7)))
        assert(keyboard.handleMediaKey(media(7, repeated: true)))
        assert(keyboard.handleMediaKey(media(7, down: false)))
        assert(muteCount == 1)
        assert(keyboard.handleMediaKey(media(7)))
        assert(muteCount == 2)
        assert(keyboard.handleMediaKey(media(2)))
        assert(keyboard.handleMediaKey(media(3, modifiers: .shift)))
        assert(brightness == [5, -1])
        assert(actions == ["volume-key-up", "volume-key-down", "volume-key-up", "volume-key-down",
                           "volume-key-mute", "volume-key-mute", "brightness-key-up", "brightness-key-down"])

        // External keyboards can send ordinary F1/F2 in standard function-key
        // mode, while brightness mode sends the system-defined events above.
        brightness = []
        assert(keyboard.handleMediaKey(function(kVK_F1)))
        assert(keyboard.handleMediaKey(function(kVK_F2)))
        assert(keyboard.handleMediaKey(function(kVK_F1, repeated: true)))
        assert(keyboard.handleMediaKey(function(kVK_F2, repeated: true, modifiers: [.shift, .function])))
        assert(brightness == [-5, 5, -5, 1])
        assert(Array(actions.suffix(4)) == ["brightness-key-down", "brightness-key-up", "brightness-key-down", "brightness-key-up"])

        // Magic Keyboard brightness mode can arrive as dedicated virtual
        // keycodes, rather than F1/F2 or system-defined media events.
        brightness = []
        assert(keyboard.handleMediaKey(function(145)))
        assert(keyboard.handleMediaKey(function(144)))
        assert(keyboard.handleMediaKey(function(145, repeated: true)))
        assert(keyboard.handleMediaKey(function(144, modifiers: [.shift, .function])))
        assert(brightness == [-5, 5, -5, 1])

        volume = []
        assert(keyboard.handleMediaKey(function(kVK_F10)))
        assert(keyboard.handleMediaKey(function(kVK_F10, repeated: true)))
        assert(keyboard.handleMediaKey(function(kVK_F11)))
        assert(keyboard.handleMediaKey(function(kVK_F12)))
        assert(keyboard.handleMediaKey(function(kVK_F12, repeated: true, modifiers: [.shift, .function])))
        assert(volume == [-5, 5, 1] && muteCount == 3)
        let actionCount = actions.count
        for code in [0, 1, 2, 3, 7] { assert(keyboard.handleMediaKey(media(code, down: false))) }
        for code in [kVK_F1, kVK_F2, 144, 145, kVK_F10, kVK_F11, kVK_F12] {
            assert(keyboard.handleMediaKey(function(code, down: false)))
            for modifier: NSEvent.ModifierFlags in [.command, .control, .option] {
                assert(!keyboard.handleMediaKey(function(code, modifiers: modifier)))
            }
        }
        assert(actions.count == actionCount)
        assert(!keyboard.handleMediaKey(media(16))) // Play/pause belongs to macOS.
        assert(!keyboard.handleMediaKey(media(0, subtype: 0)))
        assert(!keyboard.handleMediaKey(function(kVK_F9)))
        assert(!keyboard.handleMediaKey(function(kVK_ANSI_A)))

        available = [.brightness]
        assert(!keyboard.handleMediaKey(media(0)))
        assert(!keyboard.handleMediaKey(media(7)))
        assert(!keyboard.handleMediaKey(function(kVK_F11)))
        available = [.volume]
        assert(!keyboard.handleMediaKey(media(2)))
        assert(!keyboard.handleMediaKey(function(kVK_F1)))
        assert(!keyboard.handleMediaKey(function(kVK_F2)))
        assert(!keyboard.handleMediaKey(function(144)))
        assert(!keyboard.handleMediaKey(function(145)))
        assert(keyboard.handleMediaKey(media(1))) // Volume works even without brightness.
        available = []
        assert(!keyboard.handleMediaKey(function(kVK_F10)))
        assert(!keyboard.handleMediaKey(media(1)))
        assert(muteCount == 3)
        assert((keyboard.diagnostics["lastBrightnessEvent"] as? [String: Any])?["result"] as? String == "brightness-unavailable")
        let count = keyboard.diagnostics["brightnessEventCount"] as? Int
        assert(!keyboard.handleMediaKey(function(kVK_ANSI_A)))
        assert(!keyboard.handleMediaKey(media(16)))
        assert(keyboard.diagnostics["brightnessEventCount"] as? Int == count)
        available = [.brightness]
        assert(keyboard.handleMediaKey(function(kVK_F1)))
        assert((keyboard.diagnostics["lastBrightnessEvent"] as? [String: Any])?["result"] as? String == "consumed")
        assert(!keyboard.handleMediaKey(function(kVK_F2, modifiers: .command)))
        assert((keyboard.diagnostics["lastBrightnessEvent"] as? [String: Any])?["result"] as? String == "unrecognized-or-modified")
        testAudioRouting()
        print("Keyboard tests passed: media and function keys, fine steps, repeats, releases, modifier shortcuts, diagnostics, audio output routing and switches during held keys")
    }

    private static func testAudioRouting() {
        let keyboard = KeyboardController()
        var output: AudioOutput?
        var online = ["Display"]
        var volumeAvailable = true
        var volume: [Double] = [], brightness: [Double] = []
        var muteCount = 0
        keyboard.canHandleMediaKey = { feature in
            feature == .brightness || (volumeAvailable && output?.usesDisplayVolume(of: "Display", online: online) == true)
        }
        keyboard.onVolume = { volume.append($0) }
        keyboard.onBrightness = { brightness.append($0) }
        keyboard.onMute = { muteCount += 1 }

        // No display writes for Bluetooth (including LE), the Mac's speakers,
        // USB audio, virtual/aggregate devices, unknown devices or read failures.
        let nativeTransports: [UInt32?] = [kAudioDeviceTransportTypeBluetooth,
            kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeBuiltIn,
            kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeVirtual,
            kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeUnknown, nil]
        for transport in nativeTransports {
            output = AudioOutput(id: 42, name: "Native output", transportType: transport)
            for code in [0, 1, 7] {
                assert(!keyboard.handleMediaKey(media(code)))
                assert(!keyboard.handleMediaKey(media(code, repeated: true)))
                assert(!keyboard.handleMediaKey(media(code, down: false)))
            }
            for code in [kVK_F10, kVK_F11, kVK_F12] {
                assert(!keyboard.handleMediaKey(function(code)))
                assert(!keyboard.handleMediaKey(function(code, down: false)))
            }
            assert(keyboard.handleMediaKey(media(2)))
            assert(keyboard.handleMediaKey(media(2, down: false)))
        }
        output = nil
        assert(!keyboard.handleMediaKey(media(0)))
        assert(!keyboard.handleMediaKey(media(0, down: false)))
        assert(volume.isEmpty && muteCount == 0 && brightness.count == nativeTransports.count)

        for transport in [kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort] {
            output = AudioOutput(id: 43, name: "Display", transportType: transport)
            assert(keyboard.handleMediaKey(media(0)))
            assert(keyboard.handleMediaKey(media(0, repeated: true, modifiers: .shift)))
            assert(keyboard.handleMediaKey(media(0, down: false)))
            assert(keyboard.handleMediaKey(media(1)))
            assert(keyboard.handleMediaKey(media(1, down: false)))
            assert(keyboard.handleMediaKey(media(7)))
            assert(keyboard.handleMediaKey(media(7, repeated: true)))
            assert(keyboard.handleMediaKey(media(7, down: false)))
        }
        assert(volume == [5, 1, -5, 5, 1, -5] && muteCount == 2)
        // A mirrored or extended second display doesn't break routing as long as
        // the output's name identifies the controlled display.
        online = ["Display", "Dummy"]
        assert(output?.usesDisplayVolume(of: "Display", online: online) == true)
        assert(output?.usesDisplayVolume(of: "Dummy", online: online) == false)
        assert(output?.usesDisplayVolume(of: nil, online: online) == false)
        for names in [[], ["Other", "Dummy"], ["Display", "Display"]] {
            online = names
            if names.first == "Other" { output = AudioOutput(id: 43, name: "Dummy", transportType: kAudioDeviceTransportTypeHDMI) }
            else { output = AudioOutput(id: 43, name: "Display", transportType: kAudioDeviceTransportTypeDisplayPort) }
            assert(!keyboard.handleMediaKey(media(0)))
            assert(!keyboard.handleMediaKey(media(0, down: false)))
        }
        online = ["Display"]
        volumeAvailable = false
        assert(!keyboard.handleMediaKey(media(0)))
        assert(!keyboard.handleMediaKey(media(0, down: false)))
        volumeAvailable = true

        let displayOutput = output
        let nativeOutput = AudioOutput(id: 44, name: "Bluetooth", transportType: kAudioDeviceTransportTypeBluetooth)
        volume = []
        // Switching away while held stops DDC writes, and drains the release
        // instead of sending macOS a release without a corresponding press.
        assert(keyboard.handleMediaKey(media(0)))
        output = nativeOutput
        assert(keyboard.handleMediaKey(media(0, repeated: true)))
        assert(keyboard.handleMediaKey(media(0, down: false)))
        assert(volume == [5])
        assert(!keyboard.handleMediaKey(media(0)))
        output = displayOutput
        assert(!keyboard.handleMediaKey(media(0, repeated: true)))
        assert(!keyboard.handleMediaKey(media(0, down: false)))
        assert(volume == [5])
        assert(keyboard.handleMediaKey(media(0)))
        assert(keyboard.handleMediaKey(media(0, down: false)))
        assert(volume == [5, 5])

        // The same ownership rules apply to ordinary function keys and mute.
        assert(keyboard.handleMediaKey(function(kVK_F11)))
        assert(keyboard.handleMediaKey(function(kVK_F10)))
        output = nativeOutput
        assert(keyboard.handleMediaKey(function(kVK_F11, repeated: true)))
        assert(keyboard.handleMediaKey(function(kVK_F11, down: false)))
        assert(keyboard.handleMediaKey(function(kVK_F10, repeated: true)))
        assert(keyboard.handleMediaKey(function(kVK_F10, down: false)))
        assert(volume == [5, 5, -5] && muteCount == 3)
        assert(!keyboard.handleMediaKey(function(kVK_F12)))
        output = displayOutput
        assert(!keyboard.handleMediaKey(function(kVK_F12, repeated: true)))
        assert(!keyboard.handleMediaKey(function(kVK_F12, down: false)))
        assert(keyboard.handleMediaKey(function(kVK_F12)))
        assert(keyboard.handleMediaKey(function(kVK_F12, down: false)))
        assert(volume == [5, 5, -5, 5])
    }
}
