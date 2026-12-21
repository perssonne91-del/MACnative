import Foundation

/// Construit le support d'installation final : clé USB réelle ou volume image.
public final class UsbBuilder {

    public struct Options {
        /// Identifiant de disque cible (ex. « disk2 »).
        public let deviceIdentifier: String
        public let translatedAppURL: URL
        public let installer: InstallerSource
        public let machine: MachineProfile
        /// Confirmation explicite exigée pour tout effacement.
        public let confirmedErase: Bool

        public init(
            deviceIdentifier: String,
            translatedAppURL: URL,
            installer: InstallerSource,
            machine: MachineProfile,
            confirmedErase: Bool
        ) {
            self.deviceIdentifier = deviceIdentifier
            self.translatedAppURL = translatedAppURL
            self.installer = installer
            self.machine = machine
            self.confirmedErase = confirmedErase
        }
    }

    public typealias ProgressHandler = (String, Double) -> Void

    private let options: Options

    public init(options: Options) {
        self.options = options
    }

    // MARK: - Identifiants de disques

    /// Vrai pour un disque entier (« disk2 »), faux pour une partition (« disk2s1 »).
    static func isWholeDiskIdentifier(_ identifier: String) -> Bool {
        let clean = identifier.replacingOccurrences(of: "/dev/", with: "")
        guard clean.hasPrefix("disk") else { return false }
        let number = clean.dropFirst(4)
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }

    /// Réduit un identifiant de volume (« disk2s1 ») à son disque entier (« disk2 »).
    static func wholeDiskIdentifier(of identifier: String) -> String {
        let clean = identifier.replacingOccurrences(of: "/dev/", with: "")
        guard let suffixStart = clean.lastIndex(of: "s") else { return clean }
        let prefix = clean[..<suffixStart]
        let suffix = clean[clean.index(after: suffixStart)...]
        guard Self.isWholeDiskIdentifier(String(prefix)),
              !suffix.isEmpty, suffix.allSatisfy(\.isNumber)
        else { return clean }
        return String(prefix)
    }

    // MARK: - Sécurité

    public static func validateTarget(_ deviceIdentifier: String) throws {
        guard isWholeDiskIdentifier(deviceIdentifier) else {
            throw MACnativeError.unsafeTarget(
                "« \(deviceIdentifier) » n'est pas un disque entier — un identifiant comme disk2 est attendu (pas de partition disk2s1)."
            )
        }
        let clean = deviceIdentifier.replacingOccurrences(of: "/dev/", with: "")
        for forbidden in ["disk0", "disk1"] where clean == forbidden {
            throw MACnativeError.unsafeTarget("\(clean) est réservé au disque système — effacement refusé.")
        }
        // Le disque système réel est détecté dynamiquement : il n'est pas toujours disk0/disk1.
        if let systemDisk = systemDiskIdentifier(), systemDisk == clean {
            throw MACnativeError.unsafeTarget("\(clean) est le disque système — effacement refusé.")
        }
    }

    /// Disque entier qui héberge le volume système (« / »), s'il est détectable.
    private static func systemDiskIdentifier() -> String? {
        let result = Shell.run("/usr/sbin/diskutil", ["info", "-plist", "/"])
        guard let data = result.standardOutput.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: Any],
              let device = dict["DeviceIdentifier"] as? String
        else { return nil }
        return wholeDiskIdentifier(of: device)
    }

    // MARK: - Construction

    public func build(onProgress: @escaping ProgressHandler) throws {
        try Self.validateTarget(options.deviceIdentifier)
        guard options.confirmedErase else {
            throw MACnativeError.unsafeTarget("effacement non confirmé explicitement par l'utilisateur")
        }

        let target = options.deviceIdentifier.replacingOccurrences(of: "/dev/", with: "")
        let volumeName = "Install macOS"
        onProgress("Effacement de \(target)…", 0.05)
        _ = try Shell.runWithPrivileges(
            "/usr/sbin/diskutil",
            ["eraseDisk", "JHFS+", volumeName, "GPT", target],
            context: "effacement et formatage de \(target)"
        )

        // La numérotation de la partition créée n'est pas garantie (s1, s2…) :
        // on la relit dans la table de partitions au lieu de la deviner.
        let volumeDevice = try firstPartitionDevice(of: target)
        let mountPoint = try waitForMount(of: volumeDevice)

        switch options.installer.version.isLegacyESDEra {
        case true:
            try buildLegacy(volumeDevice: volumeDevice, onProgress: onProgress)
        case false:
            try buildModern(mountPoint: mountPoint, onProgress: onProgress)
        }

        onProgress("Terminé : le support d'installation est prêt.", 1.0)
    }

    /// Premier périphérique de partition du disque donné (ex. « disk2s2 »).
    private func firstPartitionDevice(of disk: String) throws -> String {
        let result = Shell.run("/usr/sbin/diskutil", ["list", "-plist", disk])
        guard let data = result.standardOutput.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let root = plist as? [String: Any],
              let disks = root["AllDisksAndPartitions"] as? [[String: Any]],
              let target = disks.first(where: { $0["DeviceIdentifier"] as? String == disk }),
              let partitions = target["Partitions"] as? [[String: Any]],
              let first = partitions.first,
              let device = first["DeviceIdentifier"] as? String
        else {
            throw MACnativeError.commandFailed(
                context: "lecture de la table de partitions de \(disk)",
                detail: result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return device
    }

    private func waitForMount(of device: String) throws -> String {
        for _ in 0..<30 {
            let info = Shell.run("/usr/sbin/diskutil", ["info", "-plist", device])
            if let data = info.standardOutput.data(using: .utf8),
               let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
               let dict = plist as? [String: Any],
               let mountPoint = dict["MountPoint"] as? String, !mountPoint.isEmpty {
                return mountPoint
            }
            Thread.sleep(forTimeInterval: 1)
        }
        throw MACnativeError.commandFailed(context: "montage du volume cible", detail: "\(device) jamais monté")
    }

    // MARK: - Ère ESD (10.13 – 10.15)

    private func buildLegacy(volumeDevice: String, onProgress: @escaping ProgressHandler) throws {
        let fm = FileManager.default
        let sharedSupport = options.translatedAppURL.appendingPathComponent("Contents/SharedSupport")
        let baseSystem = sharedSupport.appendingPathComponent("BaseSystem.dmg")
        guard fm.fileExists(atPath: baseSystem.path) else {
            throw MACnativeError.invalidInstaller("BaseSystem.dmg absent de l'installateur traduit")
        }

        onProgress("Restauration du système de base…", 0.2)
        _ = try Shell.runWithPrivileges(
            "/usr/bin/asr",
            ["restore", "--source", baseSystem.path, "--target", "/dev/\(volumeDevice)", "--erase", "--noprompt"],
            context: "restauration de BaseSystem.dmg sur \(volumeDevice)"
        )

        let restoredVolume = try waitForMount(of: volumeDevice)

        onProgress("Copie des paquets d'installation…", 0.45)
        let packagesOnVolume = URL(fileURLWithPath: restoredVolume)
            .appendingPathComponent("System/Installation/Packages")
        try? fm.removeItem(at: packagesOnVolume)
        try fm.createDirectory(at: packagesOnVolume, withIntermediateDirectories: true)

        let esdMount = try DmgTool.attachReadOnly(url: sharedSupport.appendingPathComponent("InstallESD.dmg"))
        defer { try? DmgTool.detach(mountPoint: esdMount.mountPoint) }

        let esdPackages = URL(fileURLWithPath: esdMount.mountPoint).appendingPathComponent("Packages")
        _ = try Shell.runWithPrivileges(
            "/usr/bin/ditto",
            [esdPackages.path, packagesOnVolume.path],
            context: "copie des paquets d'installation"
        )

        onProgress("Enregistrement de la machine dans le support…", 0.75)
        if let installInfo = PlistPatcher.findFile(named: "InstallInfo.plist", in: URL(fileURLWithPath: esdMount.mountPoint)) {
            let destination = URL(fileURLWithPath: restoredVolume).appendingPathComponent("InstallInfo.plist")
            try? fm.removeItem(at: destination)
            try? fm.copyItem(at: installInfo, to: destination)
        }

        onProgress("Rendu du support démarrable…", 0.9)
        let coreServices = URL(fileURLWithPath: restoredVolume)
            .appendingPathComponent("System/Library/CoreServices")
        _ = try Shell.runWithPrivileges(
            "/usr/sbin/bless",
            ["--folder", coreServices.path, "--openfolder", coreServices.path],
            context: "bless du volume \(restoredVolume)"
        )

        copyTranslatedReport(to: URL(fileURLWithPath: restoredVolume))
    }

    // MARK: - Ère moderne (Big Sur et plus récents)

    private func buildModern(mountPoint: String, onProgress: @escaping ProgressHandler) throws {
        let createinstallmedia = options.translatedAppURL
            .appendingPathComponent("Contents/Resources/createinstallmedia")
        guard FileManager.default.fileExists(atPath: createinstallmedia.path) else {
            throw MACnativeError.invalidInstaller("createinstallmedia introuvable dans l'installateur traduit")
        }

        onProgress("Écriture du support d'installation (createinstallmedia)…", 0.3)
        // createinstallmedia écrit sur le volume cible : les droits administrateur
        // sont indispensables, sinon l'écriture échoue avec une erreur de permissions.
        _ = try Shell.runWithPrivileges(
            createinstallmedia.path,
            ["--volume", mountPoint, "--nointeraction"],
            context: "création du support avec createinstallmedia"
        )

        onProgress("Enregistrement du rapport de traduction…", 0.95)
        let finalVolumeName = "Install macOS"
        let volumeURL = URL(fileURLWithPath: "/Volumes").appendingPathComponent(finalVolumeName)
        if FileManager.default.fileExists(atPath: volumeURL.path) {
            copyTranslatedReport(to: volumeURL)
        }
    }

    private func copyTranslatedReport(to volume: URL) {
        let report = workDirectoryReport()
        guard let report = report else { return }
        let destination = volume.appendingPathComponent("RAPPORT-MACnative.txt")
        try? FileManager.default.copyItem(at: report, to: destination)
    }

    private func workDirectoryReport() -> URL? {
        let candidate = options.translatedAppURL
            .deletingLastPathComponent()
            .appendingPathComponent("RAPPORT-MACnative.txt")
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }
}
