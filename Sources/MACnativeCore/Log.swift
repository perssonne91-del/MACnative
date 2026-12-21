import Foundation

/// Journalisation simple : console + fichier dans ~/Library/Logs/MACnative.log
public final class Log {
    static let shared = Log()

    private(set) var lines: [String] = []
    private let queue = DispatchQueue(label: "fr.macnative.log")

    static var logFileURL: URL {
        let fallbackDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Logs", isDirectory: true)
        guard let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else {
            try? FileManager.default.createDirectory(at: fallbackDirectory, withIntermediateDirectories: true)
            return fallbackDirectory.appendingPathComponent("MACnative.log")
        }
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        return logs.appendingPathComponent("MACnative.log")
    }

    public static func info(_ message: String)    { shared.append("INFO", message) }
    public static func warn(_ message: String)    { shared.append("AVERT", message) }
    public static func error(_ message: String)   { shared.append("ERREUR", message) }

    private func append(_ level: String, _ message: String) {
        queue.async { [weak self] in
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let line = "[\(formatter.string(from: Date()))] [\(level)] \(message)"
            self?.lines.append(line)
            print(line)
            if let data = (line + "\n").data(using: .utf8) {
                if let handle = FileHandle(forWritingAtPath: Log.logFileURL.path) {
                    handle.seekToEndOfFile()
                    handle.write(data)
                    try? handle.close()
                } else {
                    try? data.write(to: Log.logFileURL)
                }
            }
        }
    }
}

/// Erreurs métier de MACnative.
public enum MACnativeError: LocalizedError {
    case commandFailed(context: String, detail: String)
    case invalidInstaller(String)
    case unsupportedVersion(String)
    case machineDetectionFailed(String)
    case noTargetVolume
    case unsafeTarget(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let context, let detail):
            return "Échec : \(context)\n\(detail)"
        case .invalidInstaller(let detail):
            return "Installateur macOS non reconnu : \(detail)"
        case .unsupportedVersion(let detail):
            return "Version de macOS non prise en charge : \(detail)"
        case .machineDetectionFailed(let detail):
            return "Impossible d'analyser la machine : \(detail)"
        case .noTargetVolume:
            return "Aucune destination sélectionnée (disque USB ou fichier image)."
        case .unsafeTarget(let detail):
            return "Destination refusée par sécurité : \(detail)"
        case .cancelled:
            return "Opération annulée."
        }
    }
}
