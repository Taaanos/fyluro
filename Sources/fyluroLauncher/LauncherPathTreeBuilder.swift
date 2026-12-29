import Foundation
import FyluroCore

final class PathTreeBuilder<FolderSummary, FilePayload> {
    struct FileLeaf {
        let name: String
        let path: String
        let payload: FilePayload
    }

    struct FolderNodeInfo {
        let name: String
        let path: String
        let summary: FolderSummary
    }

    private final class Node {
        let name: String
        let path: String
        var summary: FolderSummary
        var folders: [String: Node] = [:]
        var files: [FileLeaf] = []

        init(name: String, path: String, summary: FolderSummary) {
            self.name = name
            self.path = path
            self.summary = summary
        }

        func insert(
            components: ArraySlice<String>,
            payload: FilePayload,
            initialSummary: () -> FolderSummary,
            accumulate: (inout FolderSummary, FilePayload) -> Void
        ) {
            guard let head = components.first else {
                return
            }

            accumulate(&summary, payload)
            let nextPath = path.isEmpty ? head : "\(path)/\(head)"
            if components.count == 1 {
                files.append(FileLeaf(name: head, path: nextPath, payload: payload))
                return
            }

            let child = folders[head] ?? Node(name: head, path: nextPath, summary: initialSummary())
            folders[head] = child
            child.insert(
                components: components.dropFirst(),
                payload: payload,
                initialSummary: initialSummary,
                accumulate: accumulate
            )
        }

        func flattenChildren<Row>(
            depth: Int,
            fileOrder: (FileLeaf, FileLeaf) -> Bool,
            maxFilesPerFolder: Int?,
            remainingFileBudget: inout Int?,
            makeFolderRow: (FolderNodeInfo, Int) -> Row,
            makeFileRow: (FileLeaf, Int) -> Row,
            makeOverflowRow: ((String, Int, Int) -> Row)?,
            into rows: inout [Row]
        ) {
            let sortedFolderKeys = folders.keys.sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            for key in sortedFolderKeys {
                guard let child = folders[key] else { continue }
                rows.append(makeFolderRow(
                    FolderNodeInfo(name: child.name, path: child.path, summary: child.summary),
                    depth
                ))
                child.flattenChildren(
                    depth: depth + 1,
                    fileOrder: fileOrder,
                    maxFilesPerFolder: maxFilesPerFolder,
                    remainingFileBudget: &remainingFileBudget,
                    makeFolderRow: makeFolderRow,
                    makeFileRow: makeFileRow,
                    makeOverflowRow: makeOverflowRow,
                    into: &rows
                )
            }

            guard !files.isEmpty else {
                return
            }

            let orderedFiles = files.sorted(by: fileOrder)
            let allowedHere: Int
            if let maxFilesPerFolder, let remaining = remainingFileBudget {
                allowedHere = max(0, min(maxFilesPerFolder, remaining))
            } else if let maxFilesPerFolder {
                allowedHere = max(0, maxFilesPerFolder)
            } else if let remaining = remainingFileBudget {
                allowedHere = max(0, remaining)
            } else {
                allowedHere = orderedFiles.count
            }

            let visibleFiles = orderedFiles.prefix(allowedHere)
            remainingFileBudget = remainingFileBudget.map { $0 - visibleFiles.count }

            for file in visibleFiles {
                rows.append(makeFileRow(file, depth))
            }

            let remaining = orderedFiles.count - visibleFiles.count
            if remaining > 0, let makeOverflowRow {
                rows.append(makeOverflowRow(path, depth, remaining))
            }
        }
    }

    private let initialSummary: () -> FolderSummary
    private let accumulate: (inout FolderSummary, FilePayload) -> Void
    private let root: Node

    init(
        initialSummary: @escaping () -> FolderSummary,
        accumulate: @escaping (inout FolderSummary, FilePayload) -> Void
    ) {
        self.initialSummary = initialSummary
        self.accumulate = accumulate
        self.root = Node(name: "", path: "", summary: initialSummary())
    }

    convenience init() where FolderSummary == Void {
        self.init(initialSummary: {}, accumulate: { _, _ in })
    }

    static func relativePathComponents(for path: String, under root: URL) -> [String] {
        let relative = LibraryPathNormalizer.relativePath(of: path, under: root.path)
            ?? LibraryPathNormalizer.standardizedPath(path)
        return relative.split(separator: "/").map(String.init)
    }

    func insert(components: [String], payload: FilePayload) {
        root.insert(
            components: components[...],
            payload: payload,
            initialSummary: initialSummary,
            accumulate: accumulate
        )
    }

    func flatten<Row>(
        fileOrder: (FileLeaf, FileLeaf) -> Bool = {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        },
        maxFilesPerFolder: Int? = nil,
        maxTotalFiles: Int? = nil,
        makeFolderRow: (FolderNodeInfo, Int) -> Row,
        makeFileRow: (FileLeaf, Int) -> Row,
        makeOverflowRow: ((String, Int, Int) -> Row)? = nil
    ) -> [Row] {
        var rows: [Row] = []
        var remainingBudget = maxTotalFiles
        root.flattenChildren(
            depth: 0,
            fileOrder: fileOrder,
            maxFilesPerFolder: maxFilesPerFolder,
            remainingFileBudget: &remainingBudget,
            makeFolderRow: makeFolderRow,
            makeFileRow: makeFileRow,
            makeOverflowRow: makeOverflowRow,
            into: &rows
        )
        return rows
    }
}
