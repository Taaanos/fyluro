import Darwin
import Foundation
import IOKit

public enum DestinationMediumType: String, Equatable, Sendable {
    case rotationalHDD = "rotational_hdd"
    case solidState = "solid_state"
    case unknown = "unknown"
}

public enum PhysicalDiskRelation: String, Equatable, Sendable {
    case samePhysicalDisk = "same_physical_disk"
    case separatePhysicalDisks = "separate_physical_disks"
}

public protocol DestinationMediumDetecting: Sendable {
    func detectMediumType(at destinationURL: URL) -> DestinationMediumType
    func physicalDiskRelation(sourceURL: URL, destinationURL: URL) -> PhysicalDiskRelation
}

public extension DestinationMediumDetecting {
    func physicalDiskRelation(sourceURL: URL, destinationURL: URL) -> PhysicalDiskRelation {
        .samePhysicalDisk
    }
}

public struct IOKitDestinationMediumDetector: DestinationMediumDetecting {
    private static let deviceCharacteristicsKey = "Device Characteristics"
    private static let mediumTypeKey = "Medium Type"
    private static let rotationalValue = "Rotational"
    private static let solidStateValue = "Solid State"
    private static let rotationRateKey = "Rotation Rate"
    private static let maxAncestorVisits = 64

    public init() {}

    public func detectMediumType(at destinationURL: URL) -> DestinationMediumType {
        guard let existingPath = deepestExistingPath(for: destinationURL),
              let bsdName = bsdDeviceName(forExistingPath: existingPath)
        else {
            return .unknown
        }

        return detectMediumType(forBSDDeviceName: bsdName)
    }

    public func physicalDiskRelation(sourceURL: URL, destinationURL: URL) -> PhysicalDiskRelation {
        guard let sourceExistingPath = deepestExistingPath(for: sourceURL),
              let destExistingPath = deepestExistingPath(for: destinationURL)
        else {
            return .samePhysicalDisk
        }

        var sourceStat = stat()
        var destStat = stat()
        guard stat(sourceExistingPath, &sourceStat) == 0,
              stat(destExistingPath, &destStat) == 0
        else {
            return .samePhysicalDisk
        }

        if sourceStat.st_dev == destStat.st_dev {
            return .samePhysicalDisk
        }

        let sourceMountFrom = mountFromName(forExistingPath: sourceExistingPath)
        let destMountFrom = mountFromName(forExistingPath: destExistingPath)

        let sourceDeviceIDs: Set<UInt64>
        if let sourceBSD = bsdDeviceName(fromMountFrom: sourceMountFrom) {
            sourceDeviceIDs = physicalStorageDeviceIDs(forBSDDeviceName: sourceBSD)
        } else {
            sourceDeviceIDs = []
        }

        let destDeviceIDs: Set<UInt64>
        if let destBSD = bsdDeviceName(fromMountFrom: destMountFrom) {
            destDeviceIDs = physicalStorageDeviceIDs(forBSDDeviceName: destBSD)
        } else {
            destDeviceIDs = []
        }

        return Self.classifyPhysicalDiskRelation(
            sourceMountFrom: sourceMountFrom,
            destMountFrom: destMountFrom,
            sourceDeviceIDs: sourceDeviceIDs,
            destDeviceIDs: destDeviceIDs
        )
    }

    static func classifyPhysicalDiskRelation(
        sourceMountFrom: String?,
        destMountFrom: String?,
        sourceDeviceIDs: Set<UInt64>,
        destDeviceIDs: Set<UInt64>
    ) -> PhysicalDiskRelation {
        if !sourceDeviceIDs.isEmpty && !destDeviceIDs.isEmpty {
            return sourceDeviceIDs.isDisjoint(with: destDeviceIDs)
                ? .separatePhysicalDisks
                : .samePhysicalDisk
        }

        if let sourceMountFrom,
           let destMountFrom,
           let sourceWhole = wholeDiskBSDName(from: sourceMountFrom),
           let destWhole = wholeDiskBSDName(from: destMountFrom)
        {
            return sourceWhole == destWhole ? .samePhysicalDisk : .separatePhysicalDisks
        }

        if let sourceMountFrom,
           let destMountFrom,
           !sourceMountFrom.isEmpty,
           !destMountFrom.isEmpty
        {
            return sourceMountFrom == destMountFrom ? .samePhysicalDisk : .separatePhysicalDisks
        }

        return .samePhysicalDisk
    }

    static func wholeDiskBSDName(from mountFrom: String) -> String? {
        let devPrefix = "/dev/"
        var name = mountFrom.hasPrefix(devPrefix)
            ? String(mountFrom.dropFirst(devPrefix.count))
            : mountFrom
        if name.hasPrefix("rdisk") {
            name.removeFirst()
        }
        guard name.hasPrefix("disk") else {
            return nil
        }
        let digits = name.dropFirst("disk".count).prefix { $0.isNumber }
        guard !digits.isEmpty else {
            return nil
        }
        return "disk\(digits)"
    }

    public func physicalStorageDeviceIDs(for url: URL) -> Set<UInt64> {
        guard let existingPath = deepestExistingPath(for: url),
              let mountFrom = mountFromName(forExistingPath: existingPath),
              let bsdName = bsdDeviceName(fromMountFrom: mountFrom)
        else {
            return []
        }
        let ids = physicalStorageDeviceIDs(forBSDDeviceName: bsdName)
        if !ids.isEmpty {
            return ids
        }
        if let wholeDisk = Self.wholeDiskBSDName(from: mountFrom), wholeDisk != bsdName {
            return physicalStorageDeviceIDs(forBSDDeviceName: wholeDisk)
        }
        return []
    }

    func physicalStorageDeviceIDs(forBSDDeviceName bsdName: String) -> Set<UInt64> {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else {
            return []
        }
        let rootService = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard rootService != 0 else {
            return []
        }

        var queue: [io_registry_entry_t] = [rootService]
        var visited = 0
        var storageDeviceIDs: Set<UInt64> = []
        var storageDriverIDs: Set<UInt64> = []

        while !queue.isEmpty && visited < Self.maxAncestorVisits {
            let entry = queue.removeFirst()
            defer { IOObjectRelease(entry) }
            visited += 1

            if IOObjectConformsTo(entry, "IOBlockStorageDevice") != 0 {
                var entryID: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(entry, &entryID) == KERN_SUCCESS {
                    storageDeviceIDs.insert(entryID)
                }
            } else if IOObjectConformsTo(entry, "IOBlockStorageDriver") != 0 {
                var entryID: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(entry, &entryID) == KERN_SUCCESS {
                    storageDriverIDs.insert(entryID)
                }
            }

            var parentIterator: io_iterator_t = 0
            let status = IORegistryEntryGetParentIterator(entry, kIOServicePlane, &parentIterator)
            guard status == KERN_SUCCESS, parentIterator != 0 else {
                continue
            }
            defer { IOObjectRelease(parentIterator) }

            while true {
                let parent = IOIteratorNext(parentIterator)
                guard parent != 0 else { break }
                if queue.count + visited < Self.maxAncestorVisits {
                    queue.append(parent)
                } else {
                    IOObjectRelease(parent)
                }
            }
        }

        for remaining in queue {
            IOObjectRelease(remaining)
        }

        return storageDeviceIDs.isEmpty ? storageDriverIDs : storageDeviceIDs
    }

    func detectMediumType(forBSDDeviceName bsdName: String) -> DestinationMediumType {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else {
            return .unknown
        }
        let rootService = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard rootService != 0 else {
            return .unknown
        }

        // Breadth-first walk up kIOServicePlane so synthesized APFS volumes reach
        // their underlying physical store(s) and IOBlockStorageDriver characteristics.
        var queue: [io_registry_entry_t] = [rootService]
        var visited = 0
        var sawSolidState = false

        while !queue.isEmpty && visited < Self.maxAncestorVisits {
            let entry = queue.removeFirst()
            defer { IOObjectRelease(entry) }
            visited += 1

            if let characteristicsRef = IORegistryEntryCreateCFProperty(
                entry,
                Self.deviceCharacteristicsKey as CFString,
                kCFAllocatorDefault,
                0
            ) {
                let value = characteristicsRef.takeRetainedValue()
                if let characteristics = value as? [String: Any],
                   let medium = Self.classifyDeviceCharacteristics(characteristics)
                {
                    if medium == .rotationalHDD {
                        for remaining in queue {
                            IOObjectRelease(remaining)
                        }
                        return .rotationalHDD
                    }
                    if medium == .solidState {
                        sawSolidState = true
                    }
                }
            }

            var parentIterator: io_iterator_t = 0
            let status = IORegistryEntryGetParentIterator(entry, kIOServicePlane, &parentIterator)
            guard status == KERN_SUCCESS, parentIterator != 0 else {
                continue
            }
            defer { IOObjectRelease(parentIterator) }

            while true {
                let parent = IOIteratorNext(parentIterator)
                guard parent != 0 else { break }
                if queue.count + visited < Self.maxAncestorVisits {
                    queue.append(parent)
                } else {
                    IOObjectRelease(parent)
                }
            }
        }

        for remaining in queue {
            IOObjectRelease(remaining)
        }

        return sawSolidState ? .solidState : .unknown
    }

    static func classifyDeviceCharacteristics(_ characteristics: [String: Any]) -> DestinationMediumType? {
        if let mediumType = characteristics[mediumTypeKey] as? String {
            if mediumType == rotationalValue {
                return .rotationalHDD
            }
            if mediumType == solidStateValue {
                return .solidState
            }
        }

        if let rotationRate = (characteristics[rotationRateKey] as? NSNumber)?.intValue,
           rotationRate > 0
        {
            return .rotationalHDD
        }

        return nil
    }

    private func deepestExistingPath(for url: URL) -> String? {
        let fileManager = FileManager.default
        var candidate = url.standardizedFileURL
        while !fileManager.fileExists(atPath: candidate.path) {
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path {
                return nil
            }
            candidate = parent
        }
        return candidate.path
    }

    private func bsdDeviceName(forExistingPath path: String) -> String? {
        bsdDeviceName(fromMountFrom: mountFromName(forExistingPath: path))
    }

    private func bsdDeviceName(fromMountFrom mountFrom: String?) -> String? {
        guard let mountFrom else {
            return nil
        }
        let devPrefix = "/dev/"
        guard mountFrom.hasPrefix(devPrefix) else {
            return nil
        }
        let bsdName = String(mountFrom.dropFirst(devPrefix.count))
        return bsdName.isEmpty ? nil : bsdName
    }

    private func mountFromName(forExistingPath path: String) -> String? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else {
            return nil
        }

        let mountFrom = withUnsafeBytes(of: fs.f_mntfromname) { rawBuffer in
            let bytes = rawBuffer.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        return mountFrom.isEmpty ? nil : mountFrom
    }
}
