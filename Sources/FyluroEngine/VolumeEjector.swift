import Foundation
import FyluroCore
#if canImport(DiskArbitration)
import DiskArbitration
#endif

public enum VolumeEjectOutcome: Equatable, Sendable {
    case ejected
    case failed(reason: String)
}

public protocol VolumeEjecting: Sendable {
    func inspectVolume(for url: URL) -> SourceVolumeDescriptor?
    func ejectVolume(at volumeURL: URL) -> VolumeEjectOutcome
}

/// Inspects volume safety metadata and performs non-forced unmount/eject via Disk Arbitration.
/// Never passes `kDADiskUnmountOptionForce` and fails closed on missing or unsafe metadata (I-1).
public struct SystemVolumeEjector: VolumeEjecting {
    private static let defaultTimeoutSeconds: TimeInterval = 30.0

    private static let volumeResourceKeys: Set<URLResourceKey> = [
        .volumeURLKey,
        .volumeNameKey,
        .volumeIsEjectableKey,
        .volumeIsRemovableKey,
        .volumeIsInternalKey,
        .volumeIsRootFileSystemKey,
        .volumeIsLocalKey,
    ]

    public init() {}

    public func inspectVolume(for url: URL) -> SourceVolumeDescriptor? {
        let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
        guard let inputValues = try? resolvedURL.resourceValues(forKeys: Self.volumeResourceKeys),
              let rawVolumeURL = inputValues.volume else {
            return nil
        }

        let volumeURL = rawVolumeURL.resolvingSymlinksInPath().standardizedFileURL
        // Query the mount root directly so subfolder URLs reflect authoritative volume flags.
        let volumeValues = (try? volumeURL.resourceValues(forKeys: Self.volumeResourceKeys)) ?? inputValues

        let volumePath = volumeURL.path
        let rawName = (volumeValues.volumeName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let volumeName = rawName.isEmpty ? volumeURL.lastPathComponent : rawName

        // Fail closed when macOS omits a safety property.
        let isRootFileSystem = volumeValues.volumeIsRootFileSystem ?? true
        let isLocal = volumeValues.volumeIsLocal ?? false
        let isEjectable = volumeValues.volumeIsEjectable ?? false
        let isRemovable = volumeValues.volumeIsRemovable ?? false
        var daReportedInternal: Bool?
        var wholeDiskIdentifier: String?
        var rootWholeDiskIdentifier: String?

        #if canImport(DiskArbitration)
        if let daInfo = Self.diskArbitrationMetadata(for: volumeURL) {
            daReportedInternal = daInfo.reportedInternal
            wholeDiskIdentifier = daInfo.wholeDiskIdentifier
        }
        if let rootInfo = Self.diskArbitrationMetadata(for: URL(fileURLWithPath: "/", isDirectory: true)) {
            rootWholeDiskIdentifier = rootInfo.wholeDiskIdentifier
        }
        #endif

        let physicalDeviceIdentifiers = Self.resolvePhysicalDeviceIDs(
            for: volumeURL,
            wholeDiskIdentifier: wholeDiskIdentifier
        )
        let rootPhysicalDeviceIdentifiers = Self.resolvePhysicalDeviceIDs(
            for: URL(fileURLWithPath: "/", isDirectory: true),
            wholeDiskIdentifier: rootWholeDiskIdentifier
        )

        let isInternal = Self.resolveIsInternal(
            resourceIsInternal: volumeValues.volumeIsInternal,
            daReportedInternal: daReportedInternal,
            isRootFileSystem: isRootFileSystem,
            isLocal: isLocal,
            isEjectable: isEjectable,
            isRemovable: isRemovable,
            wholeDiskIdentifier: wholeDiskIdentifier,
            rootWholeDiskIdentifier: rootWholeDiskIdentifier,
            physicalDeviceIdentifiers: physicalDeviceIdentifiers,
            rootPhysicalDeviceIdentifiers: rootPhysicalDeviceIdentifiers
        )

        return SourceVolumeDescriptor(
            volumePath: volumePath,
            volumeName: volumeName.isEmpty ? volumePath : volumeName,
            isEjectable: isEjectable,
            isRemovable: isRemovable,
            isInternal: isInternal,
            isRootFileSystem: isRootFileSystem,
            isLocal: isLocal,
            wholeDiskIdentifier: wholeDiskIdentifier,
            physicalDeviceIdentifiers: physicalDeviceIdentifiers
        )
    }

    private static let mediumDetector = IOKitDestinationMediumDetector()

    private static func resolvePhysicalDeviceIDs(for volumeURL: URL, wholeDiskIdentifier: String?) -> Set<UInt64> {
        let ids = mediumDetector.physicalStorageDeviceIDs(for: volumeURL)
        if !ids.isEmpty {
            return ids
        }
        if let wholeDisk = wholeDiskIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !wholeDisk.isEmpty {
            return mediumDetector.physicalStorageDeviceIDs(forBSDDeviceName: wholeDisk)
        }
        return []
    }

    public static func resolveIsInternal(
        resourceIsInternal: Bool?,
        daReportedInternal: Bool?,
        isRootFileSystem: Bool,
        isLocal: Bool,
        isEjectable: Bool,
        isRemovable: Bool,
        wholeDiskIdentifier: String?,
        rootWholeDiskIdentifier: String?,
        physicalDeviceIdentifiers: Set<UInt64> = [],
        rootPhysicalDeviceIdentifiers: Set<UInt64> = []
    ) -> Bool {
        if resourceIsInternal == true || daReportedInternal == true {
            return true
        }
        if isRootFileSystem {
            return true
        }
        if !physicalDeviceIdentifiers.isEmpty,
           !rootPhysicalDeviceIdentifiers.isEmpty,
           !physicalDeviceIdentifiers.isDisjoint(with: rootPhysicalDeviceIdentifiers) {
            return true
        }
        if let wholeDisk = wholeDiskIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           let rootWholeDisk = rootWholeDiskIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !wholeDisk.isEmpty,
           !rootWholeDisk.isEmpty,
           wholeDisk.lowercased() == rootWholeDisk.lowercased() {
            return true
        }
        if resourceIsInternal == false || daReportedInternal == false {
            return false
        }
        // macOS omits bus locality on disk images and some external card readers.
        // Only treat omitted metadata as external when all three removable/local flags are explicitly true.
        if isLocal && isEjectable && isRemovable {
            return false
        }
        return true
    }

    public func ejectVolume(at volumeURL: URL) -> VolumeEjectOutcome {
        let resolvedVolumeURL = volumeURL.resolvingSymlinksInPath().standardizedFileURL
        guard let descriptor = inspectVolume(for: resolvedVolumeURL) else {
            return .failed(reason: "Could not inspect the volume before ejecting.")
        }
        if let refusalReason = Self.unsafeVolumeRefusalReason(for: descriptor) {
            return .failed(reason: refusalReason)
        }

        #if canImport(DiskArbitration)
        let mountURL = URL(fileURLWithPath: descriptor.volumePath, isDirectory: true)
        guard let session = DASessionCreate(kCFAllocatorDefault) else {
            return .failed(reason: "Could not create a Disk Arbitration session.")
        }
        guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, mountURL as CFURL) else {
            return .failed(reason: "Could not locate the mounted disk for \(descriptor.volumeName).")
        }

        let targetPhysicalDeviceIDs = descriptor.physicalDeviceIdentifiers
        let wholeDisk = DADiskCopyWholeDisk(disk)
        let queue = DispatchQueue(label: "com.fyluro.volume-ejector", qos: .userInitiated)
        DASessionSetDispatchQueue(session, queue)
        defer {
            DASessionSetDispatchQueue(session, nil)
        }

        let unmountResult = Self.performUnmount(disk: disk, timeout: Self.defaultTimeoutSeconds)
        switch unmountResult {
        case .failed(let reason):
            return .failed(reason: reason)
        case .ejected:
            break
        }

        if let wholeDisk,
           Self.shouldEjectWholeDisk(
               wholeDisk,
               excludingMountedPath: descriptor.volumePath,
               targetPhysicalDeviceIDs: targetPhysicalDeviceIDs
           ) {
            let ejectResult = Self.performEject(wholeDisk: wholeDisk, timeout: Self.defaultTimeoutSeconds)
            if case .failed(let reason) = ejectResult {
                if Self.isVolumeStillMounted(at: descriptor.volumePath) {
                    return .failed(reason: reason)
                }
                // Target volume is cleanly unmounted even though whole-disk eject was declined.
                return .ejected
            }
        }

        return .ejected
        #else
        return .failed(reason: "Volume ejection is not supported on this platform.")
        #endif
    }

    public static func unsafeVolumeRefusalReason(for descriptor: SourceVolumeDescriptor) -> String? {
        if descriptor.isRootFileSystem || descriptor.volumePath == "/" {
            return "Refused to eject the root filesystem."
        }
        if descriptor.isInternal {
            return "Refused to eject an internal volume."
        }
        if !descriptor.isLocal {
            return "Refused to eject a non-local volume."
        }
        if !(descriptor.isEjectable || descriptor.isRemovable) {
            return "Refused to eject a volume that is not ejectable or removable."
        }
        return nil
    }

    public static func formatDissenterReason(status: Int32, statusString: String?) -> String {
        let trimmedDetail = statusString?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let detailSuffix = trimmedDetail.isEmpty ? "" : " (\(trimmedDetail))"

        #if canImport(DiskArbitration)
        if status == kDAReturnBusy {
            return "The volume is in use by another app or Finder\(detailSuffix)."
        }
        if status == kDAReturnNotPermitted || status == kDAReturnNotPrivileged {
            return "macOS denied permission to eject this volume\(detailSuffix)."
        }
        if status == kDAReturnUnsupported {
            return "This volume does not support ejecting\(detailSuffix)."
        }
        if status == kDAReturnNotFound || status == kDAReturnNotMounted {
            return "The volume is no longer mounted\(detailSuffix)."
        }
        #endif

        if !trimmedDetail.isEmpty {
            return "Could not eject the volume: \(trimmedDetail)."
        }
        return "Could not eject the volume (error \(status))."
    }

    #if canImport(DiskArbitration)
    private struct DAMetadata {
        let reportedInternal: Bool?
        let wholeDiskIdentifier: String?
    }

    private static func diskArbitrationMetadata(for volumeURL: URL) -> DAMetadata? {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, volumeURL as CFURL) else {
            return nil
        }

        var reportedInternal: Bool?
        if let description = DADiskCopyDescription(disk) as? [String: Any],
           let diskInternal = description[kDADiskDescriptionDeviceInternalKey as String] as? Bool {
            reportedInternal = diskInternal
        }

        var wholeDiskIdentifier: String?
        if let wholeDisk = DADiskCopyWholeDisk(disk) {
            if let wholeDescription = DADiskCopyDescription(wholeDisk) as? [String: Any],
               let wholeInternal = wholeDescription[kDADiskDescriptionDeviceInternalKey as String] as? Bool {
                if wholeInternal || reportedInternal == nil {
                    reportedInternal = wholeInternal
                }
            }
            if let bsdName = DADiskGetBSDName(wholeDisk) {
                wholeDiskIdentifier = String(cString: bsdName)
            }
        }

        return DAMetadata(reportedInternal: reportedInternal, wholeDiskIdentifier: wholeDiskIdentifier)
    }

    static func canEjectWholeDisk(
        isMediaEjectable: Bool,
        isDeviceInternal: Bool?,
        targetWholeDiskID: String?,
        targetPhysicalDeviceIDs: Set<UInt64>,
        otherMountedVolumes: [(wholeDiskID: String?, physicalDeviceIDs: Set<UInt64>)]
    ) -> Bool {
        guard isMediaEjectable,
              isDeviceInternal != true,
              let normalizedTargetWholeID = targetWholeDiskID?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
              !normalizedTargetWholeID.isEmpty else {
            return false
        }

        for other in otherMountedVolumes {
            if !targetPhysicalDeviceIDs.isEmpty,
               !other.physicalDeviceIDs.isEmpty,
               !targetPhysicalDeviceIDs.isDisjoint(with: other.physicalDeviceIDs) {
                return false
            }
            if let otherWhole = other.wholeDiskID?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
               !otherWhole.isEmpty,
               otherWhole == normalizedTargetWholeID {
                return false
            }
        }

        return true
    }

    private static func shouldEjectWholeDisk(
        _ wholeDisk: DADisk,
        excludingMountedPath excludedPath: String,
        targetPhysicalDeviceIDs: Set<UInt64>
    ) -> Bool {
        let description = DADiskCopyDescription(wholeDisk) as? [String: Any]
        let isMediaEjectable = (description?[kDADiskDescriptionMediaEjectableKey as String] as? Bool) == true
        let isDeviceInternal = description?[kDADiskDescriptionDeviceInternalKey as String] as? Bool
        let targetWholeID = DADiskGetBSDName(wholeDisk).map { String(cString: $0) }
        let resolvedTargetPhysicalIDs: Set<UInt64>
        if !targetPhysicalDeviceIDs.isEmpty {
            resolvedTargetPhysicalIDs = targetPhysicalDeviceIDs
        } else if let targetWholeID {
            resolvedTargetPhysicalIDs = mediumDetector.physicalStorageDeviceIDs(forBSDDeviceName: targetWholeID)
        } else {
            resolvedTargetPhysicalIDs = []
        }

        let excludedKey = LibraryPathNormalizer.caseInsensitiveLookupKey(excludedPath)
        let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil,
            options: []
        ) ?? []

        var otherMountedVolumes: [(wholeDiskID: String?, physicalDeviceIDs: Set<UInt64>)] = []
        for volumeURL in mounted {
            let resolvedPath = volumeURL.resolvingSymlinksInPath().standardizedFileURL.path
            let volumeKey = LibraryPathNormalizer.caseInsensitiveLookupKey(resolvedPath)
            if volumeKey == excludedKey {
                continue
            }
            let otherMeta = diskArbitrationMetadata(for: volumeURL)
            let otherPhysicalIDs = resolvePhysicalDeviceIDs(
                for: volumeURL,
                wholeDiskIdentifier: otherMeta?.wholeDiskIdentifier
            )
            otherMountedVolumes.append((
                wholeDiskID: otherMeta?.wholeDiskIdentifier,
                physicalDeviceIDs: otherPhysicalIDs
            ))
        }

        return canEjectWholeDisk(
            isMediaEjectable: isMediaEjectable,
            isDeviceInternal: isDeviceInternal,
            targetWholeDiskID: targetWholeID,
            targetPhysicalDeviceIDs: resolvedTargetPhysicalIDs,
            otherMountedVolumes: otherMountedVolumes
        )
    }

    private static func isVolumeStillMounted(at volumePath: String) -> Bool {
        let key = LibraryPathNormalizer.caseInsensitiveLookupKey(volumePath)
        let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil,
            options: [.skipHiddenVolumes]
        ) ?? []
        return mounted.contains { url in
            LibraryPathNormalizer.caseInsensitiveLookupKey(url.resolvingSymlinksInPath().standardizedFileURL.path) == key
        }
    }

    // Holds completion state with an NSLock so a late Disk Arbitration callback after timeout never frees dangling memory.
    private final class CallbackBox: @unchecked Sendable {
        let semaphore = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var storedOutcome: VolumeEjectOutcome?

        func complete(_ outcome: VolumeEjectOutcome) {
            lock.lock()
            let shouldSignal = (storedOutcome == nil)
            if shouldSignal {
                storedOutcome = outcome
            }
            lock.unlock()
            if shouldSignal {
                semaphore.signal()
            }
        }

        func outcome() -> VolumeEjectOutcome? {
            lock.lock()
            defer { lock.unlock() }
            return storedOutcome
        }
    }

    private static func makeDissenterOutcome(from dissenter: DADissenter?) -> VolumeEjectOutcome {
        guard let dissenter else {
            return .ejected
        }
        let status = DADissenterGetStatus(dissenter)
        let statusString = DADissenterGetStatusString(dissenter) as String?
        return .failed(reason: formatDissenterReason(status: status, statusString: statusString))
    }

    private static func performUnmount(disk: DADisk, timeout: TimeInterval) -> VolumeEjectOutcome {
        let box = CallbackBox()
        let context = Unmanaged.passRetained(box).toOpaque()
        // Never pass kDADiskUnmountOptionForce.
        DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionDefault), { _, dissenter, rawContext in
            guard let rawContext else {
                return
            }
            let callbackBox = Unmanaged<CallbackBox>.fromOpaque(rawContext).takeRetainedValue()
            callbackBox.complete(SystemVolumeEjector.makeDissenterOutcome(from: dissenter))
        }, context)

        let waitResult = box.semaphore.wait(timeout: .now() + timeout)
        guard waitResult == .success, let outcome = box.outcome() else {
            return .failed(reason: "Timed out waiting for the volume to unmount.")
        }
        return outcome
    }

    private static func performEject(wholeDisk: DADisk, timeout: TimeInterval) -> VolumeEjectOutcome {
        let box = CallbackBox()
        let context = Unmanaged.passRetained(box).toOpaque()
        DADiskEject(wholeDisk, DADiskEjectOptions(kDADiskEjectOptionDefault), { _, dissenter, rawContext in
            guard let rawContext else {
                return
            }
            let callbackBox = Unmanaged<CallbackBox>.fromOpaque(rawContext).takeRetainedValue()
            if let dissenter {
                let status = DADissenterGetStatus(dissenter)
                if status == kDAReturnUnsupported || status == kDAReturnNotFound {
                    callbackBox.complete(.ejected)
                    return
                }
            }
            callbackBox.complete(SystemVolumeEjector.makeDissenterOutcome(from: dissenter))
        }, context)

        let waitResult = box.semaphore.wait(timeout: .now() + timeout)
        guard waitResult == .success, let outcome = box.outcome() else {
            return .failed(reason: "Timed out waiting for the disk to eject.")
        }
        return outcome
    }
    #endif
}
