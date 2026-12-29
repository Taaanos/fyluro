import Foundation

enum SourceScannerProgressPolicy {
    static let fileCheckInterval = 100
    static let timeInterval: TimeInterval = 0.75
}

struct SourceScannerProgressState {
    private var lastProgressEventAt: Date?
    private var lastProgressFilesChecked = 0

    mutating func shouldEmit(filesChecked: Int, force: Bool, now: Date = Date()) -> Bool {
        let shouldEmitOnInterval = filesChecked == 1
            || (filesChecked - lastProgressFilesChecked) >= SourceScannerProgressPolicy.fileCheckInterval
            || lastProgressEventAt.map { now.timeIntervalSince($0) >= SourceScannerProgressPolicy.timeInterval } == true

        guard force || shouldEmitOnInterval else {
            return false
        }

        lastProgressEventAt = now
        lastProgressFilesChecked = filesChecked
        return true
    }

    func alreadyEmitted(forFilesChecked filesChecked: Int) -> Bool {
        lastProgressFilesChecked == filesChecked
    }
}

struct SourceScannerProgressSnapshotCalculator {
    func makeProgressSnapshot(
        itemCount: Int,
        filesChecked: Int,
        photoCount: Int,
        videoCount: Int,
        audioCount: Int = 0,
        photoBytes: Int64,
        videoBytes: Int64,
        audioBytes: Int64 = 0,
        bytesChecked: Int64,
        totalBytes: Int64,
        currentRelativePath: String?,
        cameraLabelCounts: [String: Int],
        cameraAssessmentOverride: CameraCardAssessment? = nil
    ) -> ScanProgressSnapshot {
        ScanProgressSnapshot(
            itemCount: itemCount,
            filesChecked: filesChecked,
            photoCount: photoCount,
            videoCount: videoCount,
            audioCount: audioCount,
            photoBytes: photoBytes,
            videoBytes: videoBytes,
            audioBytes: audioBytes,
            bytesChecked: bytesChecked,
            totalBytes: totalBytes,
            currentRelativePath: currentRelativePath,
            cameraAssessment: cameraAssessmentOverride ?? makeCameraAssessment(
                cameraLabelCounts: cameraLabelCounts,
                totalCandidates: itemCount
            )
        )
    }

    func makeCameraAssessment(
        cameraLabelCounts: [String: Int],
        totalCandidates: Int
    ) -> CameraCardAssessment {
        CameraLabeler.assessment(
            counts: cameraLabelCounts,
            totalCandidates: totalCandidates
        )
    }
}
