import AppKit
import Foundation
import FyluroCore
import FyluroEngine

#if canImport(DiskArbitration)
import DiskArbitration
#endif

/// Uses `NSWorkspace.unmountAndEjectDevice(at:)` for safe, non-forced ejection inside App Sandbox.
/// Re-inspects volume metadata immediately before unmounting and fails closed on unsafe volumes (I-1).
struct LauncherWorkspaceVolumeEjector: VolumeEjecting {
    private let inspector: any VolumeEjecting

    init(inspector: any VolumeEjecting = SystemVolumeEjector()) {
        self.inspector = inspector
    }

    func inspectVolume(for url: URL) -> SourceVolumeDescriptor? {
        inspector.inspectVolume(for: url)
    }

    func ejectVolume(at volumeURL: URL) -> VolumeEjectOutcome {
        let resolvedURL = volumeURL.resolvingSymlinksInPath().standardizedFileURL
        guard let descriptor = inspectVolume(for: resolvedURL) else {
            return .failed(reason: "Could not inspect the volume before ejecting.")
        }
        if let refusalReason = SystemVolumeEjector.unsafeVolumeRefusalReason(for: descriptor) {
            return .failed(reason: refusalReason)
        }

        let mountURL = URL(fileURLWithPath: descriptor.volumePath, isDirectory: true)
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: mountURL)
            return .ejected
        } catch {
            return .failed(reason: Self.formatWorkspaceError(error))
        }
    }

    static func formatWorkspaceError(_ error: Error) -> String {
        let nsError = error as NSError
        let detail = nsError.localizedFailureReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = nsError.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError)
        let detailSuffix = detail.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""

        if let mapped = mappedKnownError(nsError, detailSuffix: detailSuffix) {
            return mapped
        }
        if let underlying {
            let underlyingDetail = underlying.localizedFailureReason?.trimmingCharacters(in: .whitespacesAndNewlines)
            let underlyingSuffix = underlyingDetail.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? detailSuffix
            if let mapped = mappedKnownError(underlying, detailSuffix: underlyingSuffix) {
                return mapped
            }
        }
        if description.localizedCaseInsensitiveContains("in use")
            || description.localizedCaseInsensitiveContains("busy")
            || (detail?.localizedCaseInsensitiveContains("in use") == true) {
            return description.isEmpty ? "The volume is in use by another app or Finder." : description
        }
        if let detail, !detail.isEmpty, detail != description {
            return "\(description) (\(detail))"
        }
        if !description.isEmpty {
            return description
        }
        return "Could not eject the volume (error \(nsError.code))."
    }

    private static func mappedKnownError(_ nsError: NSError, detailSuffix: String) -> String? {
        // NSOSStatusErrorDomain -47 is fBsyErr (volume or file in use).
        if nsError.domain == NSOSStatusErrorDomain && nsError.code == -47 {
            return "The volume is in use by another app or Finder\(detailSuffix)."
        }
        // NSOSStatusErrorDomain -54 is permErr (permission denied).
        if nsError.domain == NSOSStatusErrorDomain && nsError.code == -54 {
            return "macOS denied permission to eject this volume\(detailSuffix)."
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EBUSY) {
            return "The volume is in use by another app or Finder\(detailSuffix)."
        }
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteVolumeReadOnlyError {
            return "The volume is read-only and could not be ejected\(detailSuffix)."
        }
        #if canImport(DiskArbitration)
        if (nsError.domain == NSMachErrorDomain || nsError.domain == NSOSStatusErrorDomain)
            && nsError.code == Int(kDAReturnBusy) {
            return "The volume is in use by another app or Finder\(detailSuffix)."
        }
        #endif
        return nil
    }
}
