import Foundation
import FyluroCore

struct LauncherPathPreviewTreeRow: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case folder
        case file(symbolName: String, badge: String?)
    }

    let id: String
    let name: String
    let depth: Int
    let kind: Kind
}

enum LauncherPathPreviewTreeBuilder {
    static let previewRoot = URL(fileURLWithPath: "/__fyluro_preview__", isDirectory: true)
    static let previewCameraLabel = "sony-a7iv"

    static let previewDate: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar.date(from: DateComponents(year: 2026, month: 3, day: 14, hour: 12))
            ?? Date(timeIntervalSince1970: 1_773_547_200)
    }()

    static func buildSampleRelativePaths(for template: FolderTemplate) -> [String] {
        let planner = DestinationPathPlanner(pathScheme: ImportPathScheme(template: template))
        let plan = planner.plan(
            destRoot: previewRoot,
            sessionID: "preview",
            files: makeSampleFiles()
        )
        let rootPath = previewRoot.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return plan.files.map { planned in
            let normalized = URL(fileURLWithPath: planned.finalPath).standardizedFileURL.path
            if normalized.hasPrefix(prefix) {
                return String(normalized.dropFirst(prefix.count))
            }
            return normalized
        }
    }

    static func buildTreeRows(for template: FolderTemplate) -> [LauncherPathPreviewTreeRow] {
        let sampleFiles = makeSampleFiles()
        let planner = DestinationPathPlanner(pathScheme: ImportPathScheme(template: template))
        let plan = planner.plan(
            destRoot: previewRoot,
            sessionID: "preview",
            files: sampleFiles
        )
        let rootPath = previewRoot.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        let rootNode = TreeNode(name: "", path: "")
        for planned in plan.files {
            let normalized = URL(fileURLWithPath: planned.finalPath).standardizedFileURL.path
            let relative = normalized.hasPrefix(prefix)
                ? String(normalized.dropFirst(prefix.count))
                : normalized
            let components = relative.split(separator: "/").map(String.init)
            guard !components.isEmpty else {
                continue
            }

            let meta = sampleDisplayMetadata(for: planned.candidate)
            rootNode.insert(
                components: components,
                fileSymbol: meta.symbolName,
                fileBadge: meta.badge
            )
        }

        var rows: [LauncherPathPreviewTreeRow] = []
        rootNode.flattenChildren(depth: 0, into: &rows)
        return rows
    }

    private static func makeSampleFiles() -> [DestinationPathPlanner.SourceFile] {
        let rawPhoto = MediaCandidate(
            absolutePath: "/preview/DCIM/DSC01234.ARW",
            relativePath: "DCIM/DSC01234.ARW",
            mediaType: .photo,
            sizeBytes: 25_000_000,
            mtime: previewDate,
            photoMetadata: PhotoMetadata(
                captureDateTime: previewDate,
                captureDateSource: .dateTimeOriginal,
                cameraMake: "Sony",
                cameraModel: "ILCE-7M4",
                cameraSerial: nil
            )
        )

        let jpegPhoto = MediaCandidate(
            absolutePath: "/preview/DCIM/DSC01235.JPG",
            relativePath: "DCIM/DSC01235.JPG",
            mediaType: .photo,
            sizeBytes: 8_000_000,
            mtime: previewDate,
            photoMetadata: PhotoMetadata(
                captureDateTime: previewDate,
                captureDateSource: .dateTimeOriginal,
                cameraMake: "Sony",
                cameraModel: "ILCE-7M4",
                cameraSerial: nil
            )
        )

        let videoMetadata = VideoMetadata(
            captureDateTime: previewDate,
            captureDateSource: .creationTime,
            usedFallback: false,
            cameraMake: "Sony",
            cameraModel: "ILCE-7M4",
            cameraSerial: nil
        )
        let video = MediaCandidate(
            absolutePath: "/preview/PRIVATE/C0001.MP4",
            relativePath: "PRIVATE/C0001.MP4",
            mediaType: .video,
            sizeBytes: 120_000_000,
            mtime: previewDate,
            videoMetadata: videoMetadata
        )
        let videoSidecar = MediaCandidate(
            absolutePath: "/preview/PRIVATE/C0001M01.XML",
            relativePath: "PRIVATE/C0001M01.XML",
            mediaType: .video,
            sizeBytes: 4_096,
            mtime: previewDate,
            videoMetadata: videoMetadata
        )

        let audio = MediaCandidate(
            absolutePath: "/preview/AUDIO/REC001.WAV",
            relativePath: "AUDIO/REC001.WAV",
            mediaType: .audio,
            sizeBytes: 18_000_000,
            mtime: previewDate,
            audioMetadata: AudioMetadata(
                captureDateTime: previewDate,
                captureDateSource: .creationTime,
                usedFallback: false
            )
        )

        let undatedPhoto = MediaCandidate(
            absolutePath: "/preview/DCIM/SCAN0001.JPG",
            relativePath: "DCIM/SCAN0001.JPG",
            mediaType: .photo,
            sizeBytes: 4_500_000,
            mtime: previewDate,
            photoMetadata: PhotoMetadata(
                captureDateTime: nil,
                captureDateSource: .missing,
                cameraMake: "Sony",
                cameraModel: "ILCE-7M4",
                cameraSerial: nil
            )
        )

        return [
            DestinationPathPlanner.SourceFile(
                candidate: rawPhoto,
                cameraLabel: previewCameraLabel,
                photoCompressionBucketOverride: .raw
            ),
            DestinationPathPlanner.SourceFile(
                candidate: jpegPhoto,
                cameraLabel: previewCameraLabel,
                photoCompressionBucketOverride: .nonRaw
            ),
            DestinationPathPlanner.SourceFile(
                candidate: video,
                cameraLabel: previewCameraLabel
            ),
            DestinationPathPlanner.SourceFile(
                candidate: videoSidecar,
                cameraLabel: previewCameraLabel
            ),
            DestinationPathPlanner.SourceFile(
                candidate: audio,
                cameraLabel: CameraLabeler.audioLabel
            ),
            DestinationPathPlanner.SourceFile(
                candidate: undatedPhoto,
                cameraLabel: previewCameraLabel,
                photoCompressionBucketOverride: .nonRaw
            ),
        ]
    }

    private static func sampleDisplayMetadata(for candidate: MediaCandidate) -> (symbolName: String, badge: String?) {
        let filename = (candidate.relativePath as NSString).lastPathComponent.uppercased()
        switch candidate.mediaType {
        case .photo:
            if filename.hasSuffix(".ARW") {
                return ("photo", "RAW")
            }
            if candidate.photoMetadata?.captureDateTime == nil {
                return ("photo", "Undated")
            }
            return ("photo", "JPEG")
        case .video:
            if filename.hasSuffix(".XML") {
                return ("doc", "Sidecar")
            }
            return ("video", "Video")
        case .audio:
            return ("waveform", "Audio")
        }
    }

    private final class TreeNode {
        let name: String
        let path: String
        var folders: [String: TreeNode] = [:]
        var files: [(name: String, path: String, symbolName: String, badge: String?)] = []

        init(name: String, path: String) {
            self.name = name
            self.path = path
        }

        func insert(components: [String], fileSymbol: String, fileBadge: String?) {
            guard let head = components.first else {
                return
            }
            let nextPath = path.isEmpty ? head : "\(path)/\(head)"
            if components.count == 1 {
                files.append((name: head, path: nextPath, symbolName: fileSymbol, badge: fileBadge))
                return
            }

            let folderNode = folders[head] ?? TreeNode(name: head, path: nextPath)
            folders[head] = folderNode
            folderNode.insert(
                components: Array(components.dropFirst()),
                fileSymbol: fileSymbol,
                fileBadge: fileBadge
            )
        }

        func flattenChildren(depth: Int, into rows: inout [LauncherPathPreviewTreeRow]) {
            let sortedFolderKeys = folders.keys.sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            for key in sortedFolderKeys {
                guard let child = folders[key] else { continue }
                rows.append(LauncherPathPreviewTreeRow(
                    id: "dir:\(child.path)",
                    name: child.name,
                    depth: depth,
                    kind: .folder
                ))
                child.flattenChildren(depth: depth + 1, into: &rows)
            }

            let sortedFiles = files.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            for file in sortedFiles {
                rows.append(LauncherPathPreviewTreeRow(
                    id: "file:\(file.path)",
                    name: file.name,
                    depth: depth,
                    kind: .file(symbolName: file.symbolName, badge: file.badge)
                ))
            }
        }
    }
}
