import Foundation

// Folder identity, never the display name, determines whether records alias.
// Existing local paths use device/inode so case and symlink aliases match while
// genuinely separate case-sensitive folders and remote hosts remain separate.
enum ProjectCatalog {
    static func key(_ project: MemoryProject) -> String {
        guard project.host.isLocal, !project.roots.isEmpty else { return project.id }
        let roots = project.roots.map { root -> String in
            let url = URL(fileURLWithPath: root).standardizedFileURL
            if project.host.isLocal {
                let resolved = url.resolvingSymlinksInPath()
                if let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path),
                   let device = attributes[.systemNumber] as? NSNumber, let inode = attributes[.systemFileNumber] as? NSNumber {
                    return "file:\(device):\(inode)"
                }
                return "path:" + resolved.path
            }
            return "remote:" + url.path
        }
        return project.host.id + ":" + roots.map { "\($0.utf8.count):\($0)" }.joined()
    }
    // Persist locations rather than inode numbers: deleted folders must stay
    // removed even after the filesystem removes or recreates the directory.
    static func removalKey(_ project: MemoryProject) -> String {
        guard project.host.isLocal, !project.roots.isEmpty else { return project.id }
        let roots = project.roots.map { root -> String in
            let url = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
            var probe = url
            while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" { probe.deleteLastPathComponent() }
            let sensitive = (try? probe.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? true
            return sensitive ? url.path : url.path.lowercased()
        }
        return project.host.id + ":location:" + roots.map { "\($0.utf8.count):\($0)" }.joined()
    }
    static func unique(_ records: [MemoryProject]) -> [MemoryProject] {
        var order: [String] = [], groups: [String: [MemoryProject]] = [:]
        for record in records {
            let key = key(record)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(record)
        }
        return order.compactMap { key in
            guard let group = groups[key], let first = group.first else { return nil }
            let folderName = first.root.map { URL(fileURLWithPath: $0).lastPathComponent }
            var canonical = group.sorted { lhs, rhs in
                let leftMatches = lhs.name == folderName, rightMatches = rhs.name == folderName
                if leftMatches != rightMatches { return leftMatches }
                return lhs.projectID < rhs.projectID
            }[0]
            canonical.aliasProjectIDs = Array(Set(group.flatMap(\.recordIDs))).filter { $0 != canonical.projectID }.sorted()
            canonical.updatedAt = group.compactMap(\.updatedAt).max()
            if group.contains(where: \.archived) { canonical.metadata["yasinjr.archived"] = "true" }
            return canonical
        }
    }
    static func folderForTrash(_ project: MemoryProject, projects: [MemoryProject], protected: [URL]) throws -> URL {
        guard project.host.isLocal, project.roots.count == 1, let root = project.root else {
            throw MemoryError("Folder cleanup is available for projects with one local folder.")
        }
        let folder = URL(fileURLWithPath: root).standardizedFileURL
        let resolved = folder.resolvingSymlinksInPath()
        guard folder.path == resolved.path, (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw MemoryError("Folder cleanup requires an existing folder with a direct path.")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let systemFolders: [FileManager.SearchPathDirectory] = [.desktopDirectory, .documentDirectory, .downloadsDirectory, .libraryDirectory, .applicationDirectory, .moviesDirectory, .musicDirectory, .picturesDirectory, .sharedPublicDirectory]
        let standardFolders = systemFolders.flatMap { FileManager.default.urls(for: $0, in: .userDomainMask) }
        func contains(_ parent: URL, _ child: URL) -> Bool {
            let parent = parent.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
            let child = child.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
            return child == parent || child.hasPrefix(parent == "/" ? "/" : parent + "/")
        }
        guard folder.path != home.path, contains(home, folder),
              !(standardFolders + protected).contains(where: { contains(folder, $0) }),
              !protected.contains(where: { contains($0, folder) }) else {
            throw MemoryError("This folder is a protected location or contains YasinJr. Manage it in Finder.")
        }
        let key = key(project)
        guard !projects.contains(where: { other in
            other.host.isLocal && Self.key(other) != key && other.roots.contains {
                let otherFolder = URL(fileURLWithPath: $0)
                return contains(folder, otherFolder)
            }
        }) else { throw MemoryError("This folder also contains another Codex project.") }
        return folder
    }
    static func visible(_ records: [MemoryProject], deletedKeys: [String]) -> [MemoryProject] {
        let deleted = Set(deletedKeys)
        return unique(records).filter { !deleted.contains(removalKey($0)) }
    }
}

struct WorkspacePage {
    static let size = 10
    let index: Int
    let count: Int
    let range: Range<Int>

    init(count itemCount: Int, index requestedIndex: Int) {
        count = max(1, (itemCount + Self.size - 1) / Self.size)
        index = min(max(0, requestedIndex), count - 1)
        let start = index * Self.size
        range = start..<min(itemCount, start + Self.size)
    }

    static func index(containing itemIndex: Int) -> Int { itemIndex / size }
}
