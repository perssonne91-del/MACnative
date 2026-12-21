import Foundation

/// Enveloppe de `hdiutil` : montage, création et conversion d'images disque.
enum DmgTool {

    struct MountedVolume {
        let device: String
        let mountPoint: String
    }

    // MARK: - Montage

    static func attachReadOnly(url: URL) throws -> MountedVolume {
        let result = try Shell.runOrThrow(
            "/usr/bin/hdiutil",
            ["attach", url.path, "-readonly", "-nobrowse", "-plist"],
            "montage de \(url.lastPathComponent)"
        )
        return try parseAttachPlist(result.standardOutput)
    }

    /// Monte une image avec un fichier « shadow » : les modifications sont
    /// écrites dans le shadow, ce qui permet de patcher une image normalement en lecture seule.
    static func attachWithShadow(url: URL, shadowPath: String) throws -> MountedVolume {
        let result = try Shell.runOrThrow(
            "/usr/bin/hdiutil",
            ["attach", url.path, "-readwrite", "-nobrowse", "-shadow", shadowPath, "-plist"],
            "montage avec shadow de \(url.lastPathComponent)"
        )
        return try parseAttachPlist(result.standardOutput)
    }

    private static func parseAttachPlist(_ output: String) throws -> MountedVolume {
        guard let data = output.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let entries = plist as? [[String: Any]]
        else {
            throw MACnativeError.commandFailed(context: "analyse de la sortie hdiutil", detail: output)
        }

        var device: String?
        var mountPoint: String?
        for entry in entries {
            if let dev = entry["dev-entry"] as? String { device = dev }
            if let mp = entry["mount-point"] as? String { mountPoint = mp }
        }
        guard let device = device, let mountPoint = mountPoint else {
            throw MACnativeError.commandFailed(context: "point de montage introuvable", detail: output)
        }
        return MountedVolume(device: device, mountPoint: mountPoint)
    }

    static func detach(mountPoint: String) throws {
        _ = Shell.run("/usr/bin/hdiutil", ["detach", mountPoint, "-force"])
        Log.info("Démontage de \(mountPoint)")
    }

    static func detach(device: String) throws {
        _ = Shell.run("/usr/bin/hdiutil", ["detach", device, "-force"])
        Log.info("Démontage de \(device)")
    }

    // MARK: - Création

    /// Crée une image sparse « USB virtuelle » formatée HFS+ journalisé (GPT),
    /// utilisable exactement comme une clé USB quand on n'en a pas sous la main.
    static func createVirtualUSB(at url: URL, sizeGB: Int, volumeName: String) throws {
        try? FileManager.default.removeItem(at: url)
        _ = try Shell.runOrThrow(
            "/usr/bin/hdiutil",
            [
                "create", "-size", "\(sizeGB)g", "-type", "SPARSE",
                "-fs", "Journaled HFS+",
                "-volname", volumeName,
                "-layout", "GPTSPUD",
                url.path
            ],
            "création de l'image USB virtuelle"
        )
    }

    /// Reconstruit une image propre intégrant les modifications faites via le shadow.
    /// Le DMG original reste intact sur le disque ; seul le DMG reconstruit est patché.
    static func flattenWithShadow(source: URL, shadow: String, destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        _ = try Shell.runOrThrow(
            "/usr/bin/hdiutil",
            ["convert", source.path, "-shadow", shadow, "-format", "UDZO", "-o", destination.path],
            "réassemblage de \(source.lastPathComponent)"
        )
    }

    // MARK: - Conversion / export

    /// Convertit une image sparse en DMG compressé lisible partout.
    static func convertToCompressedDMG(source: URL, destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        _ = try Shell.runOrThrow(
            "/usr/bin/hdiutil",
            ["convert", source.path, "-format", "UDZO", "-o", destination.path],
            "conversion en DMG compressé"
        )
    }

    /// Exporte une image en ISO hybride (gravable, lisible aussi sous Windows/Linux).
    static func convertToHybridISO(source: URL, destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        _ = try Shell.runOrThrow(
            "/usr/bin/hdiutil",
            [
                "makehybrid", "-iso", "-joliet", "-hfs",
                "-default-volume-name", source.deletingPathExtension().lastPathComponent,
                "-o", destination.path, source.path
            ],
            "création de l'ISO hybride"
        )
    }
}
