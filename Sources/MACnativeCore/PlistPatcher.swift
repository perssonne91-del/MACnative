import Foundation

/// Lectures / écritures de fichiers plist (XML) : Info.plist, InstallInfo.plist,
/// PlatformSupport.plist, distribution, etc.
enum PlistPatcher {

    static func loadDictionary(at path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard let plist = try? PropertyListSerialization.propertyList(
            from: data, options: [], format: &format
        ) else { return nil }
        return plist as? [String: Any]
    }

    @discardableResult
    static func saveDictionary(_ dict: [String: Any], to path: String) -> Bool {
        do {
            let data = try PropertyListSerialization.data(
                fromPropertyList: dict, format: .xml, options: 0
            )
            try data.write(to: URL(fileURLWithPath: path))
            return true
        } catch {
            Log.error("Écriture plist impossible (\(path)) : \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Helpers génériques

    /// Ajoute une valeur à un tableau plist identifié par `key`, sans doublon.
    /// Renvoie `true` si le dictionnaire a réellement été modifié.
    @discardableResult
    static func appendToArray(_ dict: inout [String: Any], key: String, value: Any) -> Bool {
        if var array = dict[key] as? [Any] {
            guard !array.contains(where: { String(describing: $0) == String(describing: value) }) else {
                return false
            }
            array.append(value)
            dict[key] = array
            return true
        }
        dict[key] = [value]
        return true
    }

    /// Ajoute une entrée dans un dictionnaire imbriqué identifié par `key`.
    static func setInNestedDictionary(_ dict: inout [String: Any], key: String, innerKey: String, value: Any) {
        if var inner = dict[key] as? [String: Any] {
            inner[innerKey] = value
            dict[key] = inner
        } else {
            dict[key] = [innerKey: value]
        }
    }

    /// Recherche récursive d'un fichier par nom dans une arborescence (profondeur limitée).
    static func findFile(named name: String, in directory: URL, maxDepth: Int = 6) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsPackageDescendants]
        ) else { return nil }

        for case let fileURL as URL in enumerator {
            let depth = (fileURL.pathComponents.count - directory.pathComponents.count)
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            if fileURL.lastPathComponent == name {
                return fileURL
            }
        }
        return nil
    }

    /// Recherche récursive de tous les fichiers « distribution » (scripts d'installation).
    static func findDistributions(in directory: URL, maxDepth: Int = 6) -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsPackageDescendants]
        ) else { return results }

        for case let fileURL as URL in enumerator {
            let depth = (fileURL.pathComponents.count - directory.pathComponents.count)
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            if fileURL.lastPathComponent == "distribution" {
                results.append(fileURL)
            }
        }
        return results
    }
}
