import Foundation
import FyluroCore

public struct IngestPhaseTiming: Sendable {
    public let phase: IngestPhase
    public let milliseconds: Int

    public init(phase: IngestPhase, milliseconds: Int) {
        self.phase = phase
        self.milliseconds = milliseconds
    }
}

public struct IngestCounts: Sendable {
    public let candidates: Int
    public let photos: Int
    public let videos: Int
    public let audios: Int
    public let sidecars: Int
    public let copied: Int
    public let verified: Int
    public let committed: Int
    public let duplicateNotCopied: Int
    public let conflictsRenamed: Int
    public let errors: Int

    public init(
        candidates: Int,
        photos: Int,
        videos: Int,
        audios: Int = 0,
        sidecars: Int = 0,
        copied: Int,
        verified: Int,
        committed: Int,
        duplicateNotCopied: Int,
        conflictsRenamed: Int,
        errors: Int
    ) {
        self.candidates = candidates
        self.photos = photos
        self.videos = videos
        self.audios = audios
        self.sidecars = sidecars
        self.copied = copied
        self.verified = verified
        self.committed = committed
        self.duplicateNotCopied = duplicateNotCopied
        self.conflictsRenamed = conflictsRenamed
        self.errors = errors
    }
}

public struct IngestIdempotency: Sendable {
    public let classification: String
    public let newFilesCommitted: Int
    public let duplicatesSkipped: Int

    public init(classification: String, newFilesCommitted: Int, duplicatesSkipped: Int) {
        self.classification = classification
        self.newFilesCommitted = newFilesCommitted
        self.duplicatesSkipped = duplicatesSkipped
    }

    init(finalStatus: String, dryRun: Bool, counts: IngestCounts) {
        let committed = max(counts.committed, 0)
        let duplicates = max(counts.duplicateNotCopied, 0)

        if finalStatus == "aborted" {
            self.init(classification: "unknown_due_to_failure", newFilesCommitted: committed, duplicatesSkipped: duplicates)
        } else if dryRun {
            self.init(classification: "dry_run_not_applicable", newFilesCommitted: committed, duplicatesSkipped: duplicates)
        } else if committed == 0, duplicates > 0 {
            self.init(classification: "idempotent_rerun", newFilesCommitted: 0, duplicatesSkipped: duplicates)
        } else {
            self.init(classification: "new_files_committed", newFilesCommitted: committed, duplicatesSkipped: duplicates)
        }
    }
}

public enum HardwareVerificationFallbackReason: String, CaseIterable, Equatable, Hashable, Sendable {
    case writeNoCacheUnsupported = "write_nocache_unsupported"
    case fullFsyncUnsupported = "fullfsync_unsupported"
    case readNoCacheUnsupported = "read_nocache_unsupported"
}

public enum HardwareVerificationStatus: Equatable, Sendable {
    case disabled
    case full
    case degraded(fallbacks: [HardwareVerificationFallbackReason])

    var receiptPayload: [String: Any] {
        switch self {
        case .disabled, .full:
            return [:]
        case .degraded(let fallbacks):
            return [
                "hardware_verification_degraded": true,
                "hardware_verification_fallbacks": fallbacks.map(\.rawValue),
            ]
        }
    }
}

public struct IngestSessionResult: Sendable {
    public let sessionID: String
    public let finalStatus: String
    public let dryRun: Bool
    public let receiptPath: String
    public let receiptSink: String
    public let stagingSessionPath: String
    public let pdfSummaryPath: String?
    public let failurePhase: IngestPhase?
    public let failureReason: String?
    public let firstErrors: [String]
    public let phaseTimings: [IngestPhaseTiming]
    public let counts: IngestCounts
    public let idempotency: IngestIdempotency
    public let filmModeExifApplied: Int
    public let filmModeExifSkipped: Int
    public let pathSchemePreflightNotice: PathSchemePreflightNotice
    public let bytesCheckedExisting: Int64
    public let libraryFileHashChangedWarnings: [LibraryFileHashChangedWarning]
    public let hardwareVerificationStatus: HardwareVerificationStatus

    public init(
        sessionID: String,
        finalStatus: String,
        dryRun: Bool,
        receiptPath: String,
        receiptSink: String,
        stagingSessionPath: String,
        pdfSummaryPath: String?,
        failurePhase: IngestPhase?,
        failureReason: String?,
        firstErrors: [String],
        phaseTimings: [IngestPhaseTiming],
        counts: IngestCounts,
        idempotency: IngestIdempotency,
        filmModeExifApplied: Int = 0,
        filmModeExifSkipped: Int = 0,
        pathSchemePreflightNotice: PathSchemePreflightNotice = .none,
        bytesCheckedExisting: Int64 = 0,
        libraryFileHashChangedWarnings: [LibraryFileHashChangedWarning] = [],
        hardwareVerificationStatus: HardwareVerificationStatus = .full
    ) {
        self.sessionID = sessionID
        self.finalStatus = finalStatus
        self.dryRun = dryRun
        self.receiptPath = receiptPath
        self.receiptSink = receiptSink
        self.stagingSessionPath = stagingSessionPath
        self.pdfSummaryPath = pdfSummaryPath
        self.failurePhase = failurePhase
        self.failureReason = failureReason
        self.firstErrors = firstErrors
        self.phaseTimings = phaseTimings
        self.counts = counts
        self.idempotency = idempotency
        self.filmModeExifApplied = filmModeExifApplied
        self.filmModeExifSkipped = filmModeExifSkipped
        self.pathSchemePreflightNotice = pathSchemePreflightNotice
        self.bytesCheckedExisting = bytesCheckedExisting
        self.libraryFileHashChangedWarnings = libraryFileHashChangedWarnings
        self.hardwareVerificationStatus = hardwareVerificationStatus
    }
}

struct PhaseTimingTracker {
    private enum ActivePhase {
        case idle
        case running(phase: IngestPhase, startedAt: Date)
    }

    private var millisecondsByPhase: [IngestPhase: Int] = [:]
    private var activePhase: ActivePhase = .idle

    mutating func begin(_ phase: IngestPhase, at now: Date = Date()) {
        activePhase = .running(phase: phase, startedAt: now)
    }

    mutating func finish(_ phase: IngestPhase, at now: Date = Date()) {
        guard case let .running(active, startedAt) = activePhase, active == phase else {
            return
        }
        capture(phase, startedAt: startedAt, now: now)
        activePhase = .idle
    }

    mutating func finishActiveOnFailure(for failurePhase: IngestPhase, at now: Date = Date()) {
        guard case let .running(active, startedAt) = activePhase else {
            return
        }
        let matchesActive = (active == failurePhase) || (active == .copy && failurePhase == .verify)
        if matchesActive, value(for: failurePhase) == 0 {
            capture(failurePhase, startedAt: startedAt, now: now)
        }
        activePhase = .idle
    }

    mutating func clearActive() {
        activePhase = .idle
    }

    mutating func capture(_ phase: IngestPhase, startedAt: Date, now: Date = Date()) {
        let elapsedMs = Int((now.timeIntervalSince(startedAt) * 1_000).rounded())
        add(phase, milliseconds: max(0, elapsedMs))
    }

    mutating func add(_ phase: IngestPhase, milliseconds: Int) {
        millisecondsByPhase[phase, default: 0] += milliseconds
    }

    func value(for phase: IngestPhase) -> Int {
        millisecondsByPhase[phase] ?? 0
    }

    func allPhases() -> [IngestPhaseTiming] {
        IngestPhase.allCases.map { phase in
            IngestPhaseTiming(phase: phase, milliseconds: value(for: phase))
        }
    }
}
