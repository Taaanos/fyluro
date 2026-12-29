import Foundation
#if canImport(DiskArbitration)
import DiskArbitration
#endif

public struct MountedVolume: Equatable, Sendable {
    public let path: String
    public let hasDCIM: Bool
    public let isRemovable: Bool?

    public init(path: String, hasDCIM: Bool, isRemovable: Bool?) {
        self.path = path
        self.hasDCIM = hasDCIM
        self.isRemovable = isRemovable
    }

    public var heuristicScore: Int {
        var score = 0
        if hasDCIM {
            score += 3
        }
        if isRemovable == true {
            score += 1
        }
        return score
    }
}

public protocol MountedVolumeInspecting {
    func mountedVolumes() -> [MountedVolume]
    func likelyCardVolumes() -> [MountedVolume]
}

public struct MountedVolumeInspector: MountedVolumeInspecting {
    public let volumesRoot: URL
    public let fileManager: FileManager
    private let removableHintProvider: (URL) -> Bool?
    private let diskImageHintProvider: (URL) -> Bool

    public init(
        volumesRoot: URL = URL(fileURLWithPath: "/Volumes", isDirectory: true),
        fileManager: FileManager = .default,
        removableHintProvider: @escaping (URL) -> Bool? = MountedVolumeInspector.defaultRemovableHint(for:),
        diskImageHintProvider: @escaping (URL) -> Bool = MountedVolumeInspector.defaultIsDiskImage(for:)
    ) {
        self.volumesRoot = volumesRoot
        self.fileManager = fileManager
        self.removableHintProvider = removableHintProvider
        self.diskImageHintProvider = diskImageHintProvider
    }

    public func mountedVolumes() -> [MountedVolume] {
        let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .isHiddenKey]
        let volumeURLs: [URL]
        do {
            volumeURLs = try fileManager.contentsOfDirectory(
                at: volumesRoot,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            )
        } catch {
            return []
        }

        var volumes: [MountedVolume] = []
        volumes.reserveCapacity(volumeURLs.count)

        for volumeURL in volumeURLs {
            guard let values = try? volumeURL.resourceValues(forKeys: resourceKeys),
                  values.isDirectory == true,
                  values.isHidden != true,
                  !diskImageHintProvider(volumeURL) else {
                continue
            }

            let standardizedPath = volumeURL.standardizedFileURL.path
            var dcimIsDirectory: ObjCBool = false
            let hasDCIM = fileManager.fileExists(
                atPath: volumeURL.appendingPathComponent("DCIM", isDirectory: true).path,
                isDirectory: &dcimIsDirectory
            ) && dcimIsDirectory.boolValue

            volumes.append(MountedVolume(
                path: standardizedPath,
                hasDCIM: hasDCIM,
                isRemovable: removableHintProvider(volumeURL)
            ))
        }

        return volumes.sorted(by: MountedVolumeInspector.sortVolumes(_:_:))
    }

    public func likelyCardVolumes() -> [MountedVolume] {
        mountedVolumes()
            .filter { $0.hasDCIM || $0.isRemovable == true }
            .sorted(by: MountedVolumeInspector.sortLikelyVolumes(_:_:))
    }

    private static func sortVolumes(_ lhs: MountedVolume, _ rhs: MountedVolume) -> Bool {
        lhs.path < rhs.path
    }

    private static func sortLikelyVolumes(_ lhs: MountedVolume, _ rhs: MountedVolume) -> Bool {
        if lhs.heuristicScore != rhs.heuristicScore {
            return lhs.heuristicScore > rhs.heuristicScore
        }
        return lhs.path < rhs.path
    }

    public static func defaultRemovableHint(for volumeURL: URL) -> Bool? {
        let keys: Set<URLResourceKey> = [.volumeIsRemovableKey]
        guard let values = try? volumeURL.resourceValues(forKeys: keys) else {
            return nil
        }
        return values.volumeIsRemovable
    }

    public static func defaultIsDiskImage(for volumeURL: URL) -> Bool {
        #if canImport(DiskArbitration)
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, volumeURL as CFURL) else {
            return false
        }

        if let description = DADiskCopyDescription(disk) as? [String: Any],
           isDiskImageDescription(description) {
            return true
        }

        if let wholeDisk = DADiskCopyWholeDisk(disk),
           let wholeDescription = DADiskCopyDescription(wholeDisk) as? [String: Any],
           isDiskImageDescription(wholeDescription) {
            return true
        }

        return false
        #else
        return false
        #endif
    }

    public static func isDiskImageDescription(_ description: [String: Any]) -> Bool {
        #if canImport(DiskArbitration)
        if let model = description[kDADiskDescriptionDeviceModelKey as String] as? String,
           model.localizedCaseInsensitiveContains("Disk Image") {
            return true
        }
        if let deviceProtocol = description[kDADiskDescriptionDeviceProtocolKey as String] as? String,
           deviceProtocol.localizedCaseInsensitiveContains("Disk Image") {
            return true
        }
        if let mediaPath = description[kDADiskDescriptionMediaPathKey as String] as? String,
           mediaPath.contains("IOHDIX") || mediaPath.contains("AppleDiskImage") {
            return true
        }
        if let devicePath = description[kDADiskDescriptionDevicePathKey as String] as? String,
           devicePath.contains("IOHDIX") || devicePath.contains("AppleDiskImage") {
            return true
        }
        return false
        #else
        return false
        #endif
    }
}

public struct ReceiptBasedDestinationLocator {
    public let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    public func mostRecentDestinationPath(in mountedVolumes: [MountedVolume]) -> String? {
        var bestMatch: (path: String, modifiedAt: Date)?
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]

        for volume in mountedVolumes {
            let receiptsURL = URL(fileURLWithPath: volume.path, isDirectory: true)
                .appendingPathComponent("_ingest_receipts", isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: receiptsURL.path, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  let values = try? receiptsURL.resourceValues(forKeys: keys),
                  let modifiedAt = values.contentModificationDate else {
                continue
            }

            if let currentMatch = bestMatch {
                if modifiedAt > currentMatch.modifiedAt {
                    bestMatch = (volume.path, modifiedAt)
                }
            } else {
                bestMatch = (volume.path, modifiedAt)
            }
        }

        return bestMatch?.path
    }
}
