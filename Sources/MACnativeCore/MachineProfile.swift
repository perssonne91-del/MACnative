import Foundation

/// Profil complet de la machine hôte : modèle, board-id, architecture, RAM, GPU.
/// C'est à partir de ce profil que MACnative « traduit » l'installateur.
public struct MachineProfile {

    public enum CPUArchitecture: String, CustomStringConvertible {
        case x86_64
        case i386
        case arm64

        public var description: String {
            switch self {
            case .x86_64: return "Intel 64 bits (x86_64)"
            case .i386: return "Intel 32 bits (i386)"
            case .arm64: return "Apple Silicon (arm64)"
            }
        }
    }

    public enum IntelFamily: String, CustomStringConvertible {
        case core2Duo = "Core 2 Duo"
        case core2Quad = "Core 2 Quad"
        case nehalem = "Nehalem (Core i3/i5/i7 1ʳᵉ gén.)"
        case westmere = "Westmere (Core i3/i5/i7 2010)"
        case sandyBridge = "Sandy Bridge (Core i3/i5/i7 2011-2012)"
        case ivyBridge = "Ivy Bridge (Core i3/i5/i7 2012-2013)"
        case haswell = "Haswell (Core i3/i5/i7 2013-2014)"
        case broadwell = "Broadwell (Core i3/i5/i7 2014-2015)"
        case skylake = "Skylake (Core i3/i5/i7 2015-2016)"
        case kabyLake = "Kaby Lake (Core i3/i5/i7 2017)"
        case coffeeLake = "Coffee Lake (Core i3/i5/i7 2018-2019)"
        case modern = "Intel récent"
        case appleSilicon = "Apple Silicon"
        case unknown = "Inconnu"

        public var description: String { rawValue }
    }

    public let modelIdentifier: String
    public let marketingName: String
    public let boardID: String?
    public let architecture: CPUArchitecture
    public let cpuBrandString: String
    public let intelFamily: IntelFamily
    public let memoryBytes: UInt64
    public let gpuNames: [String]
    public let macOSVersion: String

    /// Vrai s'il s'agit d'un Mac Intel ancien (pré-2018 approximativement),
    /// c'est-à-dire la cible principale de MACnative.
    public var isLegacyIntel: Bool {
        architecture == .x86_64 || architecture == .i386
    }

    public var memoryGB: Int { Int(memoryBytes / (1024 * 1024 * 1024)) }

    // MARK: - Détection

    public static func detect() throws -> MachineProfile {
        guard let model = shellString("/usr/sbin/sysctl", ["-n", "hw.model"])?
            .trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty
        else {
            throw MACnativeError.machineDetectionFailed("sysctl hw.model a échoué (cet outil doit tourner sur macOS).")
        }

        let cpu = shellString("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"])?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "CPU inconnu"

        let archRaw = shellString("/usr/sbin/sysctl", ["-n", "hw.optional.x86_64"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cpuArchRaw = shellString("/usr/sbin/sysctl", ["-n", "hw.cputype"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let architecture: CPUArchitecture
        if archRaw == "1" {
            architecture = .x86_64
        } else if cpuArchRaw == "7" {
            architecture = .i386
        } else {
            architecture = .arm64
        }

        let memory = UInt64(shellString("/usr/sbin/sysctl", ["-n", "hw.memsize"])?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0") ?? 0

        let board = detectBoardID()
        let gpus = detectGPUs()
        let osVersion = shellString("/usr/bin/sw_vers", ["-productVersion"])?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "inconnue"

        return MachineProfile(
            modelIdentifier: model,
            marketingName: Self.marketingName(for: model),
            boardID: board,
            architecture: architecture,
            cpuBrandString: cpu,
            intelFamily: Self.classifyCPU(cpu),
            memoryBytes: memory,
            gpuNames: gpus,
            macOSVersion: osVersion
        )
    }

    private static func shellString(_ path: String, _ args: [String]) -> String? {
        Shell.run(path, args).standardOutput
    }

    private static func detectBoardID() -> String? {
        let raw = Shell.run("/usr/sbin/ioreg", ["-p", "IODeviceTree", "-d", "2", "-k", "board-id"]).combinedOutput
        // On exploite le groupe de capture : une recherche sans groupe pourrait
        // retourner la littérale « board-id » elle-même au lieu de sa valeur.
        guard let regex = try? NSRegularExpression(pattern: #"board-id"\s*=\s*<"([A-Za-z0-9-]+)">"#),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let range = Range(match.range(at: 1), in: raw)
        else { return nil }
        return String(raw[range])
    }

    private static func detectGPUs() -> [String] {
        let result = Shell.run("/usr/sbin/system_profiler", ["SPDisplaysDataType", "-json"])
        guard let data = result.standardOutput.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let displays = json["SPDisplaysDataType"] as? [[String: Any]]
        else { return [] }

        var names: [String] = []
        func collect(_ items: [[String: Any]]) {
            for item in items {
                if let model = item["sppci_model"] as? String {
                    names.append(model)
                } else if let gpu = item["spdisplays_gpu-model"] as? String {
                    names.append(gpu)
                }
                if let children = item["_items"] as? [[String: Any]] {
                    collect(children)
                }
            }
        }
        collect(displays)
        return Array(NSOrderedSet(array: names)) as? [String] ?? names
    }

    private static func classifyCPU(_ brand: String) -> IntelFamily {
        let lower = brand.lowercased()
        if lower.contains("core 2") { return .core2Duo }
        if lower.contains("apple m") || lower.contains("apple silicon") { return .appleSilicon }
        if lower.contains("i3") || lower.contains("i5") || lower.contains("i7") || lower.contains("i9") {
            if lower.contains("@") {
                let clock = lower.split(separator: "@").last?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                if clock.contains("ghz") {
                    let value = Double(clock.replacingOccurrences(of: "ghz", with: "").trimmingCharacters(in: .whitespaces)) ?? 0
                    if value >= 2.0 && value < 2.5 { return .sandyBridge }
                }
            }
            return .modern
        }
        return .unknown
    }

    /// Noms commerciaux des Mac Intel les plus courants.
    static func marketingName(for identifier: String) -> String {
        let table: [String: String] = [
            "MacBook5,1": "MacBook Aluminium (fin 2008)",
            "MacBook5,2": "MacBook (début 2009)",
            "MacBook6,1": "MacBook (fin 2009)",
            "MacBook7,1": "MacBook (mi 2010)",
            "MacBookPro4,1": "MacBook Pro (début 2008)",
            "MacBookPro5,1": "MacBook Pro 15\" (fin 2008)",
            "MacBookPro5,3": "MacBook Pro 15\" (mi 2009)",
            "MacBookPro5,5": "MacBook Pro 13\" (mi 2009)",
            "MacBookPro6,1": "MacBook Pro 17\" (début 2010)",
            "MacBookPro6,2": "MacBook Pro 15\" (mi 2010)",
            "MacBookPro7,1": "MacBook Pro 13\" (mi 2010)",
            "MacBookPro8,1": "MacBook Pro 13\" (début 2011)",
            "MacBookPro8,2": "MacBook Pro 15\" (début 2011)",
            "MacBookPro8,3": "MacBook Pro 17\" (début 2011)",
            "MacBookPro9,1": "MacBook Pro 15\" (mi 2012)",
            "MacBookPro9,2": "MacBook Pro 13\" (mi 2012)",
            "MacBookPro10,1": "MacBook Pro Retina 15\" (mi 2012)",
            "MacBookPro10,2": "MacBook Pro Retina 13\" (fin 2012)",
            "MacBookPro11,1": "MacBook Pro Retina 13\" (fin 2013)",
            "MacBookPro11,2": "MacBook Pro Retina 15\" (fin 2013)",
            "MacBookPro11,3": "MacBook Pro Retina 15\" (mi 2014)",
            "MacBookPro11,4": "MacBook Pro Retina 15\" (mi 2014)",
            "MacBookPro11,5": "MacBook Pro Retina 15\" (mi 2015)",
            "MacBookPro12,1": "MacBook Pro Retina 13\" (début 2015)",
            "MacBookAir3,1": "MacBook Air 11\" (fin 2010)",
            "MacBookAir3,2": "MacBook Air 13\" (fin 2010)",
            "MacBookAir4,1": "MacBook Air 11\" (mi 2011)",
            "MacBookAir4,2": "MacBook Air 13\" (mi 2011)",
            "MacBookAir5,1": "MacBook Air 11\" (mi 2012)",
            "MacBookAir5,2": "MacBook Air 13\" (mi 2012)",
            "MacBookAir6,1": "MacBook Air 11\" (début 2014)",
            "MacBookAir6,2": "MacBook Air 13\" (début 2014)",
            "MacBookAir7,1": "MacBook Air 11\" (début 2015)",
            "MacBookAir7,2": "MacBook Air 13\" (début 2015)",
            "iMac9,1": "iMac 20\"/24\" (début 2009)",
            "iMac10,1": "iMac 21,5\"/27\" (fin 2009)",
            "iMac11,1": "iMac 21,5\" (fin 2009)",
            "iMac11,2": "iMac 21,5\" (mi 2010)",
            "iMac11,3": "iMac 27\" (mi 2010)",
            "iMac12,1": "iMac 21,5\" (mi 2011)",
            "iMac12,2": "iMac 27\" (mi 2011)",
            "iMac13,1": "iMac 21,5\" (fin 2012)",
            "iMac13,2": "iMac 27\" (fin 2012)",
            "iMac14,1": "iMac 21,5\" (fin 2013)",
            "iMac14,2": "iMac 27\" (fin 2013)",
            "iMac15,1": "iMac Retina 5K 27\" (fin 2014)",
            "iMac16,1": "iMac 21,5\" (fin 2015)",
            "iMac16,2": "iMac 4K 21,5\" (fin 2015)",
            "iMac17,1": "iMac Retina 5K 27\" (fin 2015)",
            "MacPro3,1": "Mac Pro (début 2008)",
            "MacPro4,1": "Mac Pro (2009)",
            "MacPro5,1": "Mac Pro (2010-2012 « tour »)",
            "Macmini4,1": "Mac mini (mi 2010)",
            "Macmini5,1": "Mac mini (mi 2011)",
            "Macmini5,2": "Mac mini (mi 2011)",
            "Macmini6,1": "Mac mini (fin 2012)",
            "Macmini6,2": "Mac mini Server (fin 2012)",
            "Macmini7,1": "Mac mini (fin 2014)",
            "Xserve2,1": "Xserve (début 2009)",
            "Xserve3,1": "Xserve (fin 2009)"
        ]
        return table[identifier] ?? "Mac \(identifier)"
    }

    /// Résumé lisible affiché dans l'interface.
    public var summary: String {
        var lines: [String] = []
        lines.append("Modèle : \(marketingName) — \(modelIdentifier)")
        if let board = boardID { lines.append("Board-ID : \(board)") }
        lines.append("Processeur : \(cpuBrandString) — \(architecture.description)")
        lines.append("Mémoire : \(memoryGB) Go")
        if !gpuNames.isEmpty { lines.append("Graphique : \(gpuNames.joined(separator: " + "))") }
        lines.append("macOS actuel : \(macOSVersion)")
        return lines.joined(separator: "\n")
    }
}
