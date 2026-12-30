import Foundation
import FyluroCore
import FyluroEngine
import SwiftUI

struct LauncherPathSchemeBannerContent: Equatable {
    let tone: LauncherTone
    let title: String
    let text: String
    let actions: LauncherPathSchemeBannerActions
}

enum LauncherPathSchemeBannerActions: Equatable {
    case chooseMismatch(canUseArchiveScheme: Bool)
    case changeChoice
    case continueUnreadable
    case cancelUnreadableOverride
}

extension LauncherViewModel {
    var sourcePathValid: Bool {
        LauncherPathValidation.isValidSourcePath(sourcePath)
    }

    var destinationPathValid: Bool {
        LauncherPathValidation.isValidDestinationPath(destinationPath)
    }

    var sourceDestinationPairValid: Bool {
        LauncherPathValidation.isValidPathPair(sourcePath: sourcePath, destinationPath: destinationPath)
    }

    var canStart: Bool {
        !isRunning && sourcePathValid && destinationPathValid && sourceDestinationPairValid
    }

    var isImportReady: Bool {
        guard canStart, !isDestinationSpaceBlocking, !destinationPathSchemeState.blocksImport else {
            return false
        }

        if case .ready(let summary) = sourceScanState {
            return summary.itemCount > 0
        }

        return false
    }

    var destinationPathSchemeBanner: LauncherPathSchemeBannerContent? {
        switch destinationPathSchemeState {
        case .unchecked, .checking, .compatible:
            return nil
        case .mismatch(
            let archiveScheme,
            let parsedArchiveScheme,
            let chosenScheme,
            let historyContainsMultipleSchemes,
            let resolution
        ):
            let archiveLabel = PathSchemePreflightMessageFormatter.displayLabel(
                forRawScheme: archiveScheme,
                parsedScheme: parsedArchiveScheme
            )
            let chosenLabel = PathSchemePreflightMessageFormatter.displayLabel(
                forRawScheme: chosenScheme,
                parsedScheme: nil
            )
            switch resolution {
            case .pending:
                var detail = "This archive uses \(archiveLabel). Your Settings use \(chosenLabel). Earlier files will not match as duplicates under a different layout."
                if historyContainsMultipleSchemes {
                    detail += " Earlier receipts also contain another scheme."
                }
                return LauncherPathSchemeBannerContent(
                    tone: .attention,
                    title: "Different folder scheme detected",
                    text: detail,
                    actions: .chooseMismatch(canUseArchiveScheme: parsedArchiveScheme != nil)
                )
            case .useArchiveScheme(let scheme):
                return LauncherPathSchemeBannerContent(
                    tone: .info,
                    title: "Using archive's folder scheme for this import",
                    text: "This import will use \(scheme.displayLabel). Your Settings remain unchanged.",
                    actions: .changeChoice
                )
            case .keepSettingsScheme:
                return LauncherPathSchemeBannerContent(
                    tone: .attention,
                    title: "Keeping your folder scheme for this import",
                    text: "This import will use \(chosenLabel) and record the override in the receipt. Earlier files under \(archiveLabel) will not match as duplicates.",
                    actions: .changeChoice
                )
            }
        case .unreadableReceipts(let unreadableFiles, let overrideAccepted):
            let summary = PathSchemePreflightMessageFormatter.unreadableFileListSummary(unreadableFiles, maxShown: 3)
            if overrideAccepted {
                return LauncherPathSchemeBannerContent(
                    tone: .attention,
                    title: "Continuing with unreadable receipts",
                    text: "Could not read \(summary). The override will be recorded in this receipt.",
                    actions: .cancelUnreadableOverride
                )
            }
            return LauncherPathSchemeBannerContent(
                tone: .attention,
                title: "Cannot check archive folder scheme",
                text: "_ingest_receipts/ contains unreadable receipt files: \(summary).",
                actions: .continueUnreadable
            )
        }
    }

    var isDestinationSpaceBlocking: Bool {
        destinationSpaceState.isBlocking
    }

    var isRunning: Bool {
        uiState == .running
    }

    var canOpenReceipt: Bool {
        preferredReceiptOpenPath != nil
    }

    var canOpenStagingFolder: Bool {
        !stagingPath.isEmpty && FileManager.default.fileExists(atPath: stagingPath)
    }

    var canOpenDestination: Bool {
        destinationPathValid
    }

    var canOpenSource: Bool {
        switch ejectState {
        case .ejecting, .ejected:
            return false
        case .unavailable, .ready, .failed:
            return sourcePathValid
        }
    }

    var newFinalMediaDirectories: [String] {
        filterNewFinalMediaDirectories(createdDirectories, destinationPath: destinationPath)
    }

    var canOpenNewFinalMediaDirectories: Bool {
        !newFinalMediaDirectories.isEmpty
    }

    var statusColor: Color {
        switch uiState {
        case .success:
            return LauncherTone.success.color
        case .failure:
            return LauncherTone.error.color
        case .running:
            return LauncherTone.info.color
        case .idle, .ready:
            return .primary
        }
    }

    /// The setup status line, only when it tells the user something the screen does not show.
    /// The "Choose …" messages repeat the empty route rows and the drop zone, and "Import ready"
    /// is the enabled Import button. What stays is a path problem or a rejected drop.
    var setupRouteErrorText: String? {
        guard uiState == .idle else {
            return nil
        }
        let message = statusMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !message.hasPrefix("Choose ") else {
            return nil
        }
        if isSourceScanFailed && message == setupScopeSummaryText {
            return nil
        }
        return message
    }

    var setupDropNoticeText: String? {
        guard let dropMessage = dropRejectedMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
              !dropMessage.isEmpty else {
            return nil
        }
        return dropMessage
    }

    var setupScopeSummaryText: String {
        switch sourceScanState {
        case .idle:
            return "Choose a source to preview files."
        case .scanning(let summary):
            if let summary, summary.itemCount > 0 {
                let noun = summary.itemCount == 1 ? "item" : "items"
                return "Scanning source media… \(summary.itemCount) \(noun) found so far."
            }
            return "Scanning source media…"
        case .ready(let summary):
            if summary.itemCount == 0 {
                return "No media found."
            }
            return ""
        case .failed(let message):
            return message
        }
    }

    var isSourceScanning: Bool {
        if case .scanning(_) = sourceScanState {
            return true
        }
        return false
    }

    var isSourceScanFailed: Bool {
        if case .failed = sourceScanState {
            return true
        }
        return false
    }

    var setupInventoryPlaceholderText: String {
        switch sourceScanState {
        case .idle, .ready:
            return "Scan details appear here once \(AppBrand.name) can inspect the selected source."
        case .scanning, .failed:
            return setupScopeSummaryText
        }
    }

    var setupEmptySourceMessage: String? {
        guard case .ready(let summary) = sourceScanState, summary.itemCount == 0 else {
            return nil
        }
        return setupScopeSummaryText
    }

    var setupInventory: LauncherSourceScopeSummary? {
        switch sourceScanState {
        case .scanning(let summary):
            return summary
        case .ready(let summary):
            return summary
        case .idle, .failed:
            return nil
        }
    }

    var setupInventoryCameraEntries: [LauncherSourceCameraSummary] {
        setupInventory?.cameraEntries ?? []
    }

    var setupInventorySizeText: String {
        formattedBytes(setupInventory?.totalBytes ?? 0)
    }

    var setupInventorySidecarNoteText: String? {
        setupInventory?.sidecarNoteText
    }

    var effectiveSetupPathScheme: ImportPathScheme {
        destinationPathSchemeState.effectiveRunPathSchemeOverride
            ?? pathSchemeSettingsStore.appliedConfiguration.corePathScheme
    }

    var filmModeDayTokenNoticeText: String? {
        guard filmModeEnabled, effectiveSetupPathScheme.template.usesDayToken else {
            return nil
        }
        return "Film Mode uses month-only dates, so day tokens (DD, YYYYMMDD) render as day 01."
    }

    var showsPlannedFolderTreeDisclosure: Bool {
        if case .ready(let summary) = sourceScanState, summary.itemCount > 0 {
            return true
        }
        return false
    }

    var filmModeSummaryText: String? {
        guard case let .enabled(configuration) = filmModeState else {
            return nil
        }
        let months = Calendar.current.shortMonthSymbols
        let monthText = months.indices.contains(configuration.month - 1) ? months[configuration.month - 1] : ""
        let date = [monthText, String(configuration.year)].filter { !$0.isEmpty }.joined(separator: " ")
        return ["shot on \(configuration.camera)", configuration.filmStock, date]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " • ")
    }

    var destinationFreeSpaceRowText: String? {
        guard let outcome = destinationSpaceCheck else {
            return nil
        }
        switch outcome {
        case .sufficient(let availableBytes):
            return "\(formattedBytes(availableBytes)) free"
        case .insufficient(let details):
            return "\(formattedBytes(details.availableBytes)) free"
        case .unableToDetermine:
            return nil
        }
    }

    var destinationSpaceWarningTone: LauncherTone {
        destinationSpaceOverrideAccepted ? .attention : .error
    }

    var destinationSpaceWarningTitle: String? {
        guard case let .insufficient(_, overrideAccepted) = destinationSpaceState,
              setupInventory != nil else {
            return nil
        }
        if overrideAccepted {
            return "Low free space on \(importDestinationDisplayName) — importing anyway"
        }
        return "Not enough free space on \(importDestinationDisplayName)"
    }

    var destinationSpaceWarningText: String? {
        guard case let .insufficient(details, overrideAccepted) = destinationSpaceState,
              setupInventory != nil else {
            return nil
        }
        let base = "\(formattedBytes(details.requiredBytes)) needed (including safety margin), \(formattedBytes(details.availableBytes)) available."
        if overrideAccepted {
            return "\(base) Import will stop before copying if new files do not fit."
        }
        return base
    }

    var setupInventoryCaptureDateRangeText: String? {
        guard let range = setupInventory?.captureDateRange else {
            return nil
        }
        return formattedCaptureDateRange(start: range.start, end: range.end)
    }

    var importTotalCount: Int? {
        var totals: [Int] = []

        if scannedCandidateCount > 0 {
            totals.append(scannedCandidateCount)
        }

        let planTotal = plannedStageAndCommitCount + duplicateNotCopiedCount
        if planTotal > 0 {
            totals.append(planTotal)
        }

        if case .ready(let summary) = sourceScanState, summary.itemCount > 0 {
            totals.append(summary.itemCount)
        }

        return totals.max()
    }

    var transferTotalCount: Int? {
        planOutcome?.stageAndCommitCount ?? importTotalCount
    }

    var planTotalCount: Int? {
        planTotalFilesCount > 0 ? planTotalFilesCount : importTotalCount
    }

    var planProgressFraction: Double? {
        guard let total = planTotalCount, total > 0 else {
            return nil
        }
        return Double(planFilesCheckedCount) / Double(total)
    }

    var windowSubtitle: String {
        switch uiState {
        case .idle, .ready:
            return ""
        case .running:
            return importingTitle
        case .success:
            return completionTitle
        case .failure:
            return failureTitle
        }
    }

    var importingTitle: String {
        guard let total = importTotalCount, total > 0 else {
            return "Importing items…"
        }
        return total == 1 ? "Importing 1 item…" : "Importing \(total) items…"
    }

    var importingBodyTitle: String {
        if isImportScanPhase {
            return "Scanning source media…"
        }
        return importingProgressText
    }

    var importingProgressText: String {
        switch latestCorePhase {
        case .plan:
            if let total = planTotalCount, total > 0, planFilesCheckedCount > 0 {
                return "\(min(planFilesCheckedCount, total)) of \(total) items checked"
            }
            if planFilesCheckedCount > 0 {
                let noun = planFilesCheckedCount == 1 ? "item" : "items"
                return "\(planFilesCheckedCount) \(noun) checked"
            }
            return "Checking existing files…"

        case .verify:
            if let total = transferTotalCount, total > 0 {
                return "\(min(verifiedCount, total)) of \(total) items verified"
            }
            if verifiedCount > 0 {
                let noun = verifiedCount == 1 ? "item" : "items"
                return "\(verifiedCount) \(noun) verified"
            }
            return "Verifying copied items…"

        case .commit:
            if let total = transferTotalCount, total > 0 {
                return "\(min(committedCount, total)) of \(total) items added to library"
            }
            if committedCount > 0 {
                let noun = committedCount == 1 ? "item" : "items"
                return "\(committedCount) \(noun) added to library"
            }
            return "Adding files to library…"

        case .finalize, .finished:
            if let outcome = planOutcome, outcome.stageAndCommitCount == 0, outcome.duplicateCount > 0 {
                return outcome.duplicateCount == 1
                    ? "1 item already in library (hash-verified)"
                    : "All \(outcome.duplicateCount) items already in library (hash-verified)"
            }
            return "Writing receipt…"

        case .idle, .scan, .copy:
            if let total = transferTotalCount, total > 0 {
                return "\(min(copiedCount, total)) of \(total) items copied"
            }
            if copiedCount > 0 {
                let noun = copiedCount == 1 ? "item" : "items"
                return "\(copiedCount) \(noun) copied"
            }
            return "Preparing items to copy…"
        }
    }

    var isImportScanPhase: Bool {
        latestCorePhase == .scan
    }

    var importingScanProgressText: String {
        let filesChecked = max(scannedFilesCheckedCount, scannedCandidateCount)
        let candidates = max(scannedCandidateCount, scannedPhotoCount + scannedVideoCount + scannedAudioCount)
        let checkedBytes = max(scannedCheckedBytes, scannedTotalBytes)
        let checkedNoun = filesChecked == 1 ? "file" : "files"
        let mediaNoun = candidates == 1 ? "media file" : "media files"
        return "\(filesChecked) \(checkedNoun) checked • \(candidates) \(mediaNoun) • \(formattedBytes(checkedBytes)) scanned"
    }

    var importingScanHeartbeatText: String {
        LauncherImportPresentation.scanHeartbeatText(
            now: Date(),
            lastProgressEventAt: lastProgressEventAt
        )
    }

    var importingPhaseDescription: String {
        if latestCorePhase == .plan && planDuplicatesFoundCount > 0 {
            return "\(planDuplicatesFoundCount) already in library (hash-verified)"
        }
        return LauncherImportPresentation.phaseDescription(for: latestCorePhase)
    }

    var copyByteFraction: Double? {
        guard bytesToCopy > 0 else {
            return nil
        }
        let copied = totalCopiedBytes > 0 ? totalCopiedBytes : copiedBytesByPath.values.reduce(Int64(0), +)
        return Double(copied) / Double(bytesToCopy)
    }

    var verifyByteFraction: Double? {
        guard bytesToCopy > 0 else {
            return nil
        }
        let verified = totalVerifiedBytes > 0 ? totalVerifiedBytes : verifiedBytesByPath.values.reduce(Int64(0), +)
        return Double(verified) / Double(bytesToCopy)
    }

    var scanProgressFraction: Double? {
        guard let previewTotal = lastPreviewSummary?.itemCount, previewTotal > 0 else {
            return nil
        }
        return Double(scannedCandidateCount) / Double(previewTotal)
    }

    var importingProgressFraction: Double {
        let effectiveBytesToCopy: Int64?
        if let outcome = planOutcome {
            effectiveBytesToCopy = outcome.bytesToCopy
        } else if bytesToCopy > 0 {
            effectiveBytesToCopy = bytesToCopy
        } else {
            effectiveBytesToCopy = nil
        }

        return LauncherImportPresentation.progressFraction(
            phase: latestCorePhase,
            totalCount: transferTotalCount,
            copiedCount: copiedCount,
            verifiedCount: verifiedCount,
            committedCount: committedCount,
            isSuccess: uiState == .success,
            copyByteFraction: copyByteFraction,
            verifyByteFraction: verifyByteFraction,
            scanFraction: scanProgressFraction,
            planFraction: planProgressFraction,
            bytesCheckedExisting: planBytesCheckedExisting,
            scannedTotalBytes: scannedTotalBytes,
            bytesToCopy: effectiveBytesToCopy,
            planHighWaterFraction: planHighWaterProgressFraction > 0 ? planHighWaterProgressFraction : nil
        )
    }

    var importingETA: String {
        let transferBandStart: Double?
        if let outcome = planOutcome {
            transferBandStart = LauncherImportPresentation.transferBandStart(
                bytesCheckedExisting: planBytesCheckedExisting,
                bytesToCopy: outcome.bytesToCopy,
                planHighWaterFraction: planHighWaterProgressFraction > 0 ? planHighWaterProgressFraction : nil
            )
        } else {
            transferBandStart = nil
        }

        return LauncherImportPresentation.estimatedRemainingText(
            now: Date(),
            runStartedAt: runStartedAt,
            phase: latestCorePhase,
            copiedCount: copiedCount,
            progressFraction: importingProgressFraction,
            planStartedAt: planPhaseStartedAt,
            planFraction: planProgressFraction,
            planFilesChecked: planFilesCheckedCount,
            transferStartedAt: transferPhaseStartedAt,
            transferBandStart: transferBandStart
        )
    }

    var importingLiveBytesPerSecond: Double? {
        guard latestCorePhase == .plan || latestCorePhase == .copy || latestCorePhase == .verify else {
            return nil
        }
        return throughputTracker.liveBytesPerSecond(at: Date())
    }

    var importingDataRateText: String? {
        guard let rate = importingLiveBytesPerSecond else {
            return nil
        }
        return LauncherThroughputTracker.formattedRate(rate)
    }

    var importingETAWithRateText: String {
        guard let rateText = importingDataRateText else {
            return importingETA
        }
        return "\(importingETA) • \(rateText)"
    }

    var hasThroughputTelemetry: Bool {
        throughputTracker.hasTelemetryData
    }

    var shouldShowImportingThroughputToggle: Bool {
        switch latestCorePhase {
        case .plan:
            return throughputTracker.hasTelemetryData
        case .copy, .verify, .commit, .finalize, .finished:
            return true
        case .idle, .scan:
            return false
        }
    }

    var formattedTotalCheckedBytes: String {
        guard throughputTracker.totalCheckedBytes > 0 else {
            return "0 B"
        }
        return formattedBytes(throughputTracker.totalCheckedBytes)
    }

    var formattedTotalCopiedBytes: String {
        guard throughputTracker.totalCopiedBytes > 0 else {
            return "0 B"
        }
        return formattedBytes(throughputTracker.totalCopiedBytes)
    }

    var formattedTotalVerifiedBytes: String {
        guard throughputTracker.totalVerifiedBytes > 0 else {
            return "0 B"
        }
        return formattedBytes(throughputTracker.totalVerifiedBytes)
    }

    var importingCurrentFileText: String? {
        let path = currentFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            return nil
        }
        return path
    }

    var importingScanActivityText: String? {
        guard isImportScanPhase, let path = importingCurrentFileText else {
            return nil
        }
        return "Scanning \(path)"
    }

    var importSourceDisplayName: String {
        Self.displayName(forImportPath: effectiveSourceDisplayPath, fallback: "Source")
    }

    var importDestinationDisplayName: String {
        Self.displayName(forImportPath: effectiveDestinationDisplayPath, fallback: "Destination")
    }

    var importSourceDisplayPath: String {
        Self.normalizedImportPath(effectiveSourceDisplayPath)
    }

    var importDestinationDisplayPath: String {
        Self.normalizedImportPath(effectiveDestinationDisplayPath)
    }

    private var effectiveSourceDisplayPath: String {
        #if FYLURO_DEV_HOOKS
        if !sourcePath.isEmpty,
           let override = screenshotSourceDisplayPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        #endif
        return sourcePath
    }

    private var effectiveDestinationDisplayPath: String {
        #if FYLURO_DEV_HOOKS
        if !destinationPath.isEmpty,
           let override = screenshotDestinationDisplayPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        #endif
        return destinationPath
    }

    var committedOutcomeCount: Int {
        if finalizedCommittedCount > 0 || finalizedDuplicateNotCopiedCount > 0 {
            return finalizedCommittedCount
        }
        return committedCount
    }

    var duplicateNotCopiedOutcomeCount: Int {
        if finalizedCommittedCount > 0 || finalizedDuplicateNotCopiedCount > 0 {
            return finalizedDuplicateNotCopiedCount
        }
        return duplicateNotCopiedCount
    }

    var isIdempotentRerun: Bool {
        idempotentRerunDetected || (committedOutcomeCount == 0 && duplicateNotCopiedOutcomeCount > 0)
    }

    var completionTitle: String {
        hasRecordedErrors ? "Import Completed With Warnings" : "Import Complete"
    }

    var completionSummaryTitle: String {
        if isIdempotentRerun {
            return "Already in library"
        }
        if committedOutcomeCount == 1 {
            return "1 item imported"
        }
        if committedOutcomeCount > 1 {
            return "\(committedOutcomeCount) items imported"
        }
        return "No new items imported"
    }

    var completionOutcomeText: String {
        if hasRecordedErrors {
            let errorCount = completionWarningEntries.isEmpty ? receiptErrors.count : completionWarningEntries.count
            let errorSentence: String
            switch recordedErrorKind {
            case .finalizeOnly:
                errorSentence = errorCount == 1
                    ? "1 finalize warning was recorded."
                    : "\(errorCount) finalize warnings were recorded."
            case .mixed:
                errorSentence = errorCount == 1
                    ? "1 warning was recorded."
                    : "\(errorCount) warnings were recorded."
            case .importOrScan:
                errorSentence = errorCount == 1
                    ? "1 file could not be imported."
                    : "\(errorCount) files could not be imported."
            }

            if isIdempotentRerun {
                let duplicates = duplicateNotCopiedOutcomeCount
                let dupSentence = duplicates == 1
                    ? "1 file is already in your library (hash-verified)."
                    : "\(duplicates) files are already in your library (hash-verified)."
                return "No new files added. \(dupSentence) \(errorSentence)"
            }

            if committedOutcomeCount > 0 {
                let imported = committedOutcomeCount
                let importedSentence = imported == 1
                    ? "1 file is verified in your library."
                    : "\(imported) files are verified in your library."
                if duplicateNotCopiedOutcomeCount > 0 {
                    let duplicates = duplicateNotCopiedOutcomeCount
                    return "\(importedSentence) \(duplicates) already in library (hash-verified). \(errorSentence)"
                }
                return "\(importedSentence) \(errorSentence)"
            }

            return "No new files added to your library. \(errorSentence)"
        }

        if isIdempotentRerun {
            let duplicates = duplicateNotCopiedOutcomeCount
            if duplicates == 1 {
                return "No new files added. 1 file is already in your library (hash-verified)."
            }
            return "No new files added. All \(duplicates) files are already in your library (hash-verified)."
        }

        let imported = committedOutcomeCount
        let duplicates = duplicateNotCopiedOutcomeCount
        if duplicates > 0 {
            let importedText = imported == 1
                ? "1 file is verified in your library."
                : "\(imported) files are verified in your library."
            return "\(importedText) \(duplicates) already in library (hash-verified)."
        }

        if imported == 1 {
            return "1 file is verified in your library."
        }
        if imported > 1 {
            return "All \(imported) files are verified in your library."
        }
        return "No new files added to your library."
    }

    var completionReceiptText: String {
        receiptPath.isEmpty ? "Receipt unavailable" : "Receipt saved"
    }

    var hasRecordedErrors: Bool {
        !receiptErrors.isEmpty
    }

    var completionWarningEntries: [LauncherCompletionWarningEntry] {
        var seen = Set<String>()
        var ordered: [LauncherCompletionWarningEntry] = []
        for item in receiptErrors {
            if item.paths.isEmpty {
                let fallbackPath = item.phase?.rawValue ?? "finalize"
                let key = "\(fallbackPath)\u{0}\(item.message)"
                if seen.insert(key).inserted {
                    ordered.append(LauncherCompletionWarningEntry(path: fallbackPath, message: item.message))
                }
                continue
            }
            for path in item.paths {
                let key = "\(path)\u{0}\(item.message)"
                if seen.insert(key).inserted {
                    ordered.append(LauncherCompletionWarningEntry(path: path, message: item.message))
                }
            }
        }
        return ordered
    }

    private enum RecordedErrorKind {
        case finalizeOnly
        case mixed
        case importOrScan
    }

    private var recordedErrorKind: RecordedErrorKind {
        let hasFinalize = receiptErrors.contains { $0.phase == .finalize }
        let hasOther = receiptErrors.contains { $0.phase != .finalize }
        if hasFinalize && hasOther {
            return .mixed
        }
        if hasFinalize {
            return .finalizeOnly
        }
        return .importOrScan
    }

    var completionWarningTitle: String {
        let count = completionWarningEntries.count
        switch recordedErrorKind {
        case .finalizeOnly:
            return count == 1
                ? "1 finalize warning"
                : "\(count) finalize warnings"
        case .mixed:
            return count == 1
                ? "1 warning recorded"
                : "\(count) warnings recorded"
        case .importOrScan:
            return count == 1
                ? "1 file could not be imported"
                : "\(count) files could not be imported"
        }
    }

    var libraryFileHashChangedNoticeText: String? {
        guard finalizedLibraryFileHashChangedCount > 0 else {
            return nil
        }
        if finalizedLibraryFileHashChangedCount == 1 {
            return "1 existing library file changed since a prior receipt. The new copy was saved with a conflict suffix — check the receipt."
        }
        return "\(finalizedLibraryFileHashChangedCount) existing library files changed since prior receipts. New copies were saved with a conflict suffix — check the receipt."
    }

    var filmModeRawSkipNoticeText: String? {
        guard finalizedFilmModeExifSkippedCount > 0 else {
            return nil
        }
        let description = finalizedFilmModeExifSkippedCount == 1
            ? "1 RAW file kept its original camera metadata"
            : "\(finalizedFilmModeExifSkippedCount) RAW files kept their original camera metadata"
        return "Film Mode: \(description) — RAW files are not supported, but folder placement is still correct."
    }

    var completionDurationText: String? {
        guard let finalizedTotalDurationMs else {
            return nil
        }
        return LauncherImportPresentation.completionDurationText(milliseconds: finalizedTotalDurationMs)
    }

    var completionStatRows: [[LauncherCompletionStat]] {
        var transferRow = [
            LauncherCompletionStat(title: "Added to Library", value: "\(committedOutcomeCount)"),
            LauncherCompletionStat(title: "Already in Library", value: "\(duplicateNotCopiedOutcomeCount)"),
        ]
        if scannedTotalBytes > 0 {
            transferRow.append(LauncherCompletionStat(title: "Size", value: formattedBytes(scannedTotalBytes)))
        }
        if let finalizedTotalDurationMs {
            transferRow.append(
                LauncherCompletionStat(
                    title: "Elapsed",
                    value: LauncherImportPresentation.elapsedValueText(milliseconds: finalizedTotalDurationMs)
                )
            )
        }

        var mediaRow: [LauncherCompletionStat] = []
        if finalizedPhotoCount > 0 {
            mediaRow.append(LauncherCompletionStat(title: "Photos", value: "\(finalizedPhotoCount)"))
        }
        if finalizedVideoCount > 0 {
            mediaRow.append(LauncherCompletionStat(title: "Videos", value: "\(finalizedVideoCount)"))
        }
        if finalizedAudioCount > 0 {
            mediaRow.append(LauncherCompletionStat(title: "Audio", value: "\(finalizedAudioCount)"))
        }
        // The run's own scan replaces the setup scan state and carries no camera data.
        // The preview summary from setup still has it.
        if let cameraCount = (lastPreviewSummary ?? setupInventory)?.detectedCameraCount, cameraCount > 0 {
            mediaRow.append(LauncherCompletionStat(title: "Cameras", value: "\(cameraCount)"))
        }
        if finalizedConflictsRenamedCount > 0 {
            mediaRow.append(LauncherCompletionStat(title: "Renamed", value: "\(finalizedConflictsRenamedCount)"))
        }

        return [transferRow, mediaRow].filter { !$0.isEmpty }
    }

    var completionStats: [LauncherCompletionStat] {
        completionStatRows.flatMap { $0 }
    }

    var completionSidecarNoteText: String? {
        LauncherSourceScopeSummary.sidecarNoteText(for: finalizedSidecarCount)
    }

    var completionFilmModeText: String? {
        guard let summary = filmModeSummaryText else {
            return nil
        }
        return "Film Mode — recorded as \(summary)"
    }

    var resultRouteStatus: LauncherRouteStatus {
        switch uiState {
        case .idle, .ready, .running:
            return .running
        case .success:
            return (hasRecordedErrors || finalizedLibraryFileHashChangedCount > 0) ? .completeWithWarnings : .complete
        case .failure:
            return wasStoppedByUser ? .stopped : .failed
        }
    }

    var failureTitle: String {
        wasStoppedByUser ? "Import Stopped" : "Import Failed"
    }

    var failureSummaryTitle: String {
        wasStoppedByUser ? "Stopped before finishing" : "Import could not be completed"
    }

    var failureMessage: String {
        if wasStoppedByUser {
            if committedOutcomeCount == 0 {
                return "No files were added to your library. Your source card was not changed."
            }
            if committedOutcomeCount == 1 {
                return "1 verified file was added to your library before stopping. Your source card was not changed."
            }
            return "\(committedOutcomeCount) verified files were added to your library before stopping. Your source card was not changed."
        }

        if !failureReason.isEmpty {
            return failureReason
        }
        return "The import did not finish."
    }

    var failureSafetyNoteText: String? {
        guard !wasStoppedByUser else {
            return nil
        }
        if committedOutcomeCount > 0 {
            let noun = committedOutcomeCount == 1 ? "file was" : "files were"
            return "Your source card was not changed. \(committedOutcomeCount) verified \(noun) already added to your library."
        }
        return "Your source card and library were not changed."
    }

    var failureEvidenceText: String? {
        switch (canOpenReceipt, canOpenStagingFolder) {
        case (true, true):
            return "Receipt and staging files saved"
        case (true, false):
            return "Receipt saved"
        case (false, true):
            return "Staging files saved for inspection"
        case (false, false):
            return nil
        }
    }

    private func filterNewFinalMediaDirectories(_ paths: [String], destinationPath: String) -> [String] {
        let trimmedDestination = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !paths.isEmpty, !trimmedDestination.isEmpty else {
            return []
        }

        let fileManager = FileManager.default
        let normalizedDestination = URL(fileURLWithPath: trimmedDestination, isDirectory: true).standardizedFileURL.path
        let destinationPrefix = normalizedDestination.hasSuffix("/") ? normalizedDestination : normalizedDestination + "/"

        var seen = Set<String>()
        var eligible: [String] = []

        for path in paths {
            let normalizedPath = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path

            guard normalizedPath == normalizedDestination || normalizedPath.hasPrefix(destinationPrefix) else {
                continue
            }
            guard !normalizedPath.contains("/_ingest_staging/"),
                  !normalizedPath.contains("/_ingest_receipts/") else {
                continue
            }
            let lowercasedPath = normalizedPath.lowercased()
            let isPhotosOrVideosDirectory = lowercasedPath.hasSuffix("/photos") || lowercasedPath.hasSuffix("/videos")
            let isSplitPhotoDirectory = lowercasedPath.hasSuffix("/photos/raw") || lowercasedPath.hasSuffix("/photos/non-raw")
            guard isPhotosOrVideosDirectory || isSplitPhotoDirectory else {
                continue
            }

            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: normalizedPath, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }

            if seen.insert(normalizedPath).inserted {
                eligible.append(normalizedPath)
            }
        }

        return eligible.sorted()
    }

    func formattedBytes(_ value: Int64) -> String {
        LauncherFormatters.byteCount(value)
    }

    private func formattedCaptureDateRange(start: Date, end: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(start, inSameDayAs: end) {
            return Self.captureDateRangeDayYearFormatter.string(from: start)
        }

        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: end)
        let startText = sameYear
            ? Self.captureDateRangeDayFormatter.string(from: start)
            : Self.captureDateRangeDayYearFormatter.string(from: start)
        let endText = Self.captureDateRangeDayYearFormatter.string(from: end)
        return "\(startText) – \(endText)"
    }

    private static func normalizedImportPath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ""
        }

        return URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL.path
    }

    private static func displayName(forImportPath rawPath: String, fallback: String) -> String {
        let normalizedPath = normalizedImportPath(rawPath)
        guard !normalizedPath.isEmpty else {
            return fallback
        }

        if normalizedPath == "/" {
            return "/"
        }

        let component = URL(fileURLWithPath: normalizedPath, isDirectory: true).lastPathComponent
        if !component.isEmpty {
            return component
        }

        return normalizedPath
    }
}
