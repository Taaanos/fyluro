import AppKit
import Foundation
import FyluroCore
import FyluroEngine

extension LauncherViewModel {
    func prepareDefaultsOnLaunch() {
        guard !hasPreparedLaunchDefaults else {
            return
        }

        hasPreparedLaunchDefaults = true
        applyDevHookPathsIfNeeded()
        applySuggestedDestinationIfNeeded()
        applySuggestedSourceIfNeeded()
        appLogger.logApp(
            .info,
            "launch_prepared",
            metadata: [
                "source_path": sourcePath,
                "destination_path": destinationPath,
            ]
        )
        logDevState(
            event: "launch_prepared",
            fields: [
                "ui_state": Self.devLogLabel(for: uiState),
                "source_path": sourcePath,
                "destination_path": destinationPath,
            ]
        )
    }

    private func applyDevHookPathsIfNeeded() {
        guard case let .enabled(configuration) = devHooksState else {
            return
        }
        if let hookDestination = configuration.destinationPath, !hookDestination.isEmpty {
            destinationPath = hookDestination
        }
        if let hookSource = configuration.sourcePath, !hookSource.isEmpty {
            sourcePath = hookSource
        }
    }

    func pickSourcePath() {
        guard let selectedURL = runDirectoryPanel(Self.makeSourcePanel()) else {
            return
        }
        bookmarkStore.activateAccess(for: selectedURL, slot: .source)
        appLogger.logApp(.info, "source_selected", metadata: ["path": selectedURL.path])
        sourcePath = selectedURL.path
    }

    func pickDestinationPath() {
        guard let selectedURL = runDirectoryPanel(Self.makeDestinationPanel()) else {
            return
        }
        bookmarkStore.activateAccess(for: selectedURL, slot: .destination)
        bookmarkStore.saveDestinationBookmark(for: selectedURL)
        appLogger.logApp(.info, "destination_selected", metadata: ["path": selectedURL.path])
        destinationPath = selectedURL.path
    }

    func acceptDroppedSource(_ urls: [URL]) {
        guard !isRunning else {
            return
        }

        switch LauncherFolderDropResolver.resolve(urls) {
        case .folder(let path):
            dropRejectedMessage = nil
            if let url = urls.first {
                bookmarkStore.activateAccess(for: url, slot: .source)
            }
            appLogger.logApp(.info, "source_dropped", metadata: ["path": path])
            sourcePath = path
        case .rejected(let message):
            appLogger.logApp(.warn, "source_drop_rejected", metadata: ["reason": message])
            dropRejectedMessage = message
        }
    }

    func acceptDroppedDestination(_ urls: [URL]) {
        guard !isRunning else {
            return
        }

        switch LauncherFolderDropResolver.resolve(urls) {
        case .folder(let path):
            dropRejectedMessage = nil
            if let url = urls.first {
                bookmarkStore.activateAccess(for: url, slot: .destination)
                bookmarkStore.saveDestinationBookmark(for: url)
            }
            appLogger.logApp(.info, "destination_dropped", metadata: ["path": path])
            destinationPath = path
        case .rejected(let message):
            appLogger.logApp(.warn, "destination_drop_rejected", metadata: ["reason": message])
            dropRejectedMessage = message
        }
    }

    func openReceipt() {
        guard canOpenReceipt else {
            statusMessage = "Receipt file is not available."
            return
        }

        guard let openPath = preferredReceiptOpenPath else {
            statusMessage = "Receipt file is not available."
            return
        }

        finderOpening.reveal([URL(fileURLWithPath: openPath)])
    }

    func openDestination() {
        guard canOpenDestination else {
            statusMessage = "Destination folder is not available."
            return
        }

        finderOpening.reveal([URL(fileURLWithPath: destinationPath)])
    }

    func openSource() {
        guard canOpenSource else {
            statusMessage = "Source folder is not available."
            return
        }

        finderOpening.reveal([URL(fileURLWithPath: sourcePath)])
    }

    func openStagingFolder() {
        guard canOpenStagingFolder else {
            statusMessage = "Staging folder is not available."
            return
        }

        finderOpening.reveal([URL(fileURLWithPath: stagingPath)])
    }

    func openNewFinalMediaDirectories() {
        let directories = newFinalMediaDirectories
        guard !directories.isEmpty else {
            statusMessage = "No new destination media folders were created."
            return
        }

        let actions = LauncherFinderDirectoryResolver.resolveActions(
            for: directories,
            destinationPath: destinationPath
        )

        for action in actions {
            switch action {
            case .openDirectory(let url):
                _ = finderOpening.openDirectory(url)
            case .revealInParent(let urls):
                finderOpening.reveal(urls)
            }
        }
    }

    func importAnotherCard() {
        guard !isRunning else {
            return
        }
        if case .ejecting = ejectState {
            return
        }

        resetRunState()
        dropRejectedMessage = nil
        disableFilmMode()
        currentPhase = .idle
        uiState = .idle
        bookmarkStore.stopAccess(for: .source)
        sourcePath = ""
        statusMessage = "Choose source and destination to begin."
        applySuggestedSourceIfNeeded()
    }

    func returnToSetup() {
        guard !isRunning else {
            return
        }

        resetRunState()
        dropRejectedMessage = nil
        currentPhase = .idle
        handlePathInputChanged(sourceChanged: true)
    }

    func handlePathInputChanged(sourceChanged: Bool) {
        guard !isRunning else {
            return
        }

        dropRejectedMessage = nil

        if sourceChanged {
            scheduleSourceScanIfNeeded()
        } else {
            schedulePlannedFolderTreeIfNeeded()
        }

        scheduleDestinationSpaceCheckIfNeeded()
        scheduleDestinationPathSchemeCheckIfNeeded()

        if sourcePathValid && destinationPathValid {
            if let invalidPairMessage = LauncherPathValidation.invalidPathPairMessage(
                sourcePath: sourcePath,
                destinationPath: destinationPath
            ) {
                uiState = .idle
                statusMessage = invalidPairMessage
                return
            }

            uiState = .ready
            statusMessage = "Import ready"
            return
        }

        uiState = .idle

        let hasSource = !sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasDestination = !destinationPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if !hasSource && !hasDestination {
            statusMessage = "Choose source and destination to begin."
            return
        }

        if hasSource && !sourcePathValid {
            statusMessage = "Source must be a readable folder."
            return
        }

        if hasDestination && !destinationPathValid {
            statusMessage = "Destination must be a writable folder."
            return
        }

        if hasSource && sourcePathValid && !hasDestination {
            statusMessage = "Choose a writable destination to begin."
            return
        }

        if hasDestination && destinationPathValid && !hasSource {
            statusMessage = "Choose a readable source to begin."
            return
        }

        statusMessage = "Choose a readable source and writable destination."
    }

    func handleWorkspaceMountNotification(_ notification: Notification) {
        if notification.name == NSWorkspace.didUnmountNotification,
           let unmountedURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
            let unmountedPath = unmountedURL.resolvingSymlinksInPath().standardizedFileURL.path
            let rawUnmountedPath = unmountedURL.standardizedFileURL.path
            if uiState == .success {
                let nextState = LauncherEjectStateReducer.reduce(
                    ejectState,
                    event: .externalUnmount(unmountedVolumePath: unmountedPath)
                )
                let resolvedNextState = nextState != ejectState
                    ? nextState
                    : LauncherEjectStateReducer.reduce(
                        ejectState,
                        event: .externalUnmount(unmountedVolumePath: rawUnmountedPath)
                    )
                if resolvedNextState != ejectState {
                    ejectGeneration += 1
                    ejectTask?.cancel()
                    ejectTask = nil
                    bookmarkStore.stopAccess(for: .source)
                    ejectState = resolvedNextState
                }
                return
            }
        }

        guard !isRunning, uiState == .idle || uiState == .ready else {
            return
        }

        if notification.name == NSWorkspace.didUnmountNotification,
           let unmountedURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
            let unmountedPath = unmountedURL.standardizedFileURL.path
            let trimmedSource = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedSource.isEmpty {
                let standardizedSource = URL(fileURLWithPath: trimmedSource).standardizedFileURL.path
                let prefix = unmountedPath == "/" ? "/" : unmountedPath + "/"
                if standardizedSource == unmountedPath || standardizedSource.hasPrefix(prefix) {
                    bookmarkStore.stopAccess(for: .source)
                    sourcePath = ""
                }
            }
        }

        applySuggestedSourceIfNeeded()
    }

    func evaluateSourceEjectEligibilityAfterSuccess(allowAutoEject: Bool = true) {
        let trimmedSource = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDestination = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceVolume = trimmedSource.isEmpty
            ? nil
            : volumeEjector.inspectVolume(for: URL(fileURLWithPath: trimmedSource, isDirectory: true))
        let destinationVolume = trimmedDestination.isEmpty
            ? nil
            : volumeEjector.inspectVolume(for: URL(fileURLWithPath: trimmedDestination, isDirectory: true))

        let eligibility = SourceEjectEligibilityEvaluator.evaluate(
            SourceEjectEvaluationInput(
                finalStatus: finalizedStatus,
                dryRun: finalizedDryRun,
                candidateCount: finalizedCandidateCount,
                verifiedItemCount: finalizedCommittedCount + finalizedDuplicateNotCopiedCount,
                errorCount: max(finalizedErrorCount, receiptErrors.count),
                sourceVolume: sourceVolume,
                destinationVolume: destinationVolume
            )
        )

        switch eligibility {
        case let .eligible(volumePath, volumeName):
            ejectState = LauncherEjectStateReducer.reduce(
                ejectState,
                event: .markEligible(volumePath: volumePath, volumeName: volumeName)
            )
            if allowAutoEject && autoEjectPreference.mode == .afterVerifiedImport {
                ejectSourceVolume()
            }
        case .ineligible:
            ejectState = LauncherEjectStateReducer.reduce(ejectState, event: .markUnavailable)
        }
    }

    func ejectSourceVolume() {
        guard uiState == .success else {
            return
        }
        let targetVolumePath: String
        let targetVolumeName: String
        switch ejectState {
        case let .ready(volumePath, volumeName),
             let .failed(volumePath, volumeName, _):
            targetVolumePath = volumePath
            targetVolumeName = volumeName
        case .unavailable, .ejecting, .ejected:
            return
        }

        let nextState = LauncherEjectStateReducer.reduce(ejectState, event: .startEject)
        guard nextState != ejectState else {
            return
        }
        ejectState = nextState
        ejectGeneration += 1
        let activeGeneration = ejectGeneration
        let ejector = volumeEjector
        let volumeURL = URL(fileURLWithPath: targetVolumePath, isDirectory: true)

        ejectTask?.cancel()
        ejectTask = Task { @MainActor [weak self] in
            // Run blocking unmount/eject off the Swift cooperative thread pool.
            let outcome = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: ejector.ejectVolume(at: volumeURL))
                }
            }
            guard let self,
                  self.ejectGeneration == activeGeneration,
                  self.uiState == .success else {
                return
            }
            self.ejectTask = nil
            switch outcome {
            case .ejected:
                self.bookmarkStore.stopAccess(for: .source)
                self.ejectState = LauncherEjectStateReducer.reduce(
                    self.ejectState,
                    event: .ejectSucceeded
                )
                self.appLogger.logApp(
                    .info,
                    "source_volume_ejected",
                    metadata: [
                        "volume_path": targetVolumePath,
                        "volume_name": targetVolumeName,
                    ]
                )
            case .failed(let reason):
                self.ejectState = LauncherEjectStateReducer.reduce(
                    self.ejectState,
                    event: .ejectFailed(reason: reason)
                )
                self.appLogger.logApp(
                    .warn,
                    "source_volume_eject_failed",
                    metadata: [
                        "volume_path": targetVolumePath,
                        "volume_name": targetVolumeName,
                        "reason": reason,
                    ]
                )
            }
        }
    }

    func applySuggestedSourceIfNeeded() {
        guard !isRunning else {
            return
        }

        let trimmedSourcePath = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedSourcePath.isEmpty else {
            return
        }

        guard let suggestedSourcePath = sourceDefaulting.suggestedSourcePath(),
              LauncherPathValidation.isValidSourcePath(suggestedSourcePath) else {
            return
        }

        sourcePath = suggestedSourcePath
    }

    func applySuggestedDestinationIfNeeded() {
        guard !isRunning else {
            return
        }

        let trimmedDestinationPath = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedDestinationPath.isEmpty else {
            return
        }

        if let bookmarkedURL = bookmarkStore.restoreDestinationBookmark() {
            destinationPath = bookmarkedURL.path
            return
        }

        guard let suggestedDestinationPath = destinationDefaulting.suggestedDestinationPath(),
              !suggestedDestinationPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        destinationPath = suggestedDestinationPath
    }

    func rememberDestinationIfNeeded() {
        let trimmedDestinationPath = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDestinationPath.isEmpty else {
            return
        }

        destinationRemembering.saveLastDestinationPath(trimmedDestinationPath)
    }

    func scheduleSourceScanIfNeeded() {
        sourceScanTask?.cancel()

        let trimmedSourcePath = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSourcePath.isEmpty else {
            sourceScanState = .idle
            scannedPhotoCount = 0
            scannedVideoCount = 0
            scannedAudioCount = 0
            scannedTotalBytes = 0
            scannedFilesCheckedCount = 0
            scannedCheckedBytes = 0
            lastPreviewSummary = nil
            lastPreviewPreparation = nil
            previewMetadataCache = nil
            plannedFolderTreeTask?.cancel()
            plannedFolderTreeState = .idle
            return
        }

        guard LauncherPathValidation.isValidSourcePath(trimmedSourcePath) else {
            sourceScanState = .failed("Source must be a readable folder.")
            scannedPhotoCount = 0
            scannedVideoCount = 0
            scannedAudioCount = 0
            scannedTotalBytes = 0
            scannedFilesCheckedCount = 0
            scannedCheckedBytes = 0
            lastPreviewSummary = nil
            lastPreviewPreparation = nil
            previewMetadataCache = nil
            plannedFolderTreeTask?.cancel()
            plannedFolderTreeState = .idle
            return
        }

        sourceScanState = .scanning(nil)
        scannedPhotoCount = 0
        scannedVideoCount = 0
        scannedAudioCount = 0
        scannedTotalBytes = 0
        scannedFilesCheckedCount = 0
        scannedCheckedBytes = 0
        lastPreviewSummary = nil
        lastPreviewPreparation = nil
        plannedFolderTreeTask?.cancel()
        plannedFolderTreeState = .idle

        let newMetadataCache = InMemorySourceScanMetadataCache()
        previewMetadataCache = newMetadataCache
        let cancelToken = PreviewScanCancelToken()

        sourceScanTask = Task { [weak self] in
            guard let self else {
                return
            }

            let scanner = sourceScanner
            let onProgress: @Sendable (ScanProgressSnapshot) -> Void = { [weak self] snapshot in
                guard !cancelToken.shouldCancel(), let viewModel = self else {
                    return
                }
                Task { @MainActor in
                    guard !cancelToken.shouldCancel(),
                          viewModel.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedSourcePath,
                          viewModel.uiState != .running else {
                        return
                    }

                    let summary = LauncherSourceScopeSummary(snapshot: snapshot)
                    viewModel.sourceScanState = .scanning(summary)
                    viewModel.scannedPhotoCount = summary.photoCount
                    viewModel.scannedVideoCount = summary.videoCount
                    viewModel.scannedAudioCount = summary.audioCount
                    viewModel.scannedTotalBytes = summary.totalBytes
                    viewModel.scannedFilesCheckedCount = max(viewModel.scannedFilesCheckedCount, snapshot.filesChecked)
                    viewModel.scannedCheckedBytes = max(viewModel.scannedCheckedBytes, snapshot.bytesChecked)
                }
            }
            let result = await withTaskCancellationHandler {
                // Run blocking filesystem and AVFoundation scan work off the cooperative
                // pool to avoid starving it with the synchronous AVFoundation bridge
                // (matching IngestSession.begin).
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        let outcome = Result {
                            try scanner.scan(
                                sourcePath: trimmedSourcePath,
                                mode: .preview,
                                metadataCache: newMetadataCache,
                                shouldCancel: { cancelToken.shouldCancel() },
                                progress: onProgress
                            )
                        }
                        continuation.resume(returning: outcome)
                    }
                }
            } onCancel: {
                cancelToken.cancel()
            }

            guard !Task.isCancelled,
                  self.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedSourcePath else {
                return
            }

            switch result {
            case .success(let preparation):
                let launcherSummary = LauncherSourceScopeSummary(preparation: preparation)
                sourceScanState = .ready(launcherSummary)
                scannedPhotoCount = launcherSummary.photoCount
                scannedVideoCount = launcherSummary.videoCount
                scannedAudioCount = launcherSummary.audioCount
                scannedTotalBytes = launcherSummary.totalBytes
                scannedFilesCheckedCount = max(scannedFilesCheckedCount, preparation.scanSummary.candidates.count)
                scannedCheckedBytes = max(scannedCheckedBytes, launcherSummary.totalBytes)
                lastPreviewSummary = launcherSummary
                lastPreviewPreparation = preparation
                scheduleDestinationSpaceCheckIfNeeded()
                schedulePlannedFolderTreeIfNeeded()
            case .failure(let error):
                let failureMessage: String
                if let scopeError = error as? SourceScannerError {
                    switch scopeError {
                    case .cancelled:
                        return
                    case .unreadableSourceRoot:
                        failureMessage = "Source must be a readable folder."
                    case .sourceBoundaryViolation:
                        failureMessage = "Could not scan source because an item points outside the folder."
                    }
                } else {
                    failureMessage = "Source scan failed."
                }
                appLogger.logApp(
                    .error,
                    "source_scan_failed",
                    metadata: [
                        "source_path": trimmedSourcePath,
                        "error": error.localizedDescription,
                    ]
                )
                lastPreviewSummary = nil
                lastPreviewPreparation = nil
                previewMetadataCache = nil
                plannedFolderTreeTask?.cancel()
                plannedFolderTreeState = .idle
                sourceScanState = .failed(failureMessage)
                scheduleDestinationSpaceCheckIfNeeded()
            }
        }
    }

    func scheduleDestinationSpaceCheckIfNeeded() {
        destinationSpaceCheckTask?.cancel()

        let trimmedDestinationPath = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LauncherPathValidation.isValidDestinationPath(trimmedDestinationPath) else {
            destinationSpaceState = .unchecked
            lastDestinationSpaceCheckedPath = ""
            return
        }

        let expectedBytesToCopy: Int64?
        if case .ready(let summary) = sourceScanState {
            expectedBytesToCopy = summary.totalBytes
        } else {
            expectedBytesToCopy = nil
        }

        if trimmedDestinationPath != lastDestinationSpaceCheckedPath {
            destinationSpaceState = .unchecked
        } else if case .insufficient = destinationSpaceState {
            destinationSpaceState = .unchecked
        }
        lastDestinationSpaceCheckedPath = trimmedDestinationPath

        let preparation = expectedBytesToCopy != nil ? lastPreviewPreparation : nil
        let pathScheme = effectiveSetupPathScheme
        let useCameraCatalog = cameraLabelsPreference.isEnabled
        let filmModeOverride = filmModeState.configuration
        let fallbackBytesToCheck = expectedBytesToCopy ?? 0
        let destinationURL = URL(fileURLWithPath: trimmedDestinationPath, isDirectory: true)

        destinationSpaceCheckTask = Task { [weak self] in
            guard let self else {
                return
            }

            let outcome = await Task.detached(priority: .utility) {
                let bytesToCheck: Int64
                if let preparation {
                    // Non-blocking stat-only estimate on Setup; engine remains authoritative after hashing (I-5).
                    let inspection = DestinationPreviewInspector.inspect(
                        preparation: preparation,
                        destinationURL: destinationURL,
                        pathScheme: pathScheme,
                        useCameraCatalog: useCameraCatalog,
                        filmModeOverride: filmModeOverride
                    )
                    bytesToCheck = inspection.estimatedNewBytes
                } else {
                    bytesToCheck = fallbackBytesToCheck
                }
                return DestinationSpaceChecker.check(destinationURL: destinationURL, bytesToCopy: bytesToCheck)
            }.value

            let currentExpectedBytesToCopy: Int64?
            if case .ready(let currentSummary) = self.sourceScanState {
                currentExpectedBytesToCopy = currentSummary.totalBytes
            } else {
                currentExpectedBytesToCopy = nil
            }

            guard !Task.isCancelled,
                  self.destinationPath.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedDestinationPath,
                  currentExpectedBytesToCopy == expectedBytesToCopy,
                  self.effectiveSetupPathScheme == pathScheme,
                  self.filmModeState.configuration == filmModeOverride else {
                return
            }

            self.destinationSpaceState = LauncherDestinationSpaceState(outcome: outcome)
        }
    }

    func acceptDestinationSpaceOverride() {
        if case let .insufficient(details, overrideAccepted: false) = destinationSpaceState {
            destinationSpaceState = .insufficient(details, overrideAccepted: true)
        }
    }

    func scheduleDestinationPathSchemeCheckIfNeeded() {
        destinationPathSchemeCheckTask?.cancel()

        guard !isRunning else {
            return
        }

        let trimmedDestinationPath = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LauncherPathValidation.isValidDestinationPath(trimmedDestinationPath) else {
            destinationPathSchemeState = .unchecked
            return
        }

        let chosenScheme = pathSchemeSettingsStore.appliedConfiguration.corePathScheme
        let destinationURL = URL(fileURLWithPath: trimmedDestinationPath, isDirectory: true)
        let cache = destinationPathSchemeCache
        let inspector = pathSchemeInspector

        destinationPathSchemeState = .checking

        destinationPathSchemeCheckTask = Task { [weak self] in
            let resolution = await Task.detached(priority: .utility) {
                cache.resolve(destinationURL: destinationURL, inspector: inspector)
            }.value

            guard !Task.isCancelled,
                  let self,
                  !self.isRunning,
                  self.destinationPath.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedDestinationPath,
                  self.pathSchemeSettingsStore.appliedConfiguration.corePathScheme == chosenScheme else {
                return
            }

            let decision = ArchivePathSchemeEvaluator.evaluate(
                resolution: resolution,
                chosenScheme: chosenScheme,
                dryRun: false,
                allowSchemeChange: false
            )
            switch decision {
            case .allow,
                 .allowWithOverride,
                 .allowWithUnreadableOverride,
                 .allowDryRunWithMismatchWarning,
                 .allowDryRunWithUnreadableWarning:
                self.destinationPathSchemeState = .compatible
            case .blockMismatch(
                let archiveScheme,
                let parsedArchiveScheme,
                let chosenScheme,
                let historyContainsMultipleSchemes
            ):
                self.destinationPathSchemeState = .mismatch(
                    archiveScheme: archiveScheme,
                    parsedArchiveScheme: parsedArchiveScheme,
                    chosenScheme: chosenScheme,
                    historyContainsMultipleSchemes: historyContainsMultipleSchemes,
                    resolution: .pending
                )
            case .blockUnreadableReceipts(let unreadableFiles):
                appLogger.logApp(
                    .warn,
                    "destination_unreadable_receipts",
                    metadata: [
                        "destination_path": trimmedDestinationPath,
                        "count": String(unreadableFiles.count),
                    ]
                )
                self.destinationPathSchemeState = .unreadableReceipts(
                    unreadableFiles: unreadableFiles,
                    overrideAccepted: false
                )
            }
        }
    }

    func acceptArchivePathSchemeForCurrentRun() {
        guard case let .mismatch(archiveScheme, parsedArchiveScheme, chosenScheme, historyContainsMultipleSchemes, _) = destinationPathSchemeState,
              let parsedArchiveScheme else {
            return
        }
        destinationPathSchemeState = .mismatch(
            archiveScheme: archiveScheme,
            parsedArchiveScheme: parsedArchiveScheme,
            chosenScheme: chosenScheme,
            historyContainsMultipleSchemes: historyContainsMultipleSchemes,
            resolution: .useArchiveScheme(parsedArchiveScheme)
        )
    }

    func acceptSettingsPathSchemeOverrideForCurrentRun() {
        guard case let .mismatch(archiveScheme, parsedArchiveScheme, chosenScheme, historyContainsMultipleSchemes, _) = destinationPathSchemeState else {
            return
        }
        destinationPathSchemeState = .mismatch(
            archiveScheme: archiveScheme,
            parsedArchiveScheme: parsedArchiveScheme,
            chosenScheme: chosenScheme,
            historyContainsMultipleSchemes: historyContainsMultipleSchemes,
            resolution: .keepSettingsScheme
        )
    }

    func acceptUnreadableReceiptsOverrideForCurrentRun() {
        guard case let .unreadableReceipts(unreadableFiles, overrideAccepted: false) = destinationPathSchemeState else {
            return
        }
        destinationPathSchemeState = .unreadableReceipts(
            unreadableFiles: unreadableFiles,
            overrideAccepted: true
        )
    }

    func togglePlannedFolderTree() {
        plannedFolderTreeDisclosure.toggle()
        if plannedFolderTreeDisclosure == .expanded {
            schedulePlannedFolderTreeIfNeeded()
        }
    }

    func schedulePlannedFolderTreeIfNeeded() {
        plannedFolderTreeTask?.cancel()

        guard !isRunning, plannedFolderTreeDisclosure == .expanded else {
            return
        }
        // Preserve any pre-seeded tree state when synthetic HIG tests have no real scan preparation.
        guard let preparation = lastPreviewPreparation else {
            return
        }

        let trimmedDestinationPath = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let pathScheme = effectiveSetupPathScheme
        let useCameraCatalog = cameraLabelsPreference.isEnabled
        let filmModeOverride = filmModeState.configuration

        plannedFolderTreeState = .computing

        plannedFolderTreeTask = Task { [weak self] in
            let tree = await Task.detached(priority: .utility) {
                LauncherPlannedFolderTreeBuilder.build(
                    preparation: preparation,
                    destinationPath: trimmedDestinationPath,
                    pathScheme: pathScheme,
                    useCameraCatalog: useCameraCatalog,
                    filmModeOverride: filmModeOverride
                )
            }.value

            guard !Task.isCancelled,
                  let self,
                  !self.isRunning,
                  self.plannedFolderTreeDisclosure == .expanded,
                  self.destinationPath.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedDestinationPath,
                  self.effectiveSetupPathScheme == pathScheme,
                  self.filmModeState.configuration == filmModeOverride else {
                return
            }

            self.plannedFolderTreeState = .ready(tree)
        }
    }

    func resetPathSchemeResolution() {
        switch destinationPathSchemeState {
        case .unchecked, .checking, .compatible:
            return
        case .mismatch(let archiveScheme, let parsedArchiveScheme, let chosenScheme, let historyContainsMultipleSchemes, _):
            destinationPathSchemeState = .mismatch(
                archiveScheme: archiveScheme,
                parsedArchiveScheme: parsedArchiveScheme,
                chosenScheme: chosenScheme,
                historyContainsMultipleSchemes: historyContainsMultipleSchemes,
                resolution: .pending
            )
        case .unreadableReceipts(let unreadableFiles, _):
            destinationPathSchemeState = .unreadableReceipts(
                unreadableFiles: unreadableFiles,
                overrideAccepted: false
            )
        }
    }

    var preferredReceiptOpenPath: String? {
        let fileManager = FileManager.default
        if !pdfSummaryPath.isEmpty, fileManager.fileExists(atPath: pdfSummaryPath) {
            return pdfSummaryPath
        }
        if !receiptPath.isEmpty, fileManager.fileExists(atPath: receiptPath) {
            return receiptPath
        }
        return nil
    }

    /// The source panel never offers "New Folder". A new folder on the card would change the card (I-1).
    static func makeSourcePanel() -> NSOpenPanel {
        makeDirectoryPanel(title: "Choose Source Folder", prompt: "Choose", canCreateDirectories: false)
    }

    static func makeDestinationPanel() -> NSOpenPanel {
        makeDirectoryPanel(title: "Choose Destination Folder", prompt: "Choose", canCreateDirectories: true)
    }

    private static func makeDirectoryPanel(title: String, prompt: String, canCreateDirectories: Bool) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = canCreateDirectories
        return panel
    }

    private func runDirectoryPanel(_ panel: NSOpenPanel) -> URL? {
        let response = panel.runModal()
        guard response == .OK else {
            return nil
        }

        return panel.url
    }
}

// Guarded by NSLock so task cancellation handlers and the detached scan thread can safely share cancel state.
private final class PreviewScanCancelToken: @unchecked Sendable {
    private enum State {
        case active
        case cancelled
    }

    private let lock = NSLock()
    private var state: State = .active

    func cancel() {
        lock.lock()
        state = .cancelled
        lock.unlock()
    }

    func shouldCancel() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return state == .cancelled
    }
}
