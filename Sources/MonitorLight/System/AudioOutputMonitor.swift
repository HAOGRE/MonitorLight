import CoreAudio
import Foundation

struct AudioOutput: Equatable {
    let id: AudioDeviceID
    let name: String
    let transportType: UInt32?

    /// The personal setup has one display. With multiple displays we cannot
    /// safely associate a Core Audio device with the selected DDC display.
    func usesDisplayVolume(displayCount: Int) -> Bool {
        displayCount == 1 &&
            (transportType == kAudioDeviceTransportTypeHDMI || transportType == kAudioDeviceTransportTypeDisplayPort)
    }
}

/// Cache the default playback output so the event tap never waits on Core Audio.
/// All reads and listener callbacks run on the main queue, like KeyboardController.
final class AudioOutputMonitor {
    private(set) var output: AudioOutput?
    private var listener: AudioObjectPropertyListenerBlock?
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    init() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refresh() }
        var property = address
        if AudioObjectAddPropertyListenerBlock(system, &property, .main, block) == noErr {
            listener = block
        }
        refresh()
    }

    deinit {
        if let listener {
            var property = address
            AudioObjectRemovePropertyListenerBlock(system, &property, .main, listener)
        }
    }

    /// Also called by the existing health check to recover from audio restarts
    /// or a failed listener. Unknown or unreadable outputs always go to macOS.
    func refresh() {
        var property = address
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else {
            output = nil
            return
        }
        property.mSelector = kAudioDevicePropertyTransportType
        var transport: UInt32 = 0
        size = UInt32(MemoryLayout.size(ofValue: transport))
        let status = AudioObjectGetPropertyData(device, &property, 0, nil, &size, &transport)
        property.mSelector = kAudioObjectPropertyName
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout.size(ofValue: name))
        let nameStatus = AudioObjectGetPropertyData(device, &property, 0, nil, &size, &name)
        output = AudioOutput(id: device, name: nameStatus == noErr ? (name?.takeRetainedValue() as String? ?? "") : "",
                             transportType: status == noErr ? transport : nil)
    }

    var diagnostics: [String: Any] {
        ["deviceID": output?.id ?? kAudioObjectUnknown, "name": output?.name ?? "unknown",
         "transportType": output?.transportType.map { String($0, radix: 16) } ?? "unknown",
         "listenerActive": listener != nil]
    }
}
