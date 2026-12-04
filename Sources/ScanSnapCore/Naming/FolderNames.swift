// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation

/// The names a new document's name is modeled on: the files with the
/// output's extension in the destination and, where the destination lies
/// under a folder named by a date alone, in the same place under up to five
/// neighboring dated folders.
public struct FolderNames: Sendable {
    /// Newest first: by the date of their dated folder, then by when the
    /// file was last changed.
    public var names: [FolderName]
    /// The year of the destination's dated folder.
    public var folderYear: Int?
    /// The folders read, the destination first.
    public var folders: [URL]

    public init(names: [FolderName], folderYear: Int? = nil, folders: [URL] = []) {
        self.names = names
        self.folderYear = folderYear
        self.folders = folders
    }

    /// A folder name that is a date alone (`2026`, `2026-11`, `2026-11-03`),
    /// as a number that orders such names, with its year and its shape.
    static func dated(_ name: String) -> (key: Int, year: Int, shape: Int)? {
        guard let match = name.wholeMatch(of: /(\d{4})(?:-(\d{2})(?:-(\d{2}))?)?/), let year = Int(match.1),
              (1900...2100).contains(year) else { return nil }
        let month = match.2.flatMap { Int($0) } ?? 0, day = match.3.flatMap { Int($0) } ?? 0
        if match.2 != nil, !(1...12).contains(month) { return nil }
        if match.3 != nil, !(1...31).contains(day) { return nil }
        return (year * 10_000 + month * 100 + day, year, name.count)
    }

    public static func read(_ directory: URL, extension ext: String, neighbors: Int = 5,
                            fileManager: FileManager = .default) -> FolderNames {
        let directory = directory.standardizedFileURL
        // The nearest folder at or above the destination named by a date.
        var dated: (url: URL, key: Int, year: Int, shape: Int)?
        var relative: [String] = []
        var cursor = directory
        while cursor.path != "/" {
            if let found = Self.dated(cursor.lastPathComponent) {
                dated = (cursor, found.key, found.year, found.shape)
                break
            }
            relative.insert(cursor.lastPathComponent, at: 0)
            cursor = cursor.deletingLastPathComponent()
        }
        var folders: [(url: URL, year: Int?)] = [(directory, dated?.year)]
        if let dated {
            let parent = dated.url.deletingLastPathComponent()
            let siblings = ((try? fileManager.contentsOfDirectory(atPath: parent.path)) ?? []).compactMap { name -> (String, Int, Int)? in
                guard name != dated.url.lastPathComponent, let found = Self.dated(name), found.shape == dated.shape else { return nil }
                return (name, found.key, found.year)
            }
            let nearest = siblings.sorted { (abs($0.1 - dated.key), -$0.1) < (abs($1.1 - dated.key), -$1.1) }.prefix(neighbors)
            for (name, _, year) in nearest.sorted(by: { $0.1 > $1.1 }) {
                let url = relative.reduce(parent.appending(path: name)) { $0.appending(path: $1) }
                var isDirectory: ObjCBool = false
                if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    folders.append((url, year))
                }
            }
        }
        var names: [(name: FolderName, order: Int, changed: Date)] = []
        for (order, folder) in folders.enumerated() {
            let files = (try? fileManager.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: [.contentModificationDateKey],
                                                               options: [.skipsHiddenFiles])) ?? []
            for file in files where file.pathExtension.lowercased() == ext.lowercased() {
                let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                names.append((FolderName(file.deletingPathExtension().lastPathComponent, folderYear: folder.year), order, changed))
            }
        }
        // The destination's own names first, then the neighbors newest first.
        names.sort { ($0.order, $1.changed, $0.name.stem) < ($1.order, $0.changed, $1.name.stem) }
        return FolderNames(names: names.map(\.name), folderYear: dated?.year, folders: folders.map(\.url))
    }
}
