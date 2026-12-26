import Foundation
import FyluroCore

enum LauncherPathTemplatesFileLocation {
    static let environmentOverrideKey = "FYLURO_PATH_TEMPLATES_PATH"

    static func fileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        devHooksState: LauncherDevHooks.State = .disabled,
        fileManager: FileManager = .default
    ) -> URL {
        if let override = environment[environmentOverrideKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override)
        }

        if case let .enabled(configuration) = devHooksState,
           let suiteName = configuration.defaultsSuiteName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !suiteName.isEmpty {
            return fileManager.temporaryDirectory
                .appendingPathComponent("fyluro-dev-path-templates-\(suiteName).json", isDirectory: false)
        }

        // Keep unit and UI tests isolated from the developer's Application Support directory.
        if environment["XCTestConfigurationFilePath"] != nil {
            return fileManager.temporaryDirectory
                .appendingPathComponent("fyluro-test-path-templates-\(ProcessInfo.processInfo.processIdentifier).json", isDirectory: false)
        }

        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Fyluro", isDirectory: true)
            .appendingPathComponent("PathTemplates.json", isDirectory: false)
    }
}

struct SavedPathTemplate: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var template: String
    var pinned: Bool

    init(
        id: UUID = UUID(),
        name: String,
        template: String,
        pinned: Bool = false
    ) {
        self.id = id
        self.name = name
        self.template = template
        self.pinned = pinned
    }

    var parsedTemplate: FolderTemplate? {
        try? FolderTemplate(canonicalString: template)
    }
}

struct PathTemplatesDocument: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let templates: [SavedPathTemplate]

    init(schemaVersion: Int = Self.currentSchemaVersion, templates: [SavedPathTemplate]) {
        self.schemaVersion = schemaVersion
        self.templates = templates
    }
}

struct BuiltInPathPreset: Equatable, Identifiable, Sendable {
    enum Group: Equatable, Sendable {
        case standardV1
        case dayAndFlat
    }

    let id: String
    let name: String
    let template: FolderTemplate
    let group: Group

    static let all: [BuiltInPathPreset] = {
        var presets: [BuiltInPathPreset] = []

        for template in FolderTemplate.allV1Templates {
            presets.append(BuiltInPathPreset(
                id: "builtin.v1.\(template.canonicalString)",
                name: v1PresetName(for: template),
                template: template,
                group: .standardV1
            ))
        }

        let dayAndFlatCandidates: [(id: String, name: String, canonical: String)] = [
            (
                id: "builtin.day.camera",
                name: "Day + Camera",
                canonical: "{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}"
            ),
            (
                id: "builtin.day.only",
                name: "Day Only",
                canonical: "{YYYY}/{YYYY}-{MM}-{DD}/{media_type}"
            ),
            (
                id: "builtin.camera.day",
                name: "Camera First (Day)",
                canonical: "{camera_model}/{YYYY}/{YYYY}-{MM}-{DD}/{media_type}"
            ),
        ]

        for candidate in dayAndFlatCandidates {
            guard let parsed = try? FolderTemplate(canonicalString: candidate.canonical) else {
                continue
            }
            presets.append(BuiltInPathPreset(
                id: candidate.id,
                name: candidate.name,
                template: parsed,
                group: .dayAndFlat
            ))
        }

        return presets
    }()

    static var standardV1Presets: [BuiltInPathPreset] {
        all.filter { $0.group == .standardV1 }
    }

    static var dayAndFlatPresets: [BuiltInPathPreset] {
        all.filter { $0.group == .dayAndFlat }
    }

    static func matching(template: FolderTemplate) -> BuiltInPathPreset? {
        all.first { $0.template == template }
    }

    private static func v1PresetName(for template: FolderTemplate) -> String {
        guard let v1 = template.v1Components else {
            return template.displayLabel
        }
        var parts: [String] = [v1.chronologicalLayout.rawValue]
        if v1.includeCameraFolder {
            parts.append("Camera")
        }
        parts.append("Media")
        if v1.splitPhotoCompression {
            parts.append("RAW Split")
        }
        return parts.joined(separator: " / ")
    }
}

enum LauncherPathTemplatesLoadResult: Equatable, Sendable {
    case missing
    case loaded([SavedPathTemplate])
    case malformed(String)
}

enum LauncherPathTemplatesTransferError: Error, Equatable, LocalizedError, Sendable {
    case unsupportedSchemaVersion(Int)
    case emptyTemplateName(index: Int)
    case invalidTemplate(index: Int, reason: String)
    case unreadableJSON(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version):
            return "Unsupported template file version: \(version). Expected version \(PathTemplatesDocument.currentSchemaVersion)."
        case .emptyTemplateName(let index):
            return "Template \(index + 1) has an empty name."
        case .invalidTemplate(let index, let reason):
            return "Template \(index + 1) is invalid: \(reason)"
        case .unreadableJSON(let reason):
            return "Could not read path templates JSON: \(reason)"
        }
    }
}

enum LauncherPathTemplatesTransfer {
    static func exportData(templates: [SavedPathTemplate]) throws -> Data {
        let document = PathTemplatesDocument(templates: templates)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }

    static func decodeImportData(_ data: Data) throws -> [SavedPathTemplate] {
        let document: PathTemplatesDocument
        do {
            document = try JSONDecoder().decode(PathTemplatesDocument.self, from: data)
        } catch {
            throw LauncherPathTemplatesTransferError.unreadableJSON(error.localizedDescription)
        }

        guard document.schemaVersion == PathTemplatesDocument.currentSchemaVersion else {
            throw LauncherPathTemplatesTransferError.unsupportedSchemaVersion(document.schemaVersion)
        }

        var normalized: [SavedPathTemplate] = []
        normalized.reserveCapacity(document.templates.count)

        for (index, entry) in document.templates.enumerated() {
            let trimmedName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                throw LauncherPathTemplatesTransferError.emptyTemplateName(index: index)
            }
            let parsed: FolderTemplate
            do {
                parsed = try FolderTemplate(canonicalString: entry.template)
            } catch {
                throw LauncherPathTemplatesTransferError.invalidTemplate(index: index, reason: error.localizedDescription)
            }
            normalized.append(SavedPathTemplate(
                id: entry.id,
                name: trimmedName,
                template: parsed.canonicalString,
                pinned: entry.pinned
            ))
        }

        return normalized
    }
}

protocol LauncherPathTemplatesRemembering {
    func load() -> LauncherPathTemplatesLoadResult

    /// Returns the URL an unreadable existing file was moved to before the
    /// write, if there was one. Never overwrites an unreadable file in place.
    func save(_ templates: [SavedPathTemplate]) throws -> URL?
}

struct LauncherPathTemplatesFileStore: LauncherPathTemplatesRemembering {
    let fileURL: URL
    private let now: () -> Date

    init(
        fileURL: URL = LauncherPathTemplatesFileLocation.fileURL(),
        now: @escaping () -> Date = Date.init
    ) {
        self.fileURL = fileURL
        self.now = now
    }

    func load() -> LauncherPathTemplatesLoadResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .missing
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            return .malformed(error.localizedDescription)
        }

        do {
            let templates = try LauncherPathTemplatesTransfer.decodeImportData(data)
            return .loaded(templates)
        } catch {
            return .malformed(error.localizedDescription)
        }
    }

    func save(_ templates: [SavedPathTemplate]) throws -> URL? {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var movedAsideURL: URL?
        if case .malformed = load() {
            movedAsideURL = try moveUnreadableFileAside(fileManager: fileManager)
        }

        let data = try LauncherPathTemplatesTransfer.exportData(templates: templates)
        try data.write(to: fileURL, options: .atomic)
        return movedAsideURL
    }

    private func moveUnreadableFileAside(fileManager: FileManager) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now())

        let directory = fileURL.deletingLastPathComponent()
        let baseName = fileURL.deletingPathExtension().lastPathComponent
        let fileExtension = fileURL.pathExtension.isEmpty ? "" : ".\(fileURL.pathExtension)"

        var destination = directory.appendingPathComponent("\(baseName).corrupt-\(stamp)\(fileExtension)")
        var counter = 1
        while fileManager.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent("\(baseName).corrupt-\(stamp)-\(counter)\(fileExtension)")
            counter += 1
        }

        try fileManager.moveItem(at: fileURL, to: destination)
        return destination
    }
}

@MainActor
final class LauncherPathTemplatesStore: ObservableObject {
    @Published private(set) var customTemplates: [SavedPathTemplate] = []
    @Published private(set) var loadWarning: String?
    @Published private(set) var recoveryNotice: String?
    @Published private(set) var saveError: String?

    private let remembering: LauncherPathTemplatesRemembering

    init(remembering: LauncherPathTemplatesRemembering = LauncherPathTemplatesFileStore()) {
        self.remembering = remembering
        reload()
    }

    var pinnedCustomTemplates: [SavedPathTemplate] {
        customTemplates.filter(\.pinned)
    }

    var unpinnedCustomTemplates: [SavedPathTemplate] {
        customTemplates.filter { !$0.pinned }
    }

    func reload() {
        switch remembering.load() {
        case .missing:
            customTemplates = []
            loadWarning = nil
        case .loaded(let templates):
            customTemplates = templates
            loadWarning = nil
        case .malformed(let reason):
            customTemplates = []
            loadWarning = "Could not read PathTemplates.json, so only built-in presets are shown. \(reason)"
        }
    }

    @discardableResult
    func addCustomTemplate(
        name: String,
        template: FolderTemplate,
        pinned: Bool = false
    ) -> SavedPathTemplate? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            return nil
        }

        let entry = SavedPathTemplate(
            id: UUID(),
            name: trimmedName,
            template: template.canonicalString,
            pinned: pinned
        )
        var updated = customTemplates
        updated.append(entry)
        guard persist(updated) else {
            return nil
        }
        return entry
    }

    @discardableResult
    func duplicate(name: String, template: FolderTemplate) -> SavedPathTemplate? {
        let baseName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Custom Template"
            : name.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateName = nextAvailableCopyName(for: baseName)
        return addCustomTemplate(name: candidateName, template: template, pinned: false)
    }

    func renameTemplate(id: UUID, name: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty,
              let index = customTemplates.firstIndex(where: { $0.id == id }) else {
            return
        }
        var updated = customTemplates
        updated[index].name = trimmedName
        _ = persist(updated)
    }

    func updateTemplate(id: UUID, template: FolderTemplate) {
        guard let index = customTemplates.firstIndex(where: { $0.id == id }) else {
            return
        }
        var updated = customTemplates
        updated[index].template = template.canonicalString
        _ = persist(updated)
    }

    func togglePinned(id: UUID) {
        guard let index = customTemplates.firstIndex(where: { $0.id == id }) else {
            return
        }
        var updated = customTemplates
        updated[index].pinned.toggle()
        _ = persist(updated)
    }

    func deleteTemplate(id: UUID) {
        guard let index = customTemplates.firstIndex(where: { $0.id == id }) else {
            return
        }
        var updated = customTemplates
        updated.remove(at: index)
        _ = persist(updated)
    }

    func importTemplates(from data: Data) -> Int? {
        let imported: [SavedPathTemplate]
        do {
            imported = try LauncherPathTemplatesTransfer.decodeImportData(data)
        } catch {
            saveError = error.localizedDescription
            return nil
        }

        var updated = customTemplates
        for entry in imported {
            if let existingIndex = updated.firstIndex(where: { $0.id == entry.id }) {
                updated[existingIndex] = entry
            } else {
                updated.append(entry)
            }
        }

        guard persist(updated) else {
            return nil
        }
        return imported.count
    }

    func exportTemplatesData() -> Data? {
        do {
            saveError = nil
            return try LauncherPathTemplatesTransfer.exportData(templates: customTemplates)
        } catch {
            saveError = "Could not export path templates: \(error.localizedDescription)"
            return nil
        }
    }

    private func persist(_ templates: [SavedPathTemplate]) -> Bool {
        do {
            let movedAsideURL = try remembering.save(templates)
            customTemplates = templates
            saveError = nil
            if let movedAsideURL {
                loadWarning = nil
                recoveryNotice = "Backed up unreadable PathTemplates.json to \(movedAsideURL.lastPathComponent)."
            }
            return true
        } catch {
            saveError = "Could not save path templates: \(error.localizedDescription)"
            return false
        }
    }

    private func nextAvailableCopyName(for baseName: String) -> String {
        let existingNames = Set(customTemplates.map { $0.name.lowercased() })
        let firstCopy = "\(baseName) Copy"
        if !existingNames.contains(firstCopy.lowercased()) {
            return firstCopy
        }
        var suffix = 2
        while existingNames.contains("\(baseName) Copy \(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(baseName) Copy \(suffix)"
    }
}
