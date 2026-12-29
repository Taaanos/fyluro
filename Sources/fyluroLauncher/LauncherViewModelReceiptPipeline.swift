import Foundation

extension LauncherViewModel {
    func updateRunningStatus() {
        guard uiState == .running else {
            return
        }

        statusMessage = importingPhaseDescription
    }

    func updatePDFSummaryPath(_ path: String) {
        guard !path.isEmpty else {
            return
        }
        pdfSummaryPath = path
    }

    func recordPhase(_ phase: LauncherPhase) {
        currentPhase = phase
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
        currentFilePath = path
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

        scannedPhotoCount = max(scannedPhotoCount, photos)
        scannedVideoCount = max(scannedVideoCount, videos)
        scannedAudioCount = max(scannedAudioCount, audios)
        let combinedBytes = photoBytes + videoBytes + audioBytes
        scannedTotalBytes = max(scannedTotalBytes, combinedBytes)

        let summary = LauncherSourceScopeSummary(
            itemCount: candidates,
            photoCount: photos,
            videoCount: videos,
            audioCount: audios,
            totalBytes: combinedBytes
        )
        sourceScanState = isCompleted ? .ready(summary) : .scanning(summary)

        let progressChanged = progressCounters.recordScannedCandidates(candidates)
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

    func appendReceiptLine(_ line: String) {
        receiptPreviewLines.append(line)
        if receiptPreviewLines.count > 240 {
            receiptPreviewLines.removeFirst(receiptPreviewLines.count - 240)
        }
        receiptPreviewText = receiptPreviewLines.joined(separator: "\n")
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
