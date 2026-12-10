import Darwin
import Foundation

struct FileIdentity {
    let parent: String
    let parentID: String
    let objectID: String

    init?(_ path: String) {
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent().resolvingSymlinksInPath().path
        var dir = stat(), item = stat()
        guard stat(folder, &dir) == 0, lstat(path, &item) == 0 else { return nil }
        parent = folder
        parentID = "\(dir.st_dev):\(dir.st_ino)"
        objectID = "\(item.st_dev):\(item.st_ino)"
    }
    var token: String { parentID + "/" + objectID }
}

final class CleanupReview {
    let directory: URL
    let system: Bool
    let token = UUID().uuidString
    struct Item {
        let path: String
        let id: FileIdentity?
        let selectable: Bool
        let system: Bool
        let group: String
        let family: String
        let bytes: Int?
        var leftover: Bool { group == "App leftovers" }
        var payload: [String: Any] {
            ["path": path, "selectable": selectable, "system": system, "group": group, "family": family,
             "leftover": leftover, "bytes": bytes as Any? ?? NSNull()]
        }
    }
    private(set) var items: [Item] = []
    init(system: Bool) throws {
        self.system = system
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("Burrow-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        for name in ["items", "outcomes"] { try Data().write(to: directory.appendingPathComponent(name)) }
    }
    deinit { try? FileManager.default.removeItem(at: directory) }

    private func fields(_ name: String, width: Int) throws -> [[String]] {
        let url = directory.appendingPathComponent(name)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 32 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        let data = try Data(contentsOf: url)
        if data.isEmpty { return [] }
        let parts = Array(data.dropLast()).split(separator: 0, omittingEmptySubsequences: false)
        guard data.last == 0, parts.count % width == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return stride(from: 0, to: parts.count, by: width).map { offset in
            parts[offset..<offset + width].map { String(decoding: $0, as: UTF8.self) }
        }
    }
    func load() throws {
        var inventory: [String: Item] = [:]
        for row in try fields("items", width: 6) where row[0].hasPrefix("/") {
            let identity = FileIdentity(row[0])
            let item = Item(path: row[0], id: identity, selectable: identity != nil && ["1", "2"].contains(row[5]),
                            system: row[5] == "2" || row[3] == "System", group: row[3], family: row[4], bytes: row[2] == "true" ? Int(row[1]).map { $0 * 1024 } : nil)
            if let existing = inventory[item.path], existing.leftover || (existing.selectable && !item.leftover) { continue }
            inventory[item.path] = item
        }
        // A leftover directory is reviewed as a single Trash item. Other
        // categories must not offer to permanently clean a part of it.
        let leftoverPaths = Set(inventory.values.filter(\.leftover).map(\.path))
        let visible = inventory.values.filter { item in
            var parent = (item.path as NSString).deletingLastPathComponent
            while parent.count > 1 {
                if leftoverPaths.contains(parent) { return false }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return true
        }
        // A folder move also affects its descendants. Offer the more precise
        // candidates where the engine lists both, leaving the parent for review.
        let sorted = visible.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        let paths = Set(sorted.map(\.path))
        var containing = Set<String>()
        for item in sorted {
            var parent = (item.path as NSString).deletingLastPathComponent
            while parent.count > 1 {
                if paths.contains(parent) { containing.insert(parent) }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        items = sorted.map { item in
            guard containing.contains(item.path) else { return item }
            return Item(path: item.path, id: item.id, selectable: false, system: item.system, group: item.group, family: item.family, bytes: item.bytes)
        }
    }
    func selection(_ indices: [Int]) throws -> [Item] {
        guard !indices.isEmpty, Set(indices).count == indices.count,
              indices.allSatisfy({items.indices.contains($0) && items[$0].selectable}) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return indices.map { items[$0] }
    }
    func writeSelection(_ selected: [Item]) throws {
        let denial = directory.appendingPathComponent("denied")
        if FileManager.default.fileExists(atPath: denial.path) { try FileManager.default.removeItem(at: denial) }
        var data = Data()
        for item in selected {
            guard let id = item.id else { throw CocoaError(.fileNoSuchFile) }
            for field in [item.path, id.parent, id.parentID, id.objectID, item.leftover ? "trash" : "clean"] {
                data.append(contentsOf: field.utf8)
                data.append(0)
            }
        }
        try data.write(to: directory.appendingPathComponent("selection"), options: .atomic)
    }
    func outcomes(_ selected: [Item]) throws -> [[String: String]] {
        var recorded: [String: String] = [:]
        for row in try fields("outcomes", width: 3) { recorded[row[0]] = row[1] }
        return selected.map { item in
            let current = FileIdentity(item.path)
            let reason = current == nil ? "missing" : current?.token == item.id?.token ? "retained" : "changed"
            return ["path": item.path, "status": recorded[item.path] ?? reason]
        }
    }
}
