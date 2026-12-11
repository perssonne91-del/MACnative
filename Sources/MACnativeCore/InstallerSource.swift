import Foundation

/// Version de macOS avec son nom commercial.
struct MacOSVersion: CustomStringConvertible, Comparable {
    let major: Int
    let minor: Int
    let patch: Int

    var description: String {
        minor >= 0 ? "\(major).\(minor)" : "\(major)"
    }

    var marketingName: String {
        switch (major, minor) {
        case (10, 13): return "High Sierra"
        case (10, 14): return "Mojave"
        case (10, 15): return "Catalina"
        case (11, _): return "Big Sur"
        case (12, _): return "Monterey"
        case (13, _): return "Ventura"
        case (14, _): return "Sonoma"
        case (15, _): return "Sequoia"
        case (26, _): return "Tahoe"
        default: return "macOS \(description)"
        }
    }

    var fullDisplayName: String { "macOS \(marketingName) \(description)" }

    /// Ère d'installateur : avant Big Sur, l'installateur repose sur InstallESD.dmg ;
    /// à partir de Big Sur, il repose sur SharedSupport.dmg + InstallAssistant.pkg.
    var isLegacyESDEra: Bool { major < 11 }

    /// Big Sur (11) et plus récents.
    var isModernEra: Bool { !isLegacyESDEra }

    static func < (lhs: MacOSVersion, rhs: MacOSVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    static func parse(_ string: String) -> MacOSVersion? {
        let parts = string.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        let major = parts[0]
        let minor = parts.count > 1 ? parts[1] : -1
        let patch = parts.count > 2 ? parts[2] : 0
        return MacOSVersion(major: major, minor: minor, patch: patch)
    }
}

/// Installateur macOS fourni par l'utilisateur (.app, .dmg, .pkg).
struct InstallerSource {

    enum Kind: String, CustomStringConvertible {
        case appBundle = "Application Install macOS (.app)"
        case diskImage = "Image disque (.dmg / .iso)"
        case installAssistantPkg = "Paquet Apple InstallAssistant.pkg"

        var description: String { rawValue }
    }

    enum Era {
        /// 10.13 – 10.15 : Install macOS.app + SharedSupport/InstallESD.dmg + BaseSystem.dmg
        case legacyESD(esdURL: URL, baseSystemURL: URL)
        /// 11+ : Install macOS.app + SharedSupport/SharedSupport.dmg (contient distribution + InstallAssistant.pkg)
        case modern(sharedSupportURL: URL)
        /// Source brute non encore ouverte (pkg, dmg à monter plus tard).
        case raw
    }

    let kind: Kind
    let url: URL
    let version: MacOSVersion
    let build: String
    let bundleName: String

    /// Ère réelle (déterminée après ouverture éventuelle de l'image/paquet).
    var era: Era { resolveEra() }

    static func inspect(at path: String) throws -> InstallerSource {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw MACnativeError.invalidInstaller("chemin inexistant : \(path)")
        }

        let url = URL(fileURLWithPath: path)

        if isDirectory.boolValue {
            guard path.hasSuffix(".app"),
                  fileManager.fileExists(atPath: url.appendingPathComponent("Contents").path)
            else {
                throw MACnativeError.invalidInstaller("dossier non reconnu comme installateur : \(path)")
            }
            return try inspectAppBundle(url)
        }

        let ext = url.pathExtension.lowercased()
        if ext == "pkg" {
            return try inspectInstallAssistantPkg(url)
        }
        if ext == "dmg" || ext == "iso" || ext == "img" {
            return try inspectDiskImage(url)
        }

        throw MACnativeError.invalidInstaller("extension non prise en charge : .\(ext)")
    }

    // MARK: - .app

    private static func inspectAppBundle(_ url: URL) throws -> InstallerSource {
        let fm = FileManager.default
        let infoPlistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let info = PlistPatcher.loadDictionary(at: infoPlistURL.path) else {
            throw MACnativeError.invalidInstaller("Contents/Info.plist illisible dans \(url.path)")
        }

        let shortVersion = (info["CFBundleShortVersionString"] as? String) ?? "0"
        let build = (info["CFBundleVersion"] as? String) ?? "inconnu"
        let name = (info["CFBundleName"] as? String) ?? url.deletingPathExtension().lastPathComponent

        guard let version = MacOSVersion.parse(shortVersion) else {
            throw MACnativeError.invalidInstaller("version illisible dans Info.plist (\(shortVersion))")
        }

        let hasESD = fm.fileExists(atPath: url.appendingPathComponent("Contents/SharedSupport/InstallESD.dmg").path)
        let hasShared = fm.fileExists(atPath: url.appendingPathComponent("Contents/SharedSupport/SharedSupport.dmg").path)
        guard hasESD || hasShared else {
            throw MACnativeError.invalidInstaller(
                "Contents/SharedSupport/InstallESD.dmg ou SharedSupport.dmg absent — " +
                "l'application fournie n'est pas un installateur macOS complet."
            )
        }

        return InstallerSource(
            kind: .appBundle,
            url: url,
            version: version,
            build: build,
            bundleName: name
        )
    }

    // MARK: - .pkg (InstallAssistant)

    private static func inspectInstallAssistantPkg(_ url: URL) throws -> InstallerSource {
        // La version est déduite du nom du fichier si possible : InstallAssistant-12.7.4.pkg etc.
        let baseName = url.deletingPathExtension().lastPathComponent
        let candidate = baseName.split(separator: "-").last.map(String.init) ?? baseName
        let version = MacOSVersion.parse(candidate)
            ?? MacOSVersion(major: 12, minor: -1, patch: 0)

        Log.warn("InstallAssistant.pkg détecté : la version réelle sera confirmée à l'ouverture (\(version.description) supposée).")
        return InstallerSource(
            kind: .installAssistantPkg,
            url: url,
            version: version,
            build: "inconnu",
            bundleName: baseName
        )
    }

    // MARK: - .dmg / .iso

    private static func inspectDiskImage(_ url: URL) throws -> InstallerSource {
        let mount = try DmgTool.attachReadOnly(url: url)
        defer { try? DmgTool.detach(mountPoint: mount.mountPoint) }

        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(atPath: mount.mountPoint)) ?? []

        if let app = contents.first(where: { $0.hasSuffix(".app") }) {
            // On copie l'application hors de l'image montée pour qu'elle survive au démontage.
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("MACnative-inspect-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let stagedApp = staging.appendingPathComponent(app)
            try fm.copyItem(at: URL(fileURLWithPath: mount.mountPoint).appendingPathComponent(app), to: stagedApp)
            return try inspectAppBundle(stagedApp)
        }

        // Image ESD brute : InstallESD.dmg / BaseSystem.dmg à la racine.
        let hasESD = contents.contains("InstallESD.dmg") || contents.contains("BaseSystem.dmg")
        if hasESD {
            let versionGuess = guessVersion(from: url.deletingPathExtension().lastPathComponent)
                ?? MacOSVersion(major: 10, minor: 15, patch: 7)
            return InstallerSource(
                kind: .diskImage,
                url: url,
                version: versionGuess,
                build: "inconnu",
                bundleName: url.deletingPathExtension().lastPathComponent
            )
        }

        throw MACnativeError.invalidInstaller(
            "aucun « Install macOS *.app » ni InstallESD.dmg trouvé dans \(url.path)"
        )
    }

    private static func guessVersion(from name: String) -> MacOSVersion? {
        let regex = try? NSRegularExpression(pattern: "(\\d{1,2}(?:\\.\\d{1,2}){1,2})")
        let range = NSRange(name.startIndex..., in: name)
        guard let regex = regex,
              let match = regex.firstMatch(in: name, range: range),
              let swiftRange = Range(match.range(at: 1), in: name)
        else { return nil }
        return MacOSVersion.parse(String(name[swiftRange]))
    }

    // MARK: - Ère

    private func resolveEra() -> Era {
        let fm = FileManager.default
        switch kind {
        case .appBundle:
            let esd = url.appendingPathComponent("Contents/SharedSupport/InstallESD.dmg")
            let baseSystem = url.appendingPathComponent("Contents/SharedSupport/BaseSystem.dmg")
            let shared = url.appendingPathComponent("Contents/SharedSupport/SharedSupport.dmg")
            if fm.fileExists(atPath: esd.path) {
                return .legacyESD(esdURL: esd, baseSystemURL: baseSystem)
            }
            if fm.fileExists(atPath: shared.path) {
                return .modern(sharedSupportURL: shared)
            }
            return .raw
        default:
            return .raw
        }
    }
}
