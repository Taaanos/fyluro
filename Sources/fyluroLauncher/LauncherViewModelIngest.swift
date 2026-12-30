import Foundation
import FyluroCore
import FyluroEngine

extension LauncherViewModel {
    func startIngest() {
        guard canStart else {
            handlePathInputChanged(sourceChanged: false)
            if statusMessage == "Import ready" {
                statusMessage = "Choose a readable source and writable destination first."
            }
            return
        }

        sourceScanTask?.cancel()
        resetRunState()
        seedRunCountersFromPreviewSummary()

        latestCorePhase = .scan
        currentPhase = .scan
        runState = .running(stopRequested: false)
        statusMessage = "Preparing import…"
        runStartedAt = Date()
        lastProgressEventAt = runStartedAt

        let request = ingestRequest()
        lastRunPathScheme = request.pathScheme
        appLogger.logApp(
            .info,
            "ingest_started",
            metadata: [
                "source_path": sourcePath,
                "destination_path": destinationPath,
                "path_scheme": request.pathScheme.receiptPathSchemeString,
            ]
        )
        appendOutput("[system] Starting in-process ingest: \(sourcePath) -> \(destinationPath)")

        let handle = ingestRunnerFactory(request, previewMetadataCache)
        activeRun = handle

        ingestTask = Task { [weak self] in
            for await event in handle.events {
                self?.apply(event)
            }
            do {
                _ = try await handle.completion.value
            } catch {
                if let self, self.failureReason.isEmpty {
                    self.failureReason = error.localizedDescription
                }
            }
            self?.finishRunIfNeeded()
        }
        startThroughputTicker()
    }

    func stopIngest() {
        guard case .running(stopRequested: false) = runState, let activeRun else {
            return
        }

        runState = .running(stopRequested: true)
        statusMessage = "Stopping import…"
        appLogger.logApp(.info, "ingest_stop_requested")
        appendOutput("[system] Stop requested by user.")
        activeRun.cancel()
    }

    func ingestRequest() -> IngestRequest {
        return IngestRequest(
            sourceURL: URL(fileURLWithPath: sourcePath, isDirectory: true),
            destinationURL: URL(fileURLWithPath: destinationPath, isDirectory: true),
            sourceResolution: "explicit",
            destinationResolution: "explicit",
            pathScheme: effectiveSetupPathScheme,
            dryRun: false,
            writePDF: true,
            maxParallelCopies: 1,
            jsonSummaryRequested: false,
            detectTimeoutSeconds: 60,
            pickSource: false,
            pickDestination: false,
            filmModeOverride: filmModeState.configuration,
            useCameraCatalog: cameraLabelsPreference.isEnabled,
            allowPathSchemeChange: destinationPathSchemeState.allowsPathSchemeChange
        )
    }

    func apply(_ event: IngestEvent) {
        switch event {
        case let .sessionStarted(_, receiptPath, _):
            if !receiptPath.isEmpty {
                self.receiptPath = receiptPath
            }

        case let .phaseChanged(phase):
            let now = Date()
            if phase == .plan && planPhaseStartedAt == nil {
                planPhaseStartedAt = now
            }
            if phase == .copy && transferPhaseStartedAt == nil {
                transferPhaseStartedAt = now
            }
            let launcherPhase = LauncherPhase.fromReceiptPhase(phase.rawValue)
            if let launcherPhase {
                throughputTracker.enterPhase(launcherPhase, at: now)
                recordPhase(launcherPhase)
                updateRunningStatus()
            }

        case let .scanProgress(filesChecked, bytesChecked, candidates, photos, photoBytes, videos, videoBytes, audios, audioBytes, currentPath):
            recordScanMetrics(
                isCompleted: false,
                filesChecked: filesChecked,
                bytesChecked: bytesChecked,
                candidates: candidates,
                photos: photos,
                photoBytes: photoBytes,
                videos: videos,
                videoBytes: videoBytes,
                audios: audios,
                audioBytes: audioBytes,
                currentPath: currentPath
            )

        case let .scanCompleted(candidates, photos, photoBytes, videos, videoBytes, audios, audioBytes):
            recordScanMetrics(
                isCompleted: true,
                filesChecked: nil,
                bytesChecked: nil,
                candidates: candidates,
                photos: photos,
                photoBytes: photoBytes,
                videos: videos,
                videoBytes: videoBytes,
                audios: audios,
                audioBytes: audioBytes,
                currentPath: nil
            )

        case let .planProgress(filesChecked, totalFiles, duplicatesFound, bytesCheckedExisting, currentPath):
            let now = Date()
            if planPhaseStartedAt == nil {
                planPhaseStartedAt = now
            }
            let nextPlanFilesChecked = max(planFilesCheckedCount, max(filesChecked, 0))
            if nextPlanFilesChecked != planFilesCheckedCount {
                planFilesCheckedCount = nextPlanFilesChecked
            }
            let nextPlanTotalFiles = max(planTotalFilesCount, max(totalFiles, 0))
            if nextPlanTotalFiles != planTotalFilesCount {
                planTotalFilesCount = nextPlanTotalFiles
            }
            let nextPlanDuplicates = max(planDuplicatesFoundCount, max(duplicatesFound, 0))
            if nextPlanDuplicates != planDuplicatesFoundCount {
                planDuplicatesFoundCount = nextPlanDuplicates
            }
            let nextPlanBytesChecked = max(planBytesCheckedExisting, max(bytesCheckedExisting, 0))
            if nextPlanBytesChecked != planBytesCheckedExisting {
                planBytesCheckedExisting = nextPlanBytesChecked
            }
            if planBytesCheckedExisting > 0 {
                throughputTracker.recordCheckedBytes(planBytesCheckedExisting, at: now)
            }
            recordPhase(.plan)
            _ = recordCurrentFilePath(currentPath)
            updateRunningStatus()
            planHighWaterProgressFraction = max(planHighWaterProgressFraction, importingProgressFraction)

        case let .planCompleted(plannedStageAndCommit, duplicatesSkipped, _, bytesToCopy, directoriesToCreate):
            if latestCorePhase == .plan {
                planHighWaterProgressFraction = max(planHighWaterProgressFraction, importingProgressFraction)
            }
            planOutcome = LauncherPlanOutcome(
                stageAndCommitCount: max(0, plannedStageAndCommit),
                duplicateCount: max(0, duplicatesSkipped),
                bytesToCopy: max(0, bytesToCopy)
            )
            self.bytesToCopy = bytesToCopy
            createdDirectories = directoriesToCreate
            if updateProgressCounters({ $0.recordPlanTotals(stageAndCommit: plannedStageAndCommit, duplicatesSkipped: duplicatesSkipped) }) {
                markProgressEvent()
            }
            updateRunningStatus()

        case let .fileCopyStarted(path, _):
            let now = Date()
            if transferPhaseStartedAt == nil {
                transferPhaseStartedAt = now
            }
            throughputTracker.enterPhase(.copy, at: now)
            recordPhase(.copy)
            _ = updateProgressCounters { $0.incrementCopied() }
            _ = recordCurrentFilePath(path)
            updateRunningStatus()

        case let .fileCopyProgress(path, bytesCopied, _):
            let previous = copiedBytesByPath[path] ?? 0
            if bytesCopied > previous {
                copiedBytesByPath[path] = bytesCopied
                totalCopiedBytes += (bytesCopied - previous)
            }
            throughputTracker.recordCopiedBytes(totalCopiedBytes, at: Date())
            markProgressEvent()
            updateRunningStatus()

        case let .fileVerifyProgress(path, bytesVerified, _):
            let previous = verifiedBytesByPath[path] ?? 0
            if bytesVerified > previous {
                verifiedBytesByPath[path] = bytesVerified
                totalVerifiedBytes += (bytesVerified - previous)
            }
            throughputTracker.recordVerifiedBytes(totalVerifiedBytes, at: Date())
            recordPhase(.verify)
            _ = recordCurrentFilePath(path)
            updateRunningStatus()

        case let .fileVerified(path):
            recordPhase(.verify)
            _ = updateProgressCounters { $0.incrementVerified() }
            _ = recordCurrentFilePath(path)
            updateRunningStatus()

        case let .fileCommitted(_, finalPath):
            throughputTracker.enterPhase(.commit, at: Date())
            recordPhase(.commit)
            _ = updateProgressCounters { $0.incrementCommitted() }
            _ = recordCurrentFilePath(finalPath)
            updateRunningStatus()

        case let .duplicateSkipped(path):
            throughputTracker.enterPhase(.commit, at: Date())
            recordPhase(.commit)
            _ = recordCurrentFilePath(path)
            updateRunningStatus()

        case .receiptLineAppended:
            break

        case let .errorRecorded(phase, message, paths):
            let item = ReceiptErrorItem(
                eventIndex: seenErrorEventIndexes.count + 1,
                phase: LauncherPhase.fromReceiptPhase(phase.rawValue),
                message: message,
                paths: paths
            )
            recordReceiptError(item)

        case let .finished(result):
            applyFinished(result)
        }
    }

    private func applyFinished(_ result: IngestSessionResult) {
        sawFinishedEvent = true

        if !result.receiptPath.isEmpty {
            receiptPath = result.receiptPath
        }
        if let pdf = result.pdfSummaryPath, !pdf.isEmpty {
            updatePDFSummaryPath(pdf)
        }
        if stagingPath.isEmpty {
            stagingPath = result.stagingSessionPath
        }

        finalizedCommittedCount = max(0, result.counts.committed)
        finalizedDuplicateNotCopiedCount = max(0, result.counts.duplicateNotCopied)
        finalizedFilmModeExifSkippedCount = max(0, result.filmModeExifSkipped)
        finalizedLibraryFileHashChangedCount = result.libraryFileHashChangedWarnings.count
        finalizedPhotoCount = max(0, result.counts.photos)
        finalizedVideoCount = max(0, result.counts.videos)
        finalizedAudioCount = max(0, result.counts.audios)
        finalizedSidecarCount = max(0, result.counts.sidecars)
        finalizedConflictsRenamedCount = max(0, result.counts.conflictsRenamed)
        finalizedErrorCount = max(0, result.counts.errors)
        finalizedCandidateCount = max(0, result.counts.candidates)
        finalizedDryRun = result.dryRun
        finalizedStatus = result.finalStatus

        let totalMs = result.phaseTimings.reduce(0) { $0 + $1.milliseconds }
        if totalMs > 0 {
            finalizedTotalDurationMs = totalMs
        }

        let planDurationMs = result.phaseTimings.first(where: { $0.phase == .plan })?.milliseconds
        let copyDurationMs = result.phaseTimings.first(where: { $0.phase == .copy })?.milliseconds
        let verifyDurationMs = result.phaseTimings.first(where: { $0.phase == .verify })?.milliseconds
        throughputTracker.finalize(
            at: Date(),
            planDurationMs: planDurationMs,
            copyDurationMs: copyDurationMs,
            verifyDurationMs: verifyDurationMs
        )

        if result.finalStatus == "aborted", failureReason.isEmpty, let reason = result.failureReason {
            failureReason = reason
        }

        parsedResult = result.finalStatus == "aborted"
            ? .failure
            : .success(idempotentRerun: result.idempotency.classification == "idempotent_rerun")

        if !result.dryRun && (result.counts.committed > 0 || result.counts.duplicateNotCopied > 0) {
            let trimmedDestinationPath = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDestinationPath.isEmpty {
                let destinationURL = URL(fileURLWithPath: trimmedDestinationPath, isDirectory: true)
                let schemeString = (lastRunPathScheme ?? pathSchemeSettingsStore.appliedConfiguration.corePathScheme).receiptPathSchemeString
                let sessionID = result.sessionID
                let cache = destinationPathSchemeCache
                let inspector = pathSchemeInspector
                let historyContainsMultipleSchemes: Bool
                switch result.pathSchemePreflightNotice {
                case .overridden:
                    historyContainsMultipleSchemes = true
                case .none, .overriddenUnreadableReceipts, .dryRunMismatch, .dryRunUnreadableReceipts:
                    historyContainsMultipleSchemes = false
                }
                Task.detached(priority: .utility) {
                    cache.recordQualifyingRun(
                        destinationURL: destinationURL,
                        schemeString: schemeString,
                        sessionID: sessionID,
                        recordedAt: Date(),
                        historyContainsMultipleSchemes: historyContainsMultipleSchemes,
                        inspector: inspector
                    )
                }
            }
        }
    }

    @MainActor
    func finishRunIfNeeded() {
        guard case let .running(userRequestedStop) = runState else {
            return
        }

        let finishedAt = Date()
        stopThroughputTicker()
        throughputTracker.finalize(at: finishedAt)
        let result = parsedResult ?? (sawFinishedEvent ? .success(idempotentRerun: false) : .failure)
        switch result {
        case .success(let idempotentRerun):
            runState = .succeeded(idempotentRerun: idempotentRerun)
        case .failure:
            runState = .failed(stoppedByUser: userRequestedStop)
        }
        currentPhase = .finished
        activeRun = nil

        if finalizedTotalDurationMs == nil, let runStartedAt {
            let elapsedMs = Int((finishedAt.timeIntervalSince(runStartedAt) * 1_000).rounded())
            finalizedTotalDurationMs = max(0, elapsedMs)
        }

        switch result {
        case .success(let idempotentRerun):
            latestCorePhase = .finalize
            statusMessage = isIdempotentRerun
                ? "Import complete. All items were already in your library (hash-verified)."
                : "Import complete."
            let allowAutoEject = windowCoordinator?.hasPendingTerminationOrClose != true
            evaluateSourceEjectEligibilityAfterSuccess(allowAutoEject: allowAutoEject)
            appLogger.logApp(
                .info,
                "ingest_completed",
                metadata: [
                    "idempotent_rerun": String(idempotentRerun),
                    "committed": String(finalizedCommittedCount),
                    "duplicates": String(finalizedDuplicateNotCopiedCount),
                    "receipt_path": receiptPath,
                ]
            )
        case .failure:
            if userRequestedStop {
                if failureReason.isEmpty {
                    failureReason = "Import stopped."
                }
                statusMessage = "Import stopped before completion."
            } else {
                if failureReason.isEmpty, let receiptError = receiptErrors.first?.message {
                    failureReason = receiptError
                }
                statusMessage = shortFailureSummary()
            }
            appLogger.logApp(
                userRequestedStop ? .info : .error,
                userRequestedStop ? "ingest_stopped" : "ingest_failed",
                metadata: [
                    "reason": failureReason,
                    "receipt_path": receiptPath,
                    "staging_path": stagingPath,
                ]
            )
        }

        windowCoordinator?.handleActiveImportDidFinish()
    }

    func resetRunState() {
        parsedResult = nil
        receiptPath = ""
        pdfSummaryPath = ""
        stagingPath = ""
        failureReason = ""
        outputText = ""
        progressCounters = LauncherProgressCounters()
        currentFilePath = ""
        finalizedCommittedCount = 0
        finalizedDuplicateNotCopiedCount = 0
        finalizedFilmModeExifSkippedCount = 0
        finalizedLibraryFileHashChangedCount = 0
        finalizedPhotoCount = 0
        finalizedVideoCount = 0
        finalizedAudioCount = 0
        finalizedSidecarCount = 0
        finalizedConflictsRenamedCount = 0
        finalizedErrorCount = 0
        finalizedCandidateCount = 0
        finalizedDryRun = false
        finalizedStatus = ""
        finalizedTotalDurationMs = nil
        ejectGeneration += 1
        ejectTask?.cancel()
        ejectTask = nil
        ejectState = LauncherEjectStateReducer.reduce(ejectState, event: .reset)
        scannedPhotoCount = 0
        scannedVideoCount = 0
        scannedAudioCount = 0
        scannedTotalBytes = 0
        scannedFilesCheckedCount = 0
        scannedCheckedBytes = 0
        planFilesCheckedCount = 0
        planTotalFilesCount = 0
        planDuplicatesFoundCount = 0
        planBytesCheckedExisting = 0
        planOutcome = nil
        receiptErrors = []
        createdDirectories = []
        seenErrorEventIndexes = []
        bytesToCopy = 0
        copiedBytesByPath = [:]
        verifiedBytesByPath = [:]
        totalCopiedBytes = 0
        totalVerifiedBytes = 0
        throughputTracker.reset()
        stopThroughputTicker()
        sawFinishedEvent = false
        runStartedAt = nil
        planPhaseStartedAt = nil
        transferPhaseStartedAt = nil
        planHighWaterProgressFraction = 0
        lastProgressEventAt = nil
        activeRun = nil
        ingestTask?.cancel()
        ingestTask = nil
    }

    func seedRunCountersFromPreviewSummary() {
        guard let summary = lastPreviewSummary else {
            return
        }

        scannedCandidateCount = max(scannedCandidateCount, summary.itemCount)
        scannedPhotoCount = max(scannedPhotoCount, summary.photoCount)
        scannedVideoCount = max(scannedVideoCount, summary.videoCount)
        scannedAudioCount = max(scannedAudioCount, summary.audioCount)
        scannedTotalBytes = max(scannedTotalBytes, summary.totalBytes)
        scannedFilesCheckedCount = max(scannedFilesCheckedCount, summary.itemCount)
        scannedCheckedBytes = max(scannedCheckedBytes, summary.totalBytes)
    }

    private func startThroughputTicker() {
        stopThroughputTicker()
        throughputTickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isRunning else {
                    break
                }
                self.throughputTracker.recordTick(at: Date())
            }
        }
    }

    private func stopThroughputTicker() {
        throughputTickTask?.cancel()
        throughputTickTask = nil
    }

    private func shortFailureSummary() -> String {
        if !failureReason.isEmpty {
            return "Failed: \(truncated(failureReason, limit: 140))"
        }
        return "Failed."
    }

    private func truncated(_ text: String, limit: Int) -> String {
        guard text.count > limit else {
            return text
        }

        let endIndex = text.index(text.startIndex, offsetBy: limit)
        return "\(text[text.startIndex..<endIndex])…"
    }
}
