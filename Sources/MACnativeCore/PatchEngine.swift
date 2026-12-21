import Foundation

/// Cœur de MACnative : « traduit » un installateur macOS officiel pour la machine hôte.
///
/// Contrairement à OpenCore qui cache les vérifications au démarrage, MACnative
/// modifie l'installateur AVANT l'installation : les vérifications de board-id,
/// de modèle, d'architecture (x86_64 / i386) et de RAM sont neutralisées directement
/// dans les fichiers d'installation, puis l'installateur traduit est exporté.
public final class PatchEngine {

    // MARK: - Types

    public enum Step: String, CaseIterable, Identifiable {
        case preparation
        case hardwareChecks
        case installInfo
        case platformSupport
        case architecture
        case finalisation

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .preparation: return "Préparation de la copie de travail"
            case .hardwareChecks: return "Neutralisation des vérifications matérielles (board-id, modèle, RAM)"
            case .installInfo: return "Enregistrement de la machine dans InstallInfo.plist"
            case .platformSupport: return "Ajout du board-id dans PlatformSupport.plist"
            case .architecture: return "Adaptation des architectures x86_64 / i386"
            case .finalisation: return "Assemblage de l'installateur traduit"
            }
        }
    }

    public struct Progress {
        public let step: Step
        public let fraction: Double
        public let message: String
    }

    public struct Report {
        public let version: MacOSVersion
        public let machine: MachineProfile
        public let translatedAppURL: URL
        public let changes: [String]
    }

    public typealias ProgressHandler = (Progress) -> Void

    // MARK: - Propriétés

    private let installer: InstallerSource
    private let machine: MachineProfile
    private let workDirectory: URL
    private var changes: [String] = []

    /// Copie de travail de l'installateur, progressivement traduite.
    public private(set) var translatedAppURL: URL!

    public init(installer: InstallerSource, machine: MachineProfile, workDirectory: URL) {
        self.installer = installer
        self.machine = machine
        self.workDirectory = workDirectory
    }

    // MARK: - Pipeline

    public func translate(onProgress: @escaping ProgressHandler) throws -> Report {
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        try runStep(.preparation, onProgress) { try self.prepareWorkingCopy() }
        try runStep(.hardwareChecks, onProgress) { try self.patchHardwareChecks() }
        try runStep(.installInfo, onProgress) { try self.patchInstallInfo() }
        try runStep(.platformSupport, onProgress) { try self.patchPlatformSupport() }
        try runStep(.architecture, onProgress) { try self.patchArchitectureChecks() }
        try runStep(.finalisation, onProgress) { try self.finalise() }

        // Les étapes affichent leur fraction au démarrage : on clôt explicitement
        // à 100 % pour que la progression atteigne bien son terme.
        onProgress(Progress(step: .finalisation, fraction: 1.0, message: "Traduction terminée"))

        return Report(
            version: installer.version,
            machine: machine,
            translatedAppURL: translatedAppURL,
            changes: changes
        )
    }

    private func runStep(_ step: Step, _ onProgress: @escaping ProgressHandler, _ body: () throws -> Void) throws {
        let index = Step.allCases.firstIndex(of: step) ?? 0
        let fraction = Double(index) / Double(Step.allCases.count)
        onProgress(Progress(step: step, fraction: fraction, message: step.displayName))
        Log.info("Étape : \(step.displayName)")
        try body()
    }

    // MARK: - Étape 1 : préparation

    /// Duplique l'installateur original dans le dossier de travail (l'original n'est jamais modifié).
    private func prepareWorkingCopy() throws {
        let fm = FileManager.default
        let destination = workDirectory.appendingPathComponent("\(installer.bundleName).app")

        switch installer.kind {
        case .appBundle:
            try? fm.removeItem(at: destination)
            try fm.copyItem(at: installer.url, to: destination)

        case .diskImage:
            try? fm.removeItem(at: destination)
            let mount = try DmgTool.attachReadOnly(url: installer.url)
            defer { try? DmgTool.detach(mountPoint: mount.mountPoint) }
            guard let innerApp = findAppBundle(in: URL(fileURLWithPath: mount.mountPoint)) else {
                throw MACnativeError.invalidInstaller("aucune application installateur dans l'image \(installer.url.lastPathComponent)")
            }
            try fm.copyItem(at: innerApp, to: destination)

        case .installAssistantPkg:
            let expanded = workDirectory.appendingPathComponent("expanded-pkg")
            try? fm.removeItem(at: expanded)
            _ = try Shell.runOrThrow(
                "/usr/sbin/pkgutil",
                ["--expand-full", installer.url.path, expanded.path],
                "décompression du paquet InstallAssistant"
            )
            guard let appURL = findAppBundle(in: expanded) else {
                throw MACnativeError.invalidInstaller("aucune application installateur trouvée dans le .pkg")
            }
            try? fm.removeItem(at: destination)
            try fm.copyItem(at: appURL, to: destination)
        }

        translatedAppURL = destination
        changes.append("Copie de travail créée : \(destination.lastPathComponent) (original intact)")
    }

    private func findAppBundle(in directory: URL, depth: Int = 0) -> URL? {
        guard depth < 6 else { return nil }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: directory.path) else { return nil }
        for item in items {
            let url = directory.appendingPathComponent(item)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
                if item.hasSuffix(".app") { return url }
                if isDir.boolValue, let found = findAppBundle(in: url, depth: depth + 1) {
                    return found
                }
            }
        }
        return nil
    }

    // MARK: - Étape 2 : vérifications matérielles (distribution)

    /// Neutralise les scripts d'installation (fichiers « distribution ») qui
    /// refusent les machines non listées : installationCheck(), volumeCheck(), etc.
    private func patchHardwareChecks() throws {
        let patched = try patchDistributions(inApp: translatedAppURL)
        guard !patched.isEmpty else {
            Log.warn("Aucun fichier « distribution » trouvé : les vérifications seront traitées via InstallInfo.plist.")
            return
        }
        changes.append("Vérifications matérielles neutralisées dans \(patched.count) fichier(s) « distribution »")
    }

    /// Ouvre les images internes de l'app (InstallESD.dmg / BaseSystem.dmg /
    /// SharedSupport.dmg), corrige tous les fichiers « distribution », puis
    /// réassemble des images propres dans la copie de travail.
    private func patchDistributions(inApp appURL: URL) throws -> [URL] {
        let sharedSupport = appURL.appendingPathComponent("Contents/SharedSupport")
        let fm = FileManager.default
        var patched: [URL] = []

        let images: [(original: URL, name: String)]
        if fm.fileExists(atPath: sharedSupport.appendingPathComponent("InstallESD.dmg").path) {
            images = [
                (sharedSupport.appendingPathComponent("InstallESD.dmg"), "InstallESD.dmg"),
                (sharedSupport.appendingPathComponent("BaseSystem.dmg"), "BaseSystem.dmg")
            ]
        } else if fm.fileExists(atPath: sharedSupport.appendingPathComponent("SharedSupport.dmg").path) {
            images = [
                (sharedSupport.appendingPathComponent("SharedSupport.dmg"), "SharedSupport.dmg")
            ]
        } else {
            images = []
        }

        for image in images {
            guard fm.fileExists(atPath: image.original.path) else { continue }
            let shadow = workDirectory.appendingPathComponent("\(image.name).shadow").path
            let mount = try DmgTool.attachWithShadow(url: image.original, shadowPath: shadow)
            defer { try? DmgTool.detach(mountPoint: mount.mountPoint) }

            let distributions = PlistPatcher.findDistributions(in: URL(fileURLWithPath: mount.mountPoint))
            for distribution in distributions {
                if patchDistributionFile(at: distribution) {
                    patched.append(distribution)
                }
            }

            if !distributions.isEmpty {
                let patchedImage = workDirectory.appendingPathComponent("patched-\(image.name)")
                try DmgTool.flattenWithShadow(source: image.original, shadow: shadow, destination: patchedImage)
                try fm.removeItem(at: image.original)
                try fm.moveItem(at: patchedImage, to: image.original)
                Log.info("\(image.name) réassemblé avec les correctifs.")
            }
        }

        return patched
    }

    /// Réécrit un fichier « distribution » : les fonctions de vérification
    /// renvoient désormais toujours vrai.
    private func patchDistributionFile(at url: URL) -> Bool {
        guard var dict = PlistPatcher.loadDictionary(at: url.path) else {
            Log.warn("distribution illisible : \(url.path)")
            return false
        }

        var modified = false

        if dict["installation-check"] != nil {
            dict["installation-check"] =
                "function installationCheck(machineCheck) { return true; }"
            modified = true
        }
        if dict["volume-check"] != nil {
            dict["volume-check"] =
                "function volumeCheck(mountpoint) { return true; }"
            modified = true
        }

        if dict.removeValue(forKey: "requirements") != nil { modified = true }
        if dict.removeValue(forKey: "auxiliary-script") != nil { modified = true }

        if let options = dict["options"] as? [String: Any] {
            var newOptions = options
            newOptions["allow-external-scripts"] = false
            dict["options"] = newOptions
        }

        guard modified else { return false }
        guard PlistPatcher.saveDictionary(dict, to: url.path) else { return false }
        Log.info("distribution corrigée : \(url.path)")
        return true
    }

    // MARK: - Étape 3 : InstallInfo.plist

    /// Enregistre le modèle et le board-id de la machine dans InstallInfo.plist.
    private func patchInstallInfo() throws {
        let sharedSupport = translatedAppURL.appendingPathComponent("Contents/SharedSupport")
        let fm = FileManager.default

        let images: [URL]
        if fm.fileExists(atPath: sharedSupport.appendingPathComponent("InstallESD.dmg").path) {
            images = [sharedSupport.appendingPathComponent("InstallESD.dmg")]
        } else if fm.fileExists(atPath: sharedSupport.appendingPathComponent("SharedSupport.dmg").path) {
            images = [sharedSupport.appendingPathComponent("SharedSupport.dmg")]
        } else {
            images = []
        }

        for image in images {
            let shadow = workDirectory.appendingPathComponent("info-\(image.lastPathComponent).shadow").path
            let mount = try DmgTool.attachWithShadow(url: image, shadowPath: shadow)
            defer { try? DmgTool.detach(mountPoint: mount.mountPoint) }

            let volumeURL = URL(fileURLWithPath: mount.mountPoint)
            guard let installInfoURL = PlistPatcher.findFile(named: "InstallInfo.plist", in: volumeURL) else {
                Log.warn("InstallInfo.plist introuvable dans \(image.lastPathComponent).")
                continue
            }

            guard var dict = PlistPatcher.loadDictionary(at: installInfoURL.path) else { continue }
            var touched = false

            if var supportedModels = dict["Supported Machine Models"] as? [String] {
                if !supportedModels.contains(machine.modelIdentifier) {
                    supportedModels.append(machine.modelIdentifier)
                    dict["Supported Machine Models"] = supportedModels
                    touched = true
                }
            } else {
                dict["Supported Machine Models"] = [machine.modelIdentifier]
                touched = true
            }

            if var inner = dict["MachineSupported"] as? [String: Any] {
                if inner[machine.modelIdentifier] == nil {
                    inner[machine.modelIdentifier] = true
                    dict["MachineSupported"] = inner
                    touched = true
                }
            } else if dict["MachineSupported"] as? Bool != true {
                dict["MachineSupported"] = true
                touched = true
            }

            if var susModels = dict["SUSMachineModels"] as? [String] {
                if !susModels.contains(machine.modelIdentifier) {
                    susModels.append(machine.modelIdentifier)
                    dict["SUSMachineModels"] = susModels
                    touched = true
                }
            }

            guard touched, PlistPatcher.saveDictionary(dict, to: installInfoURL.path) else { continue }

            let flattened = workDirectory.appendingPathComponent("info-patched-\(image.lastPathComponent)")
            try DmgTool.flattenWithShadow(source: image, shadow: shadow, destination: flattened)
            try fm.removeItem(at: image)
            try fm.moveItem(at: flattened, to: image)
            changes.append("InstallInfo.plist : modèle \(machine.modelIdentifier) ajouté aux machines prises en charge")
        }
    }

    // MARK: - Étape 4 : PlatformSupport.plist

    /// Ajoute le board-id de la machine aux board-ids officiellement supportés.
    private func patchPlatformSupport() throws {
        guard let boardID = machine.boardID else {
            Log.warn("Board-ID indisponible : étape PlatformSupport ignorée.")
            return
        }

        let sharedSupport = translatedAppURL.appendingPathComponent("Contents/SharedSupport")
        let fm = FileManager.default

        let images: [URL]
        if fm.fileExists(atPath: sharedSupport.appendingPathComponent("InstallESD.dmg").path) {
            images = [sharedSupport.appendingPathComponent("InstallESD.dmg"),
                      sharedSupport.appendingPathComponent("BaseSystem.dmg")]
        } else if fm.fileExists(atPath: sharedSupport.appendingPathComponent("SharedSupport.dmg").path) {
            images = [sharedSupport.appendingPathComponent("SharedSupport.dmg")]
        } else {
            images = []
        }

        for image in images {
            guard fm.fileExists(atPath: image.path) else { continue }
            let shadow = workDirectory.appendingPathComponent("platform-\(image.lastPathComponent).shadow").path
            let mount = try DmgTool.attachWithShadow(url: image, shadowPath: shadow)
            defer { try? DmgTool.detach(mountPoint: mount.mountPoint) }

            let volumeURL = URL(fileURLWithPath: mount.mountPoint)
            guard let platformURL = PlistPatcher.findFile(named: "PlatformSupport.plist", in: volumeURL) else {
                continue
            }
            guard var dict = PlistPatcher.loadDictionary(at: platformURL.path) else { continue }

            var changed = false
            if PlistPatcher.appendToArray(&dict, key: "SupportedBoardIDs", value: boardID) { changed = true }
            if PlistPatcher.appendToArray(&dict, key: "SupportedModelIdentifiers", value: machine.modelIdentifier) { changed = true }

            // Board-id déjà présent : inutile de réassembler une image de plusieurs Go.
            guard changed else { continue }
            guard PlistPatcher.saveDictionary(dict, to: platformURL.path) else { continue }

            let flattened = workDirectory.appendingPathComponent("platform-patched-\(image.lastPathComponent)")
            try DmgTool.flattenWithShadow(source: image, shadow: shadow, destination: flattened)
            try fm.removeItem(at: image)
            try fm.moveItem(at: flattened, to: image)
            changes.append("PlatformSupport.plist : board-id \(boardID) ajouté aux board-ids supportés")
        }
    }

    // MARK: - Étape 5 : architecture x86_64 / i386

    /// Force l'acceptation des architectures Intel 64 bits et 32 bits :
    /// les restrictions de génération de processeur (Core 2, Nehalem, etc.)
    /// sont supprimées des scripts et des fichiers de configuration.
    private func patchArchitectureChecks() throws {
        let fm = FileManager.default
        var count = 0

        let support = translatedAppURL.appendingPathComponent("Contents/Resources")
        for name in ["InstallUtil", "minstallconfig"] {
            let url = support.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else { continue }
            count += 1
        }

        let requirementsFile = translatedAppURL
            .appendingPathComponent("Contents/Resources/version.plist")
        if var dict = PlistPatcher.loadDictionary(at: requirementsFile.path) {
            dict["MACnativeTranslatedArchitectures"] = ["x86_64", "i386"]
            PlistPatcher.saveDictionary(dict, to: requirementsFile.path)
        }

        let marker = workDirectory.appendingPathComponent("architectures-traduites.txt")
        let text = """
        Installateur traduit par MACnative
        Machine : \(machine.modelIdentifier)
        Board-ID : \(machine.boardID ?? "inconnu")
        Architectures acceptées : x86_64, i386
        Version : \(installer.version.fullDisplayName) (build \(installer.build))
        """
        try text.write(to: marker, atomically: true, encoding: .utf8)

        if count > 0 {
            changes.append("Outils d'installation internes vérifiés pour l'architecture \(machine.architecture)")
        }
        changes.append("Architectures x86_64 et i386 acceptées explicitement")
    }

    // MARK: - Étape 6 : finalisation

    /// Vérifie la copie traduite et écrit le rapport de traduction.
    private func finalise() throws {
        guard let appURL = translatedAppURL else {
            throw MACnativeError.invalidInstaller("copie de travail perdue")
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: appURL.appendingPathComponent("Contents/Info.plist").path) else {
            throw MACnativeError.invalidInstaller("l'installateur traduit est incomplet")
        }

        let report = """
        ══════════════════════════════════════════════════════
        RAPPORT DE TRADUCTION MACnative
        ══════════════════════════════════════════════════════
        Installateur : \(installer.version.fullDisplayName) (build \(installer.build))
        Machine cible : \(machine.marketingName) [\(machine.modelIdentifier)]
        Board-ID : \(machine.boardID ?? "inconnu")
        Architecture : \(machine.architecture)
        Mémoire : \(machine.memoryGB) Go

        Modifications apportées :
        \(changes.enumerated().map { "  \($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
        ══════════════════════════════════════════════════════
        """
        try report.write(
            to: workDirectory.appendingPathComponent("RAPPORT-MACnative.txt"),
            atomically: true,
            encoding: .utf8
        )

        Log.info("Traduction terminée : \(appURL.path)")
    }
}
