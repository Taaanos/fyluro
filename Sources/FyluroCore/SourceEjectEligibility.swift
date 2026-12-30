import Foundation

/// Immutable snapshot of volume safety metadata used to decide whether a source
/// volume can be safely unmounted after a verified import (ROL-6 Section 2, I-1).
public struct SourceVolumeDescriptor: Equatable, Sendable {
    public let volumePath: String
    public let volumeName: String
    public let isEjectable: Bool
    public let isRemovable: Bool
    public let isInternal: Bool
    public let isRootFileSystem: Bool
    public let isLocal: Bool
    public let wholeDiskIdentifier: String?
    public let physicalDeviceIdentifiers: Set<UInt64>

    public init(
        volumePath: String,
        volumeName: String,
        isEjectable: Bool,
        isRemovable: Bool,
        isInternal: Bool,
        isRootFileSystem: Bool,
        isLocal: Bool,
        wholeDiskIdentifier: String? = nil,
        physicalDeviceIdentifiers: Set<UInt64> = []
    ) {
        self.volumePath = volumePath
        self.volumeName = volumeName
        self.isEjectable = isEjectable
        self.isRemovable = isRemovable
        self.isInternal = isInternal
        self.isRootFileSystem = isRootFileSystem
        self.isLocal = isLocal
        self.wholeDiskIdentifier = wholeDiskIdentifier
        self.physicalDeviceIdentifiers = physicalDeviceIdentifiers
    }
}

public struct SourceEjectEvaluationInput: Equatable, Sendable {
    public let finalStatus: String
    public let dryRun: Bool
    public let candidateCount: Int
    public let verifiedItemCount: Int
    public let errorCount: Int
    public let sourceVolume: SourceVolumeDescriptor?
    public let destinationVolume: SourceVolumeDescriptor?

    public init(
        finalStatus: String,
        dryRun: Bool,
        candidateCount: Int,
        verifiedItemCount: Int,
        errorCount: Int,
        sourceVolume: SourceVolumeDescriptor?,
        destinationVolume: SourceVolumeDescriptor?
    ) {
        self.finalStatus = finalStatus
        self.dryRun = dryRun
        self.candidateCount = candidateCount
        self.verifiedItemCount = verifiedItemCount
        self.errorCount = errorCount
        self.sourceVolume = sourceVolume
        self.destinationVolume = destinationVolume
    }
}

public enum SourceEjectIneligibleReason: String, Equatable, Sendable {
    case dryRun
    case runNotCompleted
    case runHadErrors
    case noVerifiedMedia
    case sourceVolumeUnavailable
    case rootFileSystem
    case internalVolume
    case nonLocalVolume
    case notEjectable
    case destinationVolumeUnknown
    case sameVolumeAsDestination
    case samePhysicalDeviceAsDestination

    public var humanDescription: String {
        switch self {
        case .dryRun:
            return "dry run does not verify copied files"
        case .runNotCompleted:
            return "import did not complete successfully"
        case .runHadErrors:
            return "import completed with errors"
        case .noVerifiedMedia:
            return "no media files were verified"
        case .sourceVolumeUnavailable:
            return "source volume metadata is unavailable"
        case .rootFileSystem:
            return "source is on the root filesystem"
        case .internalVolume:
            return "source is on an internal volume"
        case .nonLocalVolume:
            return "source is not a local volume"
        case .notEjectable:
            return "source volume is not ejectable or removable"
        case .destinationVolumeUnknown:
            return "destination volume metadata is unavailable"
        case .sameVolumeAsDestination:
            return "source and destination are on the same volume"
        case .samePhysicalDeviceAsDestination:
            return "source and destination share the same physical disk"
        }
    }
}

public enum SourceEjectEligibility: Equatable, Sendable {
    case eligible(volumePath: String, volumeName: String)
    case ineligible(SourceEjectIneligibleReason)
}

/// Fail-closed evaluator for safe source volume ejection (ROL-6 Section 2, I-1, I-5).
public enum SourceEjectEligibilityEvaluator {
    public static func evaluate(_ input: SourceEjectEvaluationInput) -> SourceEjectEligibility {
        if input.dryRun {
            return .ineligible(.dryRun)
        }
        if input.finalStatus != "completed" {
            return .ineligible(.runNotCompleted)
        }
        if input.errorCount > 0 {
            return .ineligible(.runHadErrors)
        }
        if input.candidateCount <= 0 || input.verifiedItemCount <= 0 {
            return .ineligible(.noVerifiedMedia)
        }
        guard let source = input.sourceVolume else {
            return .ineligible(.sourceVolumeUnavailable)
        }
        let trimmedSourcePath = source.volumePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSourcePath.isEmpty else {
            return .ineligible(.sourceVolumeUnavailable)
        }
        if source.isRootFileSystem || trimmedSourcePath == "/" {
            return .ineligible(.rootFileSystem)
        }
        if source.isInternal {
            return .ineligible(.internalVolume)
        }
        if !source.isLocal {
            return .ineligible(.nonLocalVolume)
        }
        if !(source.isEjectable || source.isRemovable) {
            return .ineligible(.notEjectable)
        }
        // Fail closed when destination identity is unknown so we never eject the destination disk.
        guard let destination = input.destinationVolume else {
            return .ineligible(.destinationVolumeUnknown)
        }
        let trimmedDestinationPath = destination.volumePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDestinationPath.isEmpty else {
            return .ineligible(.destinationVolumeUnknown)
        }
        if LibraryPathNormalizer.caseInsensitiveLookupKey(trimmedSourcePath)
            == LibraryPathNormalizer.caseInsensitiveLookupKey(trimmedDestinationPath) {
            return .ineligible(.sameVolumeAsDestination)
        }
        if !source.physicalDeviceIdentifiers.isEmpty,
           !destination.physicalDeviceIdentifiers.isEmpty,
           !source.physicalDeviceIdentifiers.isDisjoint(with: destination.physicalDeviceIdentifiers) {
            return .ineligible(.samePhysicalDeviceAsDestination)
        }
        if let sourceWholeDisk = normalizedWholeDiskIdentifier(source.wholeDiskIdentifier),
           let destinationWholeDisk = normalizedWholeDiskIdentifier(destination.wholeDiskIdentifier),
           sourceWholeDisk == destinationWholeDisk {
            return .ineligible(.samePhysicalDeviceAsDestination)
        }

        let trimmedName = source.volumeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty
            ? URL(fileURLWithPath: trimmedSourcePath, isDirectory: true).lastPathComponent
            : trimmedName
        return .eligible(
            volumePath: trimmedSourcePath,
            volumeName: displayName.isEmpty ? trimmedSourcePath : displayName
        )
    }

    private static func normalizedWholeDiskIdentifier(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed.lowercased()
    }
}
