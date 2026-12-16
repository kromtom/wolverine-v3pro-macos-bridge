import Foundation
import Observation
import SwiftUI // Array.move(fromOffsets:toOffset:)

/// One USB vendor/product ID the bridge tries to open. Only controllers that expose the Xbox GIP
/// interface (class FF, subclass 47, protocol D0) work; the core rejects others with
/// GIP_ERR_NO_IFACE.
struct USBDeviceID: Codable, Hashable, Identifiable, Sendable {
    var vendorID: UInt16
    var productID: UInt16
    var name: String
    /// Shipped with the app: cannot be edited or removed, but can be moved.
    var builtIn = false

    /// "vvvv:pppp". Unique within a list: DeviceListStore rejects duplicates.
    var id: String { String(format: "%04x:%04x", vendorID, productID) }
    var label: String { name.isEmpty ? id : "\(name) (\(id))" }
}

/// The ordered controller list, stored in UserDefaults. The bridge tries the IDs from top to
/// bottom on each open attempt and uses the first controller it finds.
enum DeviceList {
    /// Shipped GIP controllers. 1532:0a3f is the Wolverine V3 Pro in Xbox mode, wired and
    /// through the 2.4 GHz receiver (same ID), verified. 1532:0a72 is the Wolverine V4 Pro in GIP
    /// mode (Function + Menu + X) per one user report; untested.
    static let builtIn: [USBDeviceID] = [
        USBDeviceID(vendorID: 0x1532, productID: 0x0A3F, name: "Razer Wolverine V3 Pro (Xbox mode)", builtIn: true),
        USBDeviceID(vendorID: 0x1532, productID: 0x0A72, name: "Razer Wolverine V4 Pro (GIP mode)", builtIn: true),
    ]

    static let defaultsKey = "controllerIDs"

    /// The stored list, normalized: built-in entries keep their stored position but take their
    /// name from the app, built-ins missing from the store are inserted at the top, and stored
    /// built-ins the app no longer ships are dropped.
    static func load(from defaults: UserDefaults = .standard) -> [USBDeviceID] {
        guard let data = defaults.data(forKey: defaultsKey),
              let stored = try? JSONDecoder().decode([USBDeviceID].self, from: data)
        else { return builtIn }
        return normalize(stored)
    }

    static func save(_ list: [USBDeviceID], to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    static func normalize(_ list: [USBDeviceID]) -> [USBDeviceID] {
        let shipped = Dictionary(uniqueKeysWithValues: builtIn.map { ($0.id, $0) })
        var seen = Set<String>()
        var out: [USBDeviceID] = []
        for e in list where seen.insert(e.id).inserted {
            if let b = shipped[e.id] { out.append(b) } else if !e.builtIn { out.append(e) }
        }
        let missing = builtIn.filter { !seen.contains($0.id) }
        return missing + out
    }

    /// Parses "1532", "0x1532" or "0X1532" (1 to 4 hex digits, not 0).
    static func parseHex(_ text: String) -> UInt16? {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s.lowercased().hasPrefix("0x") { s = String(s.dropFirst(2)) }
        guard (1...4).contains(s.count), let v = UInt16(s, radix: 16), v != 0 else { return nil }
        return v
    }
}

/// Main-thread owner of the list for the settings window. Every change is saved and passed to
/// `onChange`, which hands it to the reader; the reader uses it from its next open attempt.
@MainActor @Observable
final class DeviceListStore {
    private(set) var devices: [USBDeviceID]
    @ObservationIgnored var onChange: (([USBDeviceID]) -> Void)?

    init() { devices = DeviceList.load() }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        devices.move(fromOffsets: source, toOffset: destination)
        commit()
    }

    /// Adds an entry, or replaces the user entry `replacing` (an id) in place. Returns an error
    /// message instead when the input is invalid or the ID is already listed.
    func save(vendor: String, product: String, name: String, replacing: String? = nil) -> String? {
        guard let vid = DeviceList.parseHex(vendor) else { return "Vendor ID must be 1 to 4 hex digits, not 0." }
        guard let pid = DeviceList.parseHex(product) else { return "Product ID must be 1 to 4 hex digits, not 0." }
        let entry = USBDeviceID(vendorID: vid, productID: pid, name: name.trimmingCharacters(in: .whitespaces))
        if let other = devices.first(where: { $0.id == entry.id && $0.id != replacing }) {
            return "\(other.id) is already in the list\(other.name.isEmpty ? "" : " as \(other.name)")."
        }
        if let replacing, let i = devices.firstIndex(where: { $0.id == replacing && !$0.builtIn }) {
            devices[i] = entry
        } else {
            devices.append(entry)
        }
        commit()
        return nil
    }

    /// Removes user entries; built-in entries are kept.
    func remove(ids: Set<String>) {
        devices.removeAll { ids.contains($0.id) && !$0.builtIn }
        commit()
    }

    private func commit() {
        DeviceList.save(devices)
        onChange?(devices)
    }
}
