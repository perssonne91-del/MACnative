import Foundation

/// Outil de bas niveau pour exécuter des commandes système (diskutil, hdiutil, asr, bless...).
enum Shell {

    struct Result {
        let exitCode: Int32
        let standardOutput: String
        let standardError: String

        var succeeded: Bool { exitCode == 0 }
        var combinedOutput: String { standardOutput + "\n" + standardError }
    }

    @discardableResult
    static func run(_ launchPath: String, _ arguments: [String]) -> Result {
        guard FileManager.default.isExecutableFile(atPath: launchPath) else {
            Log.error("Commande introuvable : \(launchPath)")
            return Result(exitCode: 127, standardOutput: "", standardError: "commande introuvable : \(launchPath)")
        }

        // stdout/stderr sont redirigés vers des fichiers temporaires plutôt que des
        // pipes : si le processus remplit le tampon d'un pipe que nous ne lisons pas
        // encore, il se bloque — et nous avec lui en attendant sa sortie.
        let fm = FileManager.default
        let stdoutURL = fm.temporaryDirectory.appendingPathComponent("MACnative-shell-\(UUID().uuidString).out")
        let stderrURL = fm.temporaryDirectory.appendingPathComponent("MACnative-shell-\(UUID().uuidString).err")
        fm.createFile(atPath: stdoutURL.path, contents: nil)
        fm.createFile(atPath: stderrURL.path, contents: nil)
        defer {
            try? fm.removeItem(at: stdoutURL)
            try? fm.removeItem(at: stderrURL)
        }

        guard let stdoutHandle = try? FileHandle(forWritingTo: stdoutURL),
              let stderrHandle = try? FileHandle(forWritingTo: stderrURL) else {
            return Result(exitCode: 127, standardOutput: "", standardError: "fichiers temporaires de redirection indisponibles")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle

        do {
            try process.run()
        } catch {
            try? stdoutHandle.close()
            try? stderrHandle.close()
            return Result(exitCode: 127, standardOutput: "", standardError: error.localizedDescription)
        }

        process.waitUntilExit()
        try? stdoutHandle.close()
        try? stderrHandle.close()

        let stdoutData = fm.contents(atPath: stdoutURL.path) ?? Data()
        let stderrData = fm.contents(atPath: stderrURL.path) ?? Data()

        return Result(
            exitCode: process.terminationStatus,
            standardOutput: String(data: stdoutData, encoding: .utf8) ?? "",
            standardError: String(data: stderrData, encoding: .utf8) ?? ""
        )
    }

    /// Exécute une commande et lève une erreur MACnative si elle échoue.
    static func runOrThrow(_ launchPath: String, _ arguments: [String], _ context: String) throws -> Result {
        Log.info("$ \(launchPath) \(arguments.joined(separator: " "))")
        let result = run(launchPath, arguments)
        guard result.succeeded else {
            throw MACnativeError.commandFailed(context: context, detail: result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result
    }

    /// Exécute une commande avec les droits administrateur (invite macOS).
    /// Indispensable pour diskutil, asr et bless.
    @discardableResult
    static func runWithPrivileges(_ launchPath: String, _ arguments: [String], context: String) throws -> Result {
        // Chaque argument est cité pour le shell AVANT l'échappement AppleScript :
        // sans cela, un chemin contenant des espaces (ex. "/Volumes/Install macOS")
        // est coupé en plusieurs arguments, et les métacaractères sont interprétés.
        let shellCommand = ([launchPath] + arguments).map(shellQuote).joined(separator: " ")
        let script = "do shell script \"\(escape(shellCommand))\" with administrator privileges"
        let readable = ([launchPath] + arguments).joined(separator: " ")
        Log.info("$ (admin) \(readable)")
        let result = run("/usr/bin/osascript", ["-e", script])
        guard result.succeeded else {
            throw MACnativeError.commandFailed(context: context, detail: result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result
    }

    /// Cite une valeur pour le shell (quotes simples, quote interne échappée).
    static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    /// Échappement pour une chaîne littérale AppleScript.
    static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func which(_ tool: String) -> String? {
        let knownPaths = [
            "/usr/bin/\(tool)",
            "/usr/sbin/\(tool)",
            "/bin/\(tool)",
            "/sbin/\(tool)"
        ]
        for path in knownPaths where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }
}
