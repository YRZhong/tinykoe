import CoreAudio
import Foundation

/// Temporarily mutes the default macOS audio output device during dictation
/// and restores its prior mute state when the session ends or cancels.
final class SystemMuter {
    private var mutedDeviceID: AudioDeviceID?
    private var mutedElements: [AudioObjectPropertyElement] = []

    func muteIfNeeded() {
        guard mutedDeviceID == nil else { return }
        guard let deviceID = defaultOutputDeviceID() else { return }

        let candidateElements: [AudioObjectPropertyElement] = [
            kAudioObjectPropertyElementMain, 1, 2,
        ]
        var actuallyMuted: [AudioObjectPropertyElement] = []

        for element in candidateElements {
            var addr = muteAddress(element: element)
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var settable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
                  settable.boolValue
            else { continue }

            var currentMute: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &currentMute) == noErr else {
                continue
            }
            // Already muted by user — leave it untouched.
            if currentMute != 0 { continue }

            var muteOn: UInt32 = 1
            if AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &muteOn) == noErr {
                actuallyMuted.append(element)
                // If main element succeeded, no need to touch per-channel elements.
                if element == kAudioObjectPropertyElementMain { break }
            }
        }

        if !actuallyMuted.isEmpty {
            mutedDeviceID = deviceID
            mutedElements = actuallyMuted
            Log.audio.debug("System audio muted for dictation")
        }
    }

    func restore() {
        guard let deviceID = mutedDeviceID else { return }
        let elements = mutedElements
        mutedDeviceID = nil
        mutedElements = []

        var muteOff: UInt32 = 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        for element in elements {
            var addr = muteAddress(element: element)
            _ = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &muteOff)
        }
        Log.audio.debug("System audio restored")
    }

    private func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private func muteAddress(element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
    }
}
