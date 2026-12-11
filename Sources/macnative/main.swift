import Foundation
import MACnativeCore

/// Interface en ligne de commande de MACnative.
///
///   macnative detect                     — profil de la machine
///   macnative inspect <chemin>           — analyse d'un installateur macOS
///   macnative translate <chemin>         — traduit l'installateur pour cette machine
///       --work <dossier>                 — dossier de travail (défaut : temporaire)
///   macnative export <chemin>            — traduit PUIS exporte
///       --format dmg|iso|usb             — format de sortie (défaut : dmg)
///       --usb diskN                      — disque cible (format usb uniquement)
///       --yes                            — confirme l'effacement du disque cible
///       --work <dossier>                 — dossier de travail
final class CLI {

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())

        guard let command = arguments.first else {
            printUsage()
            exit(0)
        }

        do {
            switch command {
            case "help", "--help", "-h":
                printUsage()
            case "detect":
                try runDetect()
            case "inspect":
                guard arguments.count > 1 else { printUsage(); exit(2) }
                try runInspect(path: arguments[1])
            case "translate":
                try runTranslate(arguments: arguments)
            case "export":
                try runExport(arguments: arguments)
            default:
                print("Commande inconnue : \(command)\n")
                printUsage()
                exit(2)
            }
        } catch {
            Log.error(error.localizedDescription)
            print("Erreur : \(error.localizedDescription)", to: &standardError)
            exit(1)
        }
    }

    private static var standardError = StderrStream()

    private static func printUsage() {
        print("""
        MACnative — traduit les installateurs macOS officiels pour les Mac Intel anciens.

        Utilisation :
          macnative detect
          macnative inspect <installateur>
          macnative translate <installateur> [--work <dossier>]
          macnative export <installateur> [--format dmg|iso|usb] [--usb diskN] [--yes] [--work <dossier>]

        Exemples :
          macnative detect
          macnative inspect "/Applications/Install macOS Monterey.app"
          sudo macnative export ~/Downloads/InstallAssistant.pkg --format usb --usb disk3 --yes
        """)
    }

    // MARK: - Commandes

    private static func runDetect() throws {
        let machine = try MachineProfile.detect()
        print(machine.summary)
        print("Cible MACnative : \(machine.isLegacyIntel ? "oui (Mac Intel ancien)" : "non (machine déjà récente)")")
    }

    private static func runInspect(path: String) throws {
        let installer = try InstallerSource.inspect(at: path)
        print("Type            : \(installer.kind.description)")
        print("Version         : \(installer.version.fullDisplayName)")
        print("Build           : \(installer.build)")
        print("Ère d'installateur : \(installer.version.isLegacyESDEra ? "InstallESD (10.13–10.15)" : "SharedSupport moderne (11+)")")
    }

    private static func runTranslate(arguments: [String]) throws {
        let path = argumentValue(in: arguments, after: 0)
        guard let path = path, !path.isEmpty else { printUsage(); exit(2) }

        let installer = try InstallerSource.inspect(at: path)
        let machine = try MachineProfile.detect()
        let work = workDirectory(from: arguments)
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("MACnative-\(Int(Date().timeIntervalSince1970))", isDirectory: true)

        print("Machine : \(machine.marketingName) [\(machine.modelIdentifier)]")
        print("Installateur : \(installer.version.fullDisplayName)")
        let engine = PatchEngine(installer: installer, machine: machine, workDirectory: work)
        let report = try engine.translate { progress in
            print("[\(Int(progress.fraction * 100)) %] \(progress.message)")
        }
        print("\nTraduction terminée : \(report.translatedAppURL.path)")
        print("Rapport : \(work.appendingPathComponent("RAPPORT-MACnative.txt").path)")
    }

    private static func runExport(arguments: [String]) throws {
        let path = argumentValue(in: arguments, after: 0)
        guard let path = path, !path.isEmpty else { printUsage(); exit(2) }

        let formatRaw = optionValue(in: arguments, for: "--format") ?? "dmg"
        let format: OutputBuilder.OutputFormat
        switch formatRaw {
        case "dmg": format = .diskImage
        case "iso": format = .iso
        case "usb": format = .bootableUSB
        default:
            throw MACnativeError.commandFailed(context: "format", detail: "format inconnu : \(formatRaw) (attendu : dmg, iso, usb)")
        }

        let usbDisk = optionValue(in: arguments, for: "--usb")
        let confirmed = arguments.contains("--yes")

        if format == .bootableUSB {
            guard let usbDisk = usbDisk else {
                throw MACnativeError.noTargetVolume
            }
            try UsbBuilder.validateTarget(usbDisk)
            guard confirmed else {
                throw MACnativeError.unsafeTarget("ajoutez --yes pour confirmer l'effacement de \(usbDisk)")
            }
        }

        let installer = try InstallerSource.inspect(at: path)
        let machine = try MachineProfile.detect()
        let work = workDirectory(from: arguments)
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("MACnative-\(Int(Date().timeIntervalSince1970))", isDirectory: true)

        print("Machine : \(machine.marketingName) [\(machine.modelIdentifier)]")
        print("Installateur : \(installer.version.fullDisplayName)")

        let engine = PatchEngine(installer: installer, machine: machine, workDirectory: work)
        let report = try engine.translate { progress in
            print("[\(Int(progress.fraction * 100)) %] \(progress.message)")
        }

        let builder = OutputBuilder(workDirectory: work)
        let result = try builder.produce(
            format: format,
            translatedAppURL: report.translatedAppURL,
            installer: installer,
            machine: machine,
            usbDisk: usbDisk
        ) { message, fraction in
            print("[\(Int(fraction * 100)) %] \(message)")
        }

        print("\nInstallateur adapté : \(result.url.path)")
        print("Format : \(result.format.displayName)")
    }

    // MARK: - Analyse d'arguments

    private static func optionValue(in arguments: [String], for flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    private static func argumentValue(in arguments: [String], after index: Int) -> String? {
        guard arguments.count > index + 1 else { return nil }
        let candidate = arguments[index + 1]
        return candidate.hasPrefix("--") ? nil : candidate
    }

    private static func workDirectory(from arguments: [String]) -> URL? {
        guard let path = optionValue(in: arguments, for: "--work") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

struct StderrStream: TextOutputStream {
    mutating func write(_ string: String) {
        FileHandle.standardError.write(string.data(using: .utf8)!)
    }
}

CLI.main()
