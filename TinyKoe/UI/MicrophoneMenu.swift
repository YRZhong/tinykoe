import AppKit

/// Menu items for picking the microphone, shared by Settings and the menu
/// bar. Each item's `representedObject` is the device UID, or "" for the
/// system default.
enum MicrophoneMenu {
    /// The items and the index of the current choice. A picked microphone
    /// that is not connected stays listed, so the choice is not lost while
    /// the system default stands in for it.
    static func items(action: Selector?, target: AnyObject?) -> (items: [NSMenuItem], selected: Int) {
        let picked = Settings.shared.microphone
        var items: [NSMenuItem] = []
        func add(_ title: String, uid: String, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = uid
            item.isEnabled = enabled
            items.append(item)
        }

        let defaultName = AudioDevices.defaultInputName()
        add(defaultName.map { "System Default (\($0))" } ?? "System Default", uid: "")
        let devices = AudioDevices.inputDevices()
        for device in devices {
            add(device.name, uid: device.uid)
        }
        if let picked, !devices.contains(where: { $0.uid == picked.uid }) {
            add("\(picked.name) (not connected)", uid: picked.uid)
        }

        let selected = items.firstIndex { ($0.representedObject as? String) == (picked?.uid ?? "") } ?? 0
        return (items, selected)
    }

    /// Saves the choice an item stands for.
    static func choose(_ item: NSMenuItem) {
        guard let uid = item.representedObject as? String else { return }
        let settings = Settings.shared
        if uid.isEmpty {
            settings.microphone = nil
        } else if let device = AudioDevices.device(uid: uid) {
            settings.microphone = (device.uid, device.name)
        }
        // A disconnected pick is already the saved choice: nothing to do.
    }
}
