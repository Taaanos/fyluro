import FyluroCore
import SwiftUI

struct LauncherSetupRoutePanel: View {
    @ObservedObject var viewModel: LauncherViewModel
    @ObservedObject var pathSchemeSettingsStore: LauncherPathSchemeSettingsStore
    @ObservedObject var pathTemplatesStore: LauncherPathTemplatesStore

    @MainActor
    init(
        viewModel: LauncherViewModel,
        pathTemplatesStore: LauncherPathTemplatesStore? = nil
    ) {
        self.viewModel = viewModel
        self.pathSchemeSettingsStore = viewModel.pathSchemeSettingsStore
        self.pathTemplatesStore = pathTemplatesStore ?? viewModel.pathTemplatesStore
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                horizontalRoute

                Divider()

                folderLayoutRow

                if let routeError = viewModel.setupRouteErrorText {
                    NoticeBanner(tone: .error, text: routeError)
                }

                if let spaceWarningText = viewModel.destinationSpaceWarningText {
                    NoticeBanner(
                        tone: viewModel.destinationSpaceWarningTone,
                        title: viewModel.destinationSpaceWarningTitle,
                        text: spaceWarningText
                    ) {
                        if viewModel.isDestinationSpaceBlocking {
                            Button("Import Anyway", action: viewModel.acceptDestinationSpaceOverride)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .padding(.top, 2)
                                .accessibilityIdentifier(LauncherAccessibilityID.setupImportAnyway)
                        }
                    }
                }

                if let schemeBanner = viewModel.destinationPathSchemeBanner {
                    NoticeBanner(
                        tone: schemeBanner.tone,
                        title: schemeBanner.title,
                        text: schemeBanner.text
                    ) {
                        pathSchemeBannerActions(schemeBanner.actions)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var horizontalRoute: some View {
        HStack(alignment: .center, spacing: 12) {
            sourceEndpoint
            routeArrow(symbolName: "arrow.right")
            destinationEndpoint
        }
    }

    private enum SetupTemplateSelection: Hashable {
        case archiveOverride
        case builtIn(String)
        case custom(UUID)
        case unsavedCustom
    }

    private var currentTemplateSelection: SetupTemplateSelection {
        if viewModel.destinationPathSchemeState.effectiveRunPathSchemeOverride != nil {
            return .archiveOverride
        }
        let appliedTemplate = pathSchemeSettingsStore.appliedConfiguration.template
        if let customMatch = pathTemplatesStore.customTemplates.first(where: { $0.parsedTemplate == appliedTemplate }) {
            return .custom(customMatch.id)
        }
        if let builtInMatch = BuiltInPathPreset.matching(template: appliedTemplate) {
            return .builtIn(builtInMatch.id)
        }
        return .unsavedCustom
    }

    private var templateSelectionBinding: Binding<SetupTemplateSelection> {
        Binding(
            get: { currentTemplateSelection },
            set: { selection in
                switch selection {
                case .builtIn(let id):
                    if let preset = BuiltInPathPreset.all.first(where: { $0.id == id }) {
                        viewModel.selectSetupTemplate(preset.template)
                    }
                case .custom(let id):
                    if let custom = pathTemplatesStore.customTemplates.first(where: { $0.id == id }),
                       let parsed = custom.parsedTemplate {
                        viewModel.selectSetupTemplate(parsed)
                    }
                case .archiveOverride, .unsavedCustom:
                    break
                }
            }
        )
    }

    private var folderLayoutRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Folder Layout")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            Picker("Folder Layout", selection: templateSelectionBinding) {
                if let archiveOverride = viewModel.destinationPathSchemeState.effectiveRunPathSchemeOverride {
                    Text("Archive's Scheme (\(archiveOverride.displayLabel))")
                        .tag(SetupTemplateSelection.archiveOverride)
                }

                if !pathTemplatesStore.pinnedCustomTemplates.isEmpty {
                    Section("Pinned") {
                        ForEach(pathTemplatesStore.pinnedCustomTemplates) { entry in
                            Text(entry.name)
                                .tag(SetupTemplateSelection.custom(entry.id))
                        }
                    }
                }

                Section("Built-in") {
                    ForEach(BuiltInPathPreset.all) { preset in
                        Text(preset.name)
                            .tag(SetupTemplateSelection.builtIn(preset.id))
                    }
                }

                if !pathTemplatesStore.unpinnedCustomTemplates.isEmpty {
                    Section("Custom") {
                        ForEach(pathTemplatesStore.unpinnedCustomTemplates) { entry in
                            Text(entry.name)
                                .tag(SetupTemplateSelection.custom(entry.id))
                        }
                    }
                }

                if currentTemplateSelection == .unsavedCustom {
                    Text(pathSchemeSettingsStore.appliedConfiguration.template.displayLabel)
                        .tag(SetupTemplateSelection.unsavedCustom)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 320, alignment: .trailing)
            .disabled(viewModel.isRunning)
            .accessibilityLabel("Folder layout template")
            .accessibilityIdentifier(LauncherAccessibilityID.setupTemplatePicker)
        }
    }

    var sourceButtonTitle: String {
        viewModel.sourcePath.isEmpty ? "Choose…" : "Change…"
    }

    var destinationButtonTitle: String {
        viewModel.destinationPath.isEmpty ? "Choose…" : "Change…"
    }

    private var sourceEndpoint: some View {
        LauncherSetupEndpoint(
            systemImage: "externaldrive",
            title: "Source",
            name: viewModel.sourcePath.isEmpty ? "Choose source" : viewModel.importSourceDisplayName,
            path: viewModel.sourcePath.isEmpty ? "No folder selected" : viewModel.importSourceDisplayPath,
            buttonTitle: sourceButtonTitle,
            buttonAccessibilityLabel: viewModel.sourcePath.isEmpty ? "Choose source folder" : "Change source folder",
            buttonAccessibilityIdentifier: LauncherAccessibilityID.setupChooseSource,
            isEnabled: !viewModel.isRunning,
            action: viewModel.pickSourcePath
        )
    }

    private var destinationEndpoint: some View {
        LauncherSetupEndpoint(
            systemImage: "folder",
            title: "Destination",
            name: viewModel.destinationPath.isEmpty ? "Choose destination" : viewModel.importDestinationDisplayName,
            path: viewModel.destinationPath.isEmpty ? "No folder selected" : viewModel.importDestinationDisplayPath,
            detail: viewModel.destinationFreeSpaceRowText,
            buttonTitle: destinationButtonTitle,
            buttonAccessibilityLabel: viewModel.destinationPath.isEmpty ? "Choose destination folder" : "Change destination folder",
            buttonAccessibilityIdentifier: LauncherAccessibilityID.setupChooseDestination,
            isEnabled: !viewModel.isRunning,
            action: viewModel.pickDestinationPath
        )
    }

    private func routeArrow(symbolName: String) -> some View {
        Image(systemName: symbolName)
            .font(.system(size: 28, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(minWidth: 56)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func pathSchemeBannerActions(_ actions: LauncherPathSchemeBannerActions) -> some View {
        switch actions {
        case .chooseMismatch(let canUseArchiveScheme):
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    mismatchActionButtons(canUseArchiveScheme: canUseArchiveScheme)
                }
                VStack(alignment: .leading, spacing: 6) {
                    mismatchActionButtons(canUseArchiveScheme: canUseArchiveScheme)
                }
            }
            .padding(.top, 2)
        case .changeChoice:
            Button("Change", action: viewModel.resetPathSchemeResolution)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 2)
                .accessibilityIdentifier(LauncherAccessibilityID.setupResetPathSchemeChoice)
        case .continueUnreadable:
            Button("Continue Anyway", action: viewModel.acceptUnreadableReceiptsOverrideForCurrentRun)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 2)
                .accessibilityIdentifier(LauncherAccessibilityID.setupContinueUnreadableReceipts)
        case .cancelUnreadableOverride:
            Button("Cancel Override", action: viewModel.resetPathSchemeResolution)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 2)
                .accessibilityIdentifier(LauncherAccessibilityID.setupResetPathSchemeChoice)
        }
    }

    @ViewBuilder
    private func mismatchActionButtons(canUseArchiveScheme: Bool) -> some View {
        if canUseArchiveScheme {
            Button("Use Archive's Scheme", action: viewModel.acceptArchivePathSchemeForCurrentRun)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Use archive's scheme for this import")
                .accessibilityIdentifier(LauncherAccessibilityID.setupUseArchivePathScheme)
        }
        Button("Keep My Scheme", action: viewModel.acceptSettingsPathSchemeOverrideForCurrentRun)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("Keep my scheme for this import")
            .accessibilityIdentifier(LauncherAccessibilityID.setupKeepSettingsPathScheme)
    }
}

struct LauncherSetupEndpoint: View {
    let systemImage: String
    let title: String
    let name: String
    let path: String
    var detail: String? = nil
    let buttonTitle: String
    var buttonAccessibilityLabel: String? = nil
    var buttonAccessibilityIdentifier: String? = nil
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LauncherImportRouteEndpoint(
                title: title,
                systemImage: systemImage,
                name: name,
                path: path
            )

            HStack(alignment: .center, spacing: 8) {
                Button(buttonTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(!isEnabled)
                    .accessibilityLabel(buttonAccessibilityLabel ?? buttonTitle)
                    .optionalAccessibilityIdentifier(buttonAccessibilityIdentifier)

                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.leading, 44)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

struct LauncherSourceInventoryPanel: View {
    @ObservedObject var viewModel: LauncherViewModel
    @ObservedObject var cameraCatalogStore: LauncherCameraCatalogStore
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                if viewModel.setupEmptySourceMessage == nil {
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: "viewfinder")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)

                        Text("Scan Preview")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Spacer(minLength: 12)

                        if viewModel.isSourceScanning {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }

                inventoryContent
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var inventoryContent: some View {
        if let summary = viewModel.setupInventory {
            VStack(alignment: .leading, spacing: 12) {
                if viewModel.setupEmptySourceMessage != nil {
                    emptyMediaView

                    if let errorText = summary.scanErrorText {
                        NoticeBanner(tone: .error, text: errorText)
                    }

                    if let warningText = summary.scanWarningText {
                        NoticeBanner(tone: .attention, text: warningText)
                    }
                } else {
                    statGrid(summary)

                    if let errorText = summary.scanErrorText {
                        NoticeBanner(tone: .error, text: errorText)
                    }

                    if let warningText = summary.scanWarningText {
                        NoticeBanner(tone: .attention, text: warningText)
                    }

                    if let unsortedWarning = summary.unsortedWarningText {
                        NoticeBanner(tone: .attention, text: unsortedWarning)
                    }

                    if !viewModel.setupInventoryCameraEntries.isEmpty {
                        Divider()
                        cameraList
                    }

                    if viewModel.showsPlannedFolderTreeDisclosure {
                        Divider()
                        plannedFolderTreeSection
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if viewModel.isSourceScanFailed {
            NoticeBanner(tone: .error, text: viewModel.setupInventoryPlaceholderText)
        } else {
            Text(viewModel.setupInventoryPlaceholderText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var emptyMediaView: some View {
        if #available(macOS 14.0, *) {
            ContentUnavailableView(
                "No Supported Media Found",
                systemImage: "photo.on.rectangle.angled",
                description: Text("This folder does not contain photos, videos, or audio files that \(AppBrand.name) can import.")
            )
            .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(.secondary)
                Text("No Supported Media Found")
                    .font(.headline)
                Text("This folder does not contain photos, videos, or audio files that \(AppBrand.name) can import.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
    }

    private func statGrid(_ summary: LauncherSourceScopeSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 10) {
                    StatItem(title: "Photos", value: "\(summary.photoCount)")
                    StatItem(title: "Videos", value: "\(summary.videoCount)")
                    if summary.audioCount > 0 {
                        StatItem(title: "Audio", value: "\(summary.audioCount)")
                    }
                    StatItem(title: "Cameras", value: "\(summary.detectedCameraCount)")
                    StatItem(title: "Size", value: viewModel.setupInventorySizeText)
                }

                if let sidecarNote = viewModel.setupInventorySidecarNoteText {
                    Text(sidecarNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let dateRangeText = viewModel.setupInventoryCaptureDateRangeText {
                StatItem(title: "Dates", value: dateRangeText)
            }
        }
    }

    private var cameraList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Camera Inventory")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            // A ScrollView always takes its full height. So a short list is a plain stack,
            // and only a long list scrolls inside a fixed height.
            if viewModel.setupInventoryCameraEntries.count > LauncherWindowMetrics.maxVisibleCameraRows {
                // The scrollbar draws over the content. Space on the right keeps it off the counts.
                ScrollView(.vertical) { cameraRows.padding(.trailing, 14) }
                    .frame(height: LauncherWindowMetrics.cameraInventoryMaxHeight)
            } else {
                cameraRows
            }
        }
    }

    private var cameraRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(viewModel.setupInventoryCameraEntries) { entry in
                let row = LauncherCameraInventoryRowPresentation.make(
                    for: entry,
                    catalogStore: cameraCatalogStore
                )
                HStack(spacing: 12) {
                    rowLabel(for: row)
                        .font(.subheadline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer()
                    Text("\(entry.fileCount)")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var plannedFolderTreeSection: some View {
        let isExpanded = viewModel.plannedFolderTreeDisclosure == .expanded
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(action: viewModel.togglePlannedFolderTree) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 10)
                        Image(systemName: "folder")
                            .font(.caption)
                        Text("Planned Folder Tree")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Hide planned folder tree" : "Show planned folder tree")
                .accessibilityIdentifier(LauncherAccessibilityID.setupPlannedFolderTreeToggle)

                Spacer()
            }

            if isExpanded {
                plannedFolderTreeContent
            }
        }
    }

    @ViewBuilder
    private var plannedFolderTreeContent: some View {
        switch viewModel.plannedFolderTreeState {
        case .idle:
            Text("Planned folder preview is unavailable until scan finishes.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .computing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Computing planned folders…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .ready(let tree):
            VStack(alignment: .leading, spacing: 6) {
                plannedTreeSummaryLine(tree)

                if tree.rows.count > LauncherWindowMetrics.maxVisiblePlannedTreeRows {
                    ScrollView(.vertical) {
                        plannedTreeRows(tree)
                            .padding(.trailing, 14)
                    }
                    .frame(height: LauncherWindowMetrics.plannedFolderTreeMaxHeight)
                } else {
                    plannedTreeRows(tree)
                }
            }
        }
    }

    private func plannedTreeSummaryLine(_ tree: LauncherPlannedFolderTree) -> some View {
        let fileNoun = tree.totalFileCount == 1 ? "file" : "files"
        return HStack(spacing: 6) {
            Text("\(tree.totalFileCount) \(fileNoun) • \(viewModel.formattedBytes(tree.totalBytes))")
                .font(.caption)
                .foregroundStyle(.secondary)

            if tree.renamedCount > 0 {
                Text("\(tree.renamedCount) renamed (-1)")
                    .font(.caption)
                    .foregroundStyle(LauncherTone.attention.color)
            }

            if tree.duplicateCount > 0 {
                Text("\(tree.duplicateCount) skipped")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
    }

    private func plannedTreeRows(_ tree: LauncherPlannedFolderTree) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(tree.rows) { row in
                plannedTreeRow(row)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func plannedTreeRow(_ row: LauncherPlannedFolderTreeRow) -> some View {
        HStack(spacing: 6) {
            switch row.kind {
            case .folder(let fileCount, let totalBytes, let renamedCount, let duplicateCount):
                Image(systemName: "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(row.name)
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                folderMetaText(
                    fileCount: fileCount,
                    totalBytes: totalBytes,
                    renamedCount: renamedCount,
                    duplicateCount: duplicateCount
                )
            case .file(let symbolName, let sizeBytes, let outcome):
                Image(systemName: symbolName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(row.name)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(outcome == .duplicate ? .tertiary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                fileOutcomeBadge(outcome)
                Spacer(minLength: 8)
                Text(viewModel.formattedBytes(sizeBytes))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            case .overflow(let remainingCount):
                Text("… and \(remainingCount) more")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, CGFloat(row.depth) * 14)
    }

    private func folderMetaText(
        fileCount: Int,
        totalBytes: Int64,
        renamedCount: Int,
        duplicateCount: Int
    ) -> some View {
        var parts = ["\(fileCount) • \(viewModel.formattedBytes(totalBytes))"]
        if renamedCount > 0 {
            parts.append("\(renamedCount) -1")
        }
        if duplicateCount > 0 {
            parts.append("\(duplicateCount) skipped")
        }
        return Text(parts.joined(separator: " · "))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(renamedCount > 0 ? LauncherTone.attention.color : .secondary)
            .fixedSize()
    }

    @ViewBuilder
    private func fileOutcomeBadge(_ outcome: LauncherPlannedFolderTreeRow.FileOutcome) -> some View {
        switch outcome {
        case .new:
            EmptyView()
        case .renamed:
            Text("-1 rename")
                .font(.caption2.weight(.medium))
                .foregroundStyle(LauncherTone.attention.color)
                .fixedSize()
        case .duplicate:
            Text("Duplicate")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }

    private func rowLabel(for row: LauncherCameraInventoryRowPresentation) -> Text {
        if let folderSuffix = row.folderSuffix {
            return Text(row.primary) + Text(" (\(folderSuffix))").foregroundColor(.secondary)
        }
        return Text(row.primary)
    }
}

struct LauncherCameraInventoryRowPresentation: Equatable {
    let primary: String
    let folderSuffix: String?

    /// Shows the raw model code from metadata when the scan folder matches either
    /// the active catalog folder or the normalized model code itself. A label saved
    /// or removed after the scan does not rewrite an old scan's row until rescan.
    @MainActor
    static func make(
        for entry: LauncherSourceCameraSummary,
        catalogStore: LauncherCameraCatalogStore
    ) -> LauncherCameraInventoryRowPresentation {
        guard let code = entry.rawModelCode else {
            return LauncherCameraInventoryRowPresentation(primary: entry.displayLabel, folderSuffix: nil)
        }
        if let name = catalogStore.name(forCode: code),
           let folder = catalogStore.folderLabel(forName: name),
           folder == entry.label {
            return LauncherCameraInventoryRowPresentation(primary: code, folderSuffix: folder)
        }
        if CameraLabeler.folderLabel(forCatalogName: code) == entry.label {
            return LauncherCameraInventoryRowPresentation(primary: code, folderSuffix: nil)
        }
        return LauncherCameraInventoryRowPresentation(primary: entry.displayLabel, folderSuffix: nil)
    }
}

struct LauncherEmptySourcePanel: View {
    var body: some View {
        GroupBox {
            Group {
                if #available(macOS 14.0, *) {
                    ContentUnavailableView(
                        "No Source Selected",
                        systemImage: "sdcard",
                        description: Text("Insert a memory card, drag a folder here, or choose a source to preview files.")
                    )
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "sdcard")
                            .font(.system(size: 28, weight: .regular))
                            .foregroundStyle(.secondary)
                        Text("No Source Selected")
                            .font(.headline)
                        Text("Insert a memory card, drag a folder here, or choose a source to preview files.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity)
        }
    }
}
