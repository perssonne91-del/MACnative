import Foundation

/// Construit le support d'installation final : clé USB réelle ou volume image.
final class UsbBuilder {

    struct Options {
        /// Identifiant de disque cible (ex. « disk2 ») ou de volume attaché.
        let deviceIdentifier: String
        let translatedAppURL: URL
        let installer: InstallerSource
        let machine: MachineProfile
        /// Confirmation explicite exigée pour tout effacement.
        let confirmedErase: Bool
    }

    typealias ProgressHandler = (String, Double) -> Void

    private let options: Options

    init(options: Options) {
        self.options = options
    }

    // MARK: - Sécurité

    static func validateTarget(_ deviceIdentifier: String) throws {
        let clean = deviceIdentifier.replacingOccurrences(of: "/dev/", with: "")
        for forbidden in ["disk0", "disk1"] where clean == forbidden || clean.hasPrefix("\(forbidden)s") {
            throw MACnativeError.unsafeTarget("\(clean) est le disque système — effacement refusé.")
        }
        guard clean.hasPrefix("disk") else {
            throw MACnativeError.unsafeTarget("identifiant de disque invalide : \(deviceIdentifier)")
        }
    }

    // MARK: - Construction

    func build(onProgress: @escaping ProgressHandler) throws {
        try Self.validateTarget(options.deviceIdentifier)
        guard options.confirmedErase else {
            throw MACnativeError.unsafeTarget("effacement non confirmé explicitement par l'utilisateur")
        }

        let volumeName = "Install macOS"
        onProgress("Effacement de \(options.deviceIdentifier)…", 0.05)
        _ = try Shell.runWithPrivileges(
            "/usr/sbin/diskutil",
            ["eraseDisk", "JHFS+", volumeName, "GPT", options.deviceIdentifier],
            context: "effacement et formatage de \(options.deviceIdentifier)"
        )

        let volumeDevice = options.deviceIdentifier + "s2"
        let mountPoint = try waitForMount(of: volumeDevice)

        switch options.installer.version.isLegacyESDEra {
        case true:
            try buildLegacy(volumeDevice: volumeDevice, onProgress: onProgress)
        case false:
            try buildModern(mountPoint: mountPoint, onProgress: onProgress)
        }

        onProgress("Terminé : le support d'installation est prêt.", 1.0)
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
        _ = try Shell.runOrThrow(
            createinstallmedia.path,
            ["--volume", mountPoint, "--nointeraction"],
            "création du support avec createinstallmedia"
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
