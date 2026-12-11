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

        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return Result(exitCode: 127, standardOutput: "", standardError: error.localizedDescription)
        }

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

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
        let command = ([escape(launchPath)] + arguments.map(escape)).joined(separator: " ")
        let script = "do shell script \"\(command)\" with administrator privileges"
        let readable = ([launchPath] + arguments).joined(separator: " ")
        Log.info("$ (admin) \(readable)")
        let result = run("/usr/bin/osascript", ["-e", script])
        guard result.succeeded else {
            throw MACnativeError.commandFailed(context: context, detail: result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result
    }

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
