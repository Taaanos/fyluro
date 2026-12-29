import AppKit
import Foundation
import FyluroCore
import FyluroEngine

enum LauncherFilmModeState: Equatable {
    case disabled
    case enabled(FilmModeOverride)

    var isEnabled: Bool {
        if case .enabled = self {
            return true
        }
        return false
    }

    var configuration: FilmModeOverride? {
        if case let .enabled(override) = self {
            return override
        }
        return nil
    }
}

enum LauncherEjectState: Equatable, Sendable {
    case unavailable
    case ready(volumePath: String, volumeName: String)
    case ejecting(volumePath: String, volumeName: String)
    case ejected(volumeName: String)
    case failed(volumePath: String, volumeName: String, reason: String)
}

enum LauncherEjectEvent: Equatable, Sendable {
    case markEligible(volumePath: String, volumeName: String)
    case markUnavailable
    case startEject
    case ejectSucceeded
    case ejectFailed(reason: String)
    case externalUnmount(unmountedVolumePath: String)
    case reset
}

enum LauncherEjectStateReducer {
    static func reduce(_ state: LauncherEjectState, event: LauncherEjectEvent) -> LauncherEjectState {
        switch event {
        case let .markEligible(volumePath, volumeName):
            return .ready(volumePath: volumePath, volumeName: volumeName)
        case .markUnavailable, .reset:
            return .unavailable
        case .startEject:
            switch state {
            case let .ready(volumePath, volumeName),
                 let .failed(volumePath, volumeName, _):
                return .ejecting(volumePath: volumePath, volumeName: volumeName)
            case .unavailable, .ejecting, .ejected:
                return state
            }
        case .ejectSucceeded:
            switch state {
            case let .ejecting(_, volumeName):
                return .ejected(volumeName: volumeName)
            case .unavailable, .ready, .ejected, .failed:
                return state
            }
        case let .ejectFailed(reason):
            switch state {
            case let .ejecting(volumePath, volumeName):
                return .failed(volumePath: volumePath, volumeName: volumeName, reason: reason)
            case .unavailable, .ready, .ejected, .failed:
                return state
            }
        case let .externalUnmount(unmountedVolumePath):
            let unmountedKey = LibraryPathNormalizer.caseInsensitiveLookupKey(unmountedVolumePath)
            switch state {
            case let .ready(volumePath, volumeName),
                 let .ejecting(volumePath, volumeName),
                 let .failed(volumePath, volumeName, _):
                guard LibraryPathNormalizer.caseInsensitiveLookupKey(volumePath) == unmountedKey else {
                    return state
                }
                return .ejected(volumeName: volumeName)
            case .unavailable, .ejected:
                return state
            }
        }
    }
}

enum LauncherUIState {
    case idle
    case ready
    case running
    case success
    case failure
}

enum LauncherRunState: Equatable {
    case idle
    case ready
    case running(stopRequested: Bool)
    case succeeded(idempotentRerun: Bool)
    case failed(stoppedByUser: Bool)

    var uiState: LauncherUIState {
        switch self {
        case .idle:
            return .idle
        case .ready:
            return .ready
        case .running:
            return .running
        case .succeeded:
            return .success
        case .failed:
            return .failure
        }
    }
}

enum LauncherDestinationSpaceState: Equatable {
    case unchecked
    case sufficient(availableBytes: Int64)
    case insufficient(DestinationSpaceChecker.InsufficientSpace, overrideAccepted: Bool)
    case unableToDetermine(String)

    init(outcome: DestinationSpaceChecker.CheckOutcome) {
        switch outcome {
        case .sufficient(let availableBytes):
            self = .sufficient(availableBytes: availableBytes)
        case .insufficient(let details):
            self = .insufficient(details, overrideAccepted: false)
        case .unableToDetermine(let reason):
            self = .unableToDetermine(reason)
        }
    }

    var checkOutcome: DestinationSpaceChecker.CheckOutcome? {
        switch self {
        case .unchecked:
            return nil
        case .sufficient(let availableBytes):
            return .sufficient(availableBytes: availableBytes)
        case .insufficient(let details, _):
            return .insufficient(details)
        case .unableToDetermine(let reason):
            return .unableToDetermine(reason)
        }
    }

    var isBlocking: Bool {
        if case .insufficient(_, overrideAccepted: false) = self {
            return true
        }
        return false
    }

    var isOverrideAccepted: Bool {
        if case .insufficient(_, overrideAccepted: true) = self {
            return true
        }
        return false
    }
}

enum PathSchemeMismatchResolution: Equatable, Sendable {
    case pending
    case useArchiveScheme(ImportPathScheme)
    case keepSettingsScheme
}

enum LauncherDestinationPathSchemeState: Equatable, Sendable {
    case unchecked
    case checking
    case compatible
    case mismatch(
        archiveScheme: String,
        parsedArchiveScheme: ImportPathScheme?,
        chosenScheme: String,
        historyContainsMultipleSchemes: Bool,
        resolution: PathSchemeMismatchResolution
    )
    case unreadableReceipts(unreadableFiles: [String], overrideAccepted: Bool)

    var blocksImport: Bool {
        switch self {
        case .unchecked, .checking, .compatible:
            return false
        case .mismatch(_, _, _, _, let resolution):
            return resolution == .pending
        case .unreadableReceipts(_, let overrideAccepted):
            return !overrideAccepted
        }
    }

    var effectiveRunPathSchemeOverride: ImportPathScheme? {
        if case let .mismatch(_, _, _, _, .useArchiveScheme(scheme)) = self {
            return scheme
        }
        return nil
    }

    var allowsPathSchemeChange: Bool {
        switch self {
        case .mismatch(_, _, _, _, .keepSettingsScheme):
            return true
        case .unreadableReceipts(_, overrideAccepted: true):
            return true
        case .unchecked, .checking, .compatible, .mismatch, .unreadableReceipts:
            return false
        }
    }
}

enum OutputStreamKind: String {
    case stdout = "stdout"
    case stderr = "stderr"
}

enum LauncherSourceScanState: Equatable {
    case idle
    case scanning(LauncherSourceScopeSummary?)
    case ready(LauncherSourceScopeSummary)
    case failed(String)
}

enum LauncherDisclosureState: Equatable, Sendable {
    case collapsed
    case expanded

    mutating func toggle() {
        switch self {
        case .collapsed:
            self = .expanded
        case .expanded:
            self = .collapsed
        }
    }
}

enum LauncherPlannedFolderTreeState: Equatable, Sendable {
    case idle
    case computing
    case ready(LauncherPlannedFolderTree)
}

protocol LauncherFinderOpening {
    func reveal(_ urls: [URL])
    @discardableResult
    func openDirectory(_ url: URL) -> Bool
}

struct LauncherFinderWorkspace: LauncherFinderOpening {
    func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @discardableResult
    func openDirectory(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }
}

enum LauncherFinderRevealAction: Equatable {
    case openDirectory(URL)
    case revealInParent([URL])
}

enum LauncherFinderDirectoryResolver {
    static let defaultMaxWindows = 3

    static func resolveActions(
        for directories: [String],
        destinationPath: String,
        maxWindows: Int = defaultMaxWindows
    ) -> [LauncherFinderRevealAction] {
        let trimmedDestination = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !directories.isEmpty, !trimmedDestination.isEmpty else {
            return []
        }

        let limit = max(1, maxWindows)
        let normalizedDestination = URL(fileURLWithPath: trimmedDestination, isDirectory: true).standardizedFileURL.path
        let normalizedDirectories = Array(Set(directories.map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path
        })).sorted()

        if normalizedDirectories.count <= limit {
            return normalizedDirectories.map { .openDirectory(URL(fileURLWithPath: $0, isDirectory: true)) }
        }

        var currentNodes = normalizedDirectories
        var parentToChildren: [String: Set<String>] = [:]

        while currentNodes.count > limit {
            var nextMap: [String: Set<String>] = [:]
            for node in currentNodes {
                let parent = steppedParent(of: node, clampedAt: normalizedDestination)
                if node != parent {
                    nextMap[parent, default: []].insert(node)
                } else {
                    nextMap[parent, default: []] = nextMap[parent, default: []]
                }
            }

            pruneDescendants(in: &nextMap)
            let nextNodes = nextMap.keys.sorted()
            parentToChildren = nextMap

            if nextNodes == currentNodes {
                break
            }
            currentNodes = nextNodes
        }

        return currentNodes.sorted().map { parent in
            let children = (parentToChildren[parent] ?? []).sorted()
            if !children.isEmpty {
                return .revealInParent(children.map { URL(fileURLWithPath: $0, isDirectory: true) })
            }
            return .openDirectory(URL(fileURLWithPath: parent, isDirectory: true))
        }
    }

    private static func steppedParent(of path: String, clampedAt destination: String) -> String {
        if path == destination {
            return destination
        }
        let parent = URL(fileURLWithPath: path, isDirectory: true)
            .deletingLastPathComponent()
            .standardizedFileURL
            .path
        if isSameOrDescendant(parent, of: destination) {
            return parent
        }
        return destination
    }

    private static func pruneDescendants(in parentToChildren: inout [String: Set<String>]) {
        let sortedKeys = parentToChildren.keys.sorted { $0.count < $1.count }
        var kept: [String] = []

        for candidate in sortedKeys {
            if let ancestor = kept.first(where: { isStrictDescendant(candidate, of: $0) }) {
                if let directChild = directChild(of: ancestor, toward: candidate) {
                    parentToChildren[ancestor, default: []].insert(directChild)
                }
                parentToChildren.removeValue(forKey: candidate)
            } else {
                kept.append(candidate)
            }
        }
    }

    private static func isSameOrDescendant(_ path: String, of ancestor: String) -> Bool {
        path == ancestor || isStrictDescendant(path, of: ancestor)
    }

    private static func isStrictDescendant(_ path: String, of ancestor: String) -> Bool {
        let prefix = ancestor.hasSuffix("/") ? ancestor : ancestor + "/"
        return path.hasPrefix(prefix)
    }

    private static func directChild(of ancestor: String, toward descendant: String) -> String? {
        let prefix = ancestor.hasSuffix("/") ? ancestor : ancestor + "/"
        guard descendant.hasPrefix(prefix) else {
            return nil
        }
        let remainder = descendant.dropFirst(prefix.count)
        guard let firstComponent = remainder.split(separator: "/").first, !firstComponent.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: ancestor, isDirectory: true)
            .appendingPathComponent(String(firstComponent), isDirectory: true)
            .standardizedFileURL
            .path
    }
}
