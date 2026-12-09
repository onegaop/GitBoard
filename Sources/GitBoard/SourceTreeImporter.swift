import Foundation

/// Parses macOS SourceTree's binary NSKeyedArchiver `browser.plist` directly
/// using only public Foundation APIs.
enum SourceTreeImporter {
    static var defaultPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SourceTree/browser.plist")
    }

    static func importFromDefaultLocation() throws -> BoardConfig {
        try importFrom(url: defaultPlistURL)
    }

    static func importFrom(url: URL) throws -> BoardConfig {
        let data = try Data(contentsOf: url)
        var format = PropertyListSerialization.PropertyListFormat.binary
        let plist = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: &format
        )

        guard
            let rootDict = plist as? [String: Any],
            let objects = rootDict["$objects"] as? [Any],
            let top = rootDict["$top"] as? [String: Any],
            let rootUID = top["root"]
        else {
            throw ImportError.invalidArchive
        }

        let uidRegex = try? NSRegularExpression(pattern: #"\{value\s*=\s*(\d+)\}"#)

        func uidIndex(_ value: Any?) -> Int? {
            guard let value else { return nil }
            let desc = String(describing: value)
            guard desc.contains("CFKeyedArchiverUID"), let regex = uidRegex else { return nil }
            let range = NSRange(desc.startIndex..., in: desc)
            guard let match = regex.firstMatch(in: desc, range: range),
                  let numRange = Range(match.range(at: 1), in: desc)
            else { return nil }
            return Int(desc[numRange])
        }

        func deref(_ value: Any?) -> Any? {
            if let idx = uidIndex(value), idx >= 0, idx < objects.count {
                return objects[idx]
            }
            return value
        }

        func resolveString(_ value: Any?) -> String? {
            guard let raw = deref(value) as? String, raw != "$null" else { return nil }
            return raw
        }

        func resolveArray(_ value: Any?) -> [Any] {
            guard let dict = deref(value) as? [String: Any] else { return [] }
            return (dict["NS.objects"] as? [Any]) ?? []
        }

        var config = BoardConfig()

        func collectRepos(from childrenUID: Any?, into list: inout [RepoEntry]) {
            for item in resolveArray(childrenUID) {
                guard let node = deref(item) as? [String: Any] else { continue }
                let name = resolveString(node["name"]) ?? ""
                if let path = resolveString(node["path"]), !path.isEmpty {
                    let repoName = name.isEmpty ? (path as NSString).lastPathComponent : name
                    list.append(RepoEntry(name: repoName, path: path))
                } else if let nested = node["children"] {
                    collectRepos(from: nested, into: &list)
                }
            }
        }

        for item in resolveArray(rootUID) {
            guard let node = deref(item) as? [String: Any] else { continue }
            let name = resolveString(node["name"]) ?? ""
            let path = resolveString(node["path"])
            let expanded = (node["isExpanded"] as? Bool) ?? true

            if let path, !path.isEmpty {
                let repoName = name.isEmpty ? (path as NSString).lastPathComponent : name
                config.ungroupedRepos.append(RepoEntry(name: repoName, path: path))
            } else {
                var group = RepoGroup(name: name.isEmpty ? "未命名分组" : name, isExpanded: expanded)
                collectRepos(from: node["children"], into: &group.repos)
                if !group.repos.isEmpty || !group.name.isEmpty {
                    config.groups.append(group)
                }
            }
        }

        return config
    }

    enum ImportError: LocalizedError {
        case invalidArchive
        var errorDescription: String? {
            "无法解析 SourceTree 的 browser.plist 归档格式"
        }
    }
}
