import Foundation

extension LauncherViewModel {
    func updateRunningStatus() {
        guard uiState == .running else {
            return
        }

        let next = importingPhaseDescription
        if statusMessage != next {
            statusMessage = next
        }
    }

    func updatePDFSummaryPath(_ path: String) {
        guard !path.isEmpty, path != pdfSummaryPath else {
            return
        }
        pdfSummaryPath = path
    }

    func recordPhase(_ phase: LauncherPhase) {
        if currentPhase != phase {
            currentPhase = phase
        }
        latestCorePhase = phase
        markProgressEvent()
    }

    @discardableResult
    func recordCurrentFilePath(_ rawPath: String?) -> Bool {
        guard let path = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else {
            return false
        }
        let changed = path != currentFilePath
        if changed {
            currentFilePath = path
        }
        return changed
    }

    @discardableResult
    func updateProgressCounters(_ update: (inout LauncherProgressCounters) -> Bool) -> Bool {
        var updated = progressCounters
        let changed = update(&updated)
        if updated != progressCounters {
            progressCounters = updated
        }
        return changed
    }

    func recordScanMetrics(
        isCompleted: Bool,
        filesChecked: Int?,
        bytesChecked: Int64?,
        candidates: Int,
        photos: Int,
        photoBytes: Int64,
        videos: Int,
        videoBytes: Int64,
        audios: Int,
        audioBytes: Int64,
        currentPath: String?
    ) {
        if !isCompleted {
            recordPhase(.scan)
        }

        var scanTelemetryChanged = false
        if let filesChecked {
            let normalized = max(filesChecked, 0)
            if normalized > scannedFilesCheckedCount {
                scannedFilesCheckedCount = normalized
                scanTelemetryChanged = true
            }
        }
        if let bytesChecked {
            let normalized = max(bytesChecked, Int64(0))
            if normalized > scannedCheckedBytes {
                scannedCheckedBytes = normalized
                scanTelemetryChanged = true
            }
        }

        let nextPhotoCount = max(scannedPhotoCount, photos)
        if nextPhotoCount != scannedPhotoCount {
            scannedPhotoCount = nextPhotoCount
        }
        let nextVideoCount = max(scannedVideoCount, videos)
        if nextVideoCount != scannedVideoCount {
            scannedVideoCount = nextVideoCount
        }
        let nextAudioCount = max(scannedAudioCount, audios)
        if nextAudioCount != scannedAudioCount {
            scannedAudioCount = nextAudioCount
        }
        let combinedBytes = photoBytes + videoBytes + audioBytes
        let nextTotalBytes = max(scannedTotalBytes, combinedBytes)
        if nextTotalBytes != scannedTotalBytes {
            scannedTotalBytes = nextTotalBytes
        }

        let summary = LauncherSourceScopeSummary(
            itemCount: candidates,
            photoCount: photos,
            videoCount: videos,
            audioCount: audios,
            totalBytes: combinedBytes
        )
        let nextScanState: LauncherSourceScanState = isCompleted ? .ready(summary) : .scanning(summary)
        if sourceScanState != nextScanState {
            sourceScanState = nextScanState
        }

        let progressChanged = updateProgressCounters { $0.recordScannedCandidates(candidates) }
        if recordCurrentFilePath(currentPath) {
            scanTelemetryChanged = true
        }
        if progressChanged || scanTelemetryChanged {
            markProgressEvent()
        }
        updateRunningStatus()
    }

    func recordReceiptError(_ error: ReceiptErrorItem) {
        guard seenErrorEventIndexes.insert(error.eventIndex).inserted else {
            return
        }
        receiptErrors.append(error)
        if failureReason.isEmpty {
            failureReason = error.message
        }
        if let inferred = inferStagingSessionPath(from: error.paths), stagingPath.isEmpty {
            stagingPath = inferred
        }
        updateRunningStatus()
    }

    func markProgressEvent() {
        lastProgressEventAt = Date()
    }

    func appendOutput(_ line: String) {
        if outputText.isEmpty {
            outputText = line
        } else {
            outputText.append("\n")
            outputText.append(line)
        }
    }

    func inferStagingSessionPath(from paths: [String]) -> String? {
        for path in paths {
            if let inferred = inferStagingSessionPath(from: path) {
                return inferred
            }
        }
        return nil
    }

    private func inferStagingSessionPath(from path: String) -> String? {
        let marker = "/_ingest_staging/"
        guard let markerRange = path.range(of: marker) else {
            return nil
        }

        let suffix = path[markerRange.upperBound...]
        guard let sessionComponent = suffix.split(separator: "/").first else {
            return nil
        }

        return String(path[..<markerRange.upperBound]) + sessionComponent
    }
}
