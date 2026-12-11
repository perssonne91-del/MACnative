import Foundation

/// Découverte des disques amovibles (clés USB) via `diskutil list -plist`.
struct USBTarget: Identifiable, Hashable {
    let id: String            // ex. disk2
    let name: String          // ex. "SanDisk Cruzer"
    let sizeBytes: UInt64
    let isRemovable: Bool

    static func listRemovableDisks() -> [USBTarget] {
        let result = Shell.run("/usr/sbin/diskutil", ["list", "-plist"])
        guard let data = result.standardOutput.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let root = plist as? [String: Any],
              let allDisks = root["AllDisksAndPartitions"] as? [[String: Any]]
        else { return [] }

        var targets: [USBTarget] = []
        for disk in allDisks {
            guard let device = disk["DeviceIdentifier"] as? String else { continue }
            guard !device.hasPrefix("disk0"), !device.hasPrefix("disk1") else { continue }

            let size = (disk["TotalSize"] as? NSNumber)?.uint64Value
                ?? (disk["TotalSize"] as? UInt64)
                ?? 0

            let removable = (disk["RemovableMedia"] as? Bool) ?? false
            let external = (disk["Internal"] as? Bool) == false
            guard removable || external else { continue }

            let name = (disk["VolumeName"] as? String)
                ?? (disk["MediaName"] as? String)
                ?? device

            targets.append(USBTarget(id: device, name: name, sizeBytes: size, isRemovable: removable))
        }
        return targets
    }

    var sizeDescription: String {
        let gb = Double(sizeBytes) / 1_000_000_000.0
        return String(format: "%.0f Go", gb)
    }

    /// Dossiers jamais proposés comme cible d'effacement.
    static let forbiddenDiskPrefixes = ["/dev/disk0", "/dev/disk1"]
}
