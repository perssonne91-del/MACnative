import Foundation

/// Produit le « fichier d'installation propre » : une image prête à copier
/// sur clé USB (ou à graver), contenant l'installateur traduit pour la machine.
public final class OutputBuilder {

    public enum OutputFormat: String, CaseIterable, Identifiable {
        case bootableUSB
        case diskImage
        case iso

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .bootableUSB: return "Clé USB démarrable"
            case .diskImage: return "Fichier .dmg (installateur propre)"
            case .iso: return "Fichier .iso (gravable)"
            }
        }

        public var fileExtension: String {
            switch self {
            case .bootableUSB: return ""
            case .diskImage: return "dmg"
            case .iso: return "iso"
            }
        }
    }

    public struct Result {
        public let url: URL
        public let format: OutputFormat
    }

    private let workDirectory: URL

    public init(workDirectory: URL) {
        self.workDirectory = workDirectory
    }

    /// Crée une « USB virtuelle » : une image disque sparse traitée exactement
    /// comme une clé USB, puis exportée au format demandé.
    public func produce(
        format: OutputFormat,
        translatedAppURL: URL,
        installer: InstallerSource,
        machine: MachineProfile,
        usbDisk: String?,
        onProgress: @escaping (String, Double) -> Void
    ) throws -> Result {

        let baseName = "MACnative-\(installer.version.description)-\(machine.modelIdentifier)"
            .replacingOccurrences(of: " ", with: "-")

        switch format {
        case .bootableUSB:
            guard let usbDisk = usbDisk else { throw MACnativeError.noTargetVolume }
            let target = usbDisk.replacingOccurrences(of: "/dev/", with: "")
            let builder = UsbBuilder(options: .init(
                deviceIdentifier: target,
                translatedAppURL: translatedAppURL,
                installer: installer,
                machine: machine,
                confirmedErase: true
            ))
            try builder.build(onProgress: onProgress)
            return Result(url: URL(fileURLWithPath: "/dev/\(target)"), format: format)

        case .diskImage, .iso:
            let sparseURL = workDirectory.appendingPathComponent("\(baseName).sparseimage")
            onProgress("Création de l'image de travail (USB virtuelle)…", 0.1)
            try DmgTool.createVirtualUSB(at: sparseURL, sizeGB: 16, volumeName: "Install macOS")

            let attach = try Shell.runOrThrow(
                "/usr/bin/hdiutil",
                ["attach", sparseURL.path, "-nobrowse", "-plist"],
                "montage de l'USB virtuelle"
            )
            guard let data = attach.standardOutput.data(using: .utf8),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                  let entries = plist as? [[String: Any]]
            else {
                throw MACnativeError.commandFailed(context: "montage de l'USB virtuelle", detail: attach.combinedOutput)
            }
            let devices = entries.compactMap { $0["dev-entry"] as? String }
            // L'image montée expose le disque entier ET sa partition : on vise le
            // disque entier, car c'est lui que UsbBuilder doit effacer et réécrire.
            guard let device = devices.first(where: { UsbBuilder.isWholeDiskIdentifier($0) }) ?? devices.last else {
                throw MACnativeError.commandFailed(context: "montage de l'USB virtuelle", detail: "aucun périphérique dans la sortie hdiutil")
            }
            defer { _ = Shell.run("/usr/bin/hdiutil", ["detach", device, "-force"]) }

            let builder = UsbBuilder(options: .init(
                deviceIdentifier: device.replacingOccurrences(of: "/dev/", with: ""),
                translatedAppURL: translatedAppURL,
                installer: installer,
                machine: machine,
                confirmedErase: true
            ))
            try builder.build(onProgress: onProgress)

            let destination = workDirectory.appendingPathComponent("\(baseName).\(format.fileExtension)")
            onProgress("Export du fichier d'installation propre…", 0.9)
            switch format {
            case .diskImage:
                try DmgTool.convertToCompressedDMG(source: sparseURL, destination: destination)
            case .iso:
                try DmgTool.convertToHybridISO(source: sparseURL, destination: destination)
            case .bootableUSB:
                break
            }
            try? FileManager.default.removeItem(at: sparseURL)
            return Result(url: destination, format: format)
        }
    }
}
