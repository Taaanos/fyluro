import SwiftUI

struct LauncherContentView: View {
    @StateObject private var viewModel: LauncherViewModel
    @State private var isFilmModeSheetPresented = false
    @State private var measuredContentHeight: CGFloat = 0
    @ObservedObject private var cameraCatalogStore: LauncherCameraCatalogStore
    private let windowCoordinator: LauncherMainWindowCoordinator?
    #if FYLURO_DEV_HOOKS
    @Environment(\.screenshotDriver) private var screenshotDriver
    #endif

    init(
        pathSchemeSettingsStore: LauncherPathSchemeSettingsStore? = nil,
        cameraCatalogStore: LauncherCameraCatalogStore? = nil,
        windowCoordinator: LauncherMainWindowCoordinator? = nil,
        userDefaults: UserDefaults = .standard,
        devHooksState: LauncherDevHooks.State = LauncherDevHooks.current(),
        appLogger: LauncherAppLogger = LauncherAppLogger()
    ) {
        let store = pathSchemeSettingsStore ?? LauncherPathSchemeSettingsStore(
            pathSchemeRemembering: LauncherPathSchemeMemory(userDefaults: userDefaults)
        )
        _viewModel = StateObject(
            wrappedValue: LauncherViewModel(
                pathSchemeSettingsStore: store,
                userDefaults: userDefaults,
                devHooksState: devHooksState,
                appLogger: appLogger
            )
        )
        _cameraCatalogStore = ObservedObject(
            wrappedValue: cameraCatalogStore ?? LauncherCameraCatalogStore(
                preference: LauncherCameraLabelsPreference(userDefaults: userDefaults)
            )
        )
        self.windowCoordinator = windowCoordinator
    }

    @MainActor
    init(
        viewModel: LauncherViewModel,
        cameraCatalogStore: LauncherCameraCatalogStore? = nil,
        windowCoordinator: LauncherMainWindowCoordinator? = nil
    ) {
        _viewModel = StateObject(wrappedValue: viewModel)
        _cameraCatalogStore = ObservedObject(wrappedValue: cameraCatalogStore ?? LauncherCameraCatalogStore())
        self.windowCoordinator = windowCoordinator
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch viewModel.uiState {
            case .idle, .ready:
                setupSection
            case .running:
                importingSection
            case .success:
                completeSection
            case .failure:
                failureSection
            }
        }
        .padding(18)
        .frame(width: LauncherWindowMetrics.idealWidth, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: LauncherContentHeightPreferenceKey.self, value: proxy.size.height)
            }
        )
        .task {
            viewModel.windowCoordinator = windowCoordinator
            #if FYLURO_DEV_HOOKS
            if let screenshotDriver, screenshotDriver.hasConfiguration {
                viewModel.hasPreparedLaunchDefaults = true
                screenshotDriver.registerMainViewModel(
                    viewModel,
                    setFilmModeSheetPresented: { isPresented in
                        isFilmModeSheetPresented = isPresented
                    }
                )
                screenshotDriver.startIfReady()
                return
            }
            #endif
            viewModel.prepareDefaultsOnLaunch()
        }
        .background(
            LauncherMainWindowAccessor(
                targetContentHeight: measuredContentHeight,
                windowSubtitle: viewModel.windowSubtitle
            ) { window in
                viewModel.windowCoordinator = windowCoordinator
                windowCoordinator?.register(nsWindow: window, importController: viewModel)
                #if FYLURO_DEV_HOOKS
                screenshotDriver?.registerMainWindow(window)
                #endif
            }
        )
        .onPreferenceChange(LauncherContentHeightPreferenceKey.self) { height in
            guard height > 0 else {
                return
            }
            measuredContentHeight = height
        }
        .onChange(of: viewModel.setupInventoryCameraEntries) { entries in
            cameraCatalogStore.updateDetectedCameras(from: entries)
        }
    }

    private var setupSection: some View {
        LauncherPaneLayout(spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                LauncherSetupRoutePanel(viewModel: viewModel)

                if !viewModel.sourcePath.isEmpty {
                    LauncherSourceInventoryPanel(viewModel: viewModel, cameraCatalogStore: cameraCatalogStore)
                } else {
                    LauncherEmptySourcePanel()
                }

                if let dropNotice = viewModel.setupDropNoticeText {
                    NoticeBanner(tone: .attention, text: dropNotice)
                }
            }
        } bottom: {
            VStack(alignment: .leading, spacing: 12) {
                if let summary = viewModel.filmModeSummaryText {
                    LauncherFilmModeSummaryRow(
                        summary: summary,
                        isDisabled: viewModel.isRunning,
                        onEdit: { isFilmModeSheetPresented = true },
                        onTurnOff: viewModel.disableFilmMode
                    )
                }

                if let dayNotice = viewModel.filmModeDayTokenNoticeText {
                    NoticeBanner(tone: .info, text: dayNotice)
                        .accessibilityIdentifier(LauncherAccessibilityID.setupFilmModeDayNotice)
                }

                Divider()

                HStack(alignment: .center, spacing: 12) {
                    if !viewModel.filmModeEnabled {
                        LauncherFilmModeButtonRow(
                            isDisabled: viewModel.isRunning,
                            onOpen: { isFilmModeSheetPresented = true }
                        )
                    }

                    Spacer(minLength: 12)

                    startImportButton
                }
            }
        }
        .sheet(isPresented: $isFilmModeSheetPresented) {
            LauncherFilmModeSheet(
                viewModel: viewModel,
                editing: viewModel.filmModeState.configuration
            )
        }
        .folderDropTarget(
            isEnabled: !viewModel.isRunning,
            cornerRadius: LauncherRadius.card,
            onDropURLs: viewModel.acceptDroppedSource
        )
    }

    private var startImportButton: some View {
        Button("Import", action: viewModel.startIngest)
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .keyboardShortcut(.defaultAction)
            .disabled(!viewModel.isImportReady)
            .fixedSize()
            .accessibilityIdentifier(LauncherAccessibilityID.setupImport)
    }

    private var importingSection: some View {
        LauncherPaneLayout(spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                LauncherImportRoutePanel(
                    sourceName: viewModel.importSourceDisplayName,
                    sourcePath: viewModel.importSourceDisplayPath,
                    destinationName: viewModel.importDestinationDisplayName,
                    destinationPath: viewModel.importDestinationDisplayPath,
                    status: .running
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text(viewModel.importingBodyTitle)
                        .font(.headline)

                    ProgressView(value: viewModel.importingProgressFraction)
                        .controlSize(.large)
                        .accessibilityIdentifier(LauncherAccessibilityID.importingProgress)

                    if viewModel.isImportScanPhase {
                        Text(viewModel.importingScanProgressText)
                            .font(.subheadline)

                        Text(viewModel.importingScanHeartbeatText)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text(viewModel.importingScanActivityText ?? " ")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityHidden(viewModel.importingScanActivityText == nil)
                    } else {
                        Text(viewModel.importingETAWithRateText)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)

                        // Reserve one caption line so the window height does not jump when the active file clears.
                        Text(viewModel.importingCurrentFileText ?? " ")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityHidden(viewModel.importingCurrentFileText == nil)
                    }
                }

                if !viewModel.isImportScanPhase && viewModel.shouldShowImportingThroughputToggle {
                    activityDisclosureSection(
                        isCompleted: false,
                        liveBytesPerSecond: viewModel.importingLiveBytesPerSecond
                    )
                }
            }
        } bottom: {
            VStack(alignment: .leading, spacing: 12) {
                Divider()

                HStack(alignment: .center, spacing: 12) {
                    Text(viewModel.importingPhaseDescription)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 12)

                    Button("Stop Import", action: viewModel.stopIngest)
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(!viewModel.isRunning)
                        .accessibilityIdentifier(LauncherAccessibilityID.importingStop)
                }
            }
        }
    }

    private var completeSection: some View {
        LauncherPaneLayout(spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                LauncherImportRoutePanel(
                    sourceName: viewModel.importSourceDisplayName,
                    sourcePath: viewModel.importSourceDisplayPath,
                    destinationName: viewModel.importDestinationDisplayName,
                    destinationPath: viewModel.importDestinationDisplayPath,
                    status: viewModel.resultRouteStatus,
                    onOpenSource: viewModel.canOpenSource ? { viewModel.openSource() } : nil
                )

                completionSummary

                completionEjectBanner

                if viewModel.hasThroughputTelemetry {
                    activityDisclosureSection(
                        isCompleted: true,
                        liveBytesPerSecond: nil
                    )
                }

                if viewModel.hasRecordedErrors {
                    NoticeBanner(tone: .attention, title: viewModel.completionWarningTitle) {
                        BoundedScrollContainer(
                            itemCount: viewModel.completionWarningEntries.count,
                            maxVisibleItems: LauncherWindowMetrics.maxVisibleCompletionWarningRows,
                            maxHeight: LauncherWindowMetrics.completionWarningListMaxHeight
                        ) {
                            completionWarningRows
                        }

                        Text("Check the receipt for full details.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        } bottom: {
            ResultActionBar(
                secondaryActions: completionSecondaryActions,
                primaryAction: completionPrimaryAction
            )
        }
    }

    private var completionWarningRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(viewModel.completionWarningEntries) { entry in
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(entry.message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func activityDisclosureSection(
        isCompleted: Bool,
        liveBytesPerSecond: Double?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                throughputToggleButton
                Spacer()
            }
            if viewModel.showThroughputGraph {
                LauncherThroughputGraphView(
                    tracker: viewModel.throughputTracker,
                    isCompleted: isCompleted,
                    liveBytesPerSecond: liveBytesPerSecond,
                    formattedTotalCopied: viewModel.formattedTotalCopiedBytes,
                    formattedTotalVerified: viewModel.formattedTotalVerifiedBytes,
                    formattedTotalChecked: viewModel.formattedTotalCheckedBytes
                )
            }
        }
    }

    private var throughputToggleButton: some View {
        LauncherDisclosureToggle(
            title: "Activity",
            systemImage: "waveform.path.ecg",
            isExpanded: viewModel.showThroughputGraph,
            accessibilityLabel: viewModel.showThroughputGraph ? "Hide import activity graph" : "Show import activity graph",
            accessibilityIdentifier: LauncherAccessibilityID.activityToggle
        ) {
            viewModel.showThroughputGraph.toggle()
        }
    }

    var completionPrimaryAction: ResultAction {
        Self.completionPrimaryAction(for: viewModel)
    }

    var completionSecondaryActions: [ResultAction] {
        Self.completionSecondaryActions(for: viewModel)
    }

    @MainActor
    static func completionPrimaryAction(for viewModel: LauncherViewModel) -> ResultAction {
        if viewModel.canOpenNewFinalMediaDirectories {
            return ResultAction(
                title: "Show in Finder",
                accessibilityIdentifier: LauncherAccessibilityID.completeShowInFinder,
                action: viewModel.openNewFinalMediaDirectories
            )
        }
        return importAnotherCardAction(
            for: viewModel,
            accessibilityIdentifier: LauncherAccessibilityID.completeImportAnotherCard
        )
    }

    @ViewBuilder
    private var completionEjectBanner: some View {
        switch viewModel.ejectState {
        case .ejected:
            NoticeBanner(
                tone: .success,
                icon: "eject.circle.fill",
                text: "Card ejected. Safe to remove."
            )
            .accessibilityIdentifier(LauncherAccessibilityID.completeEjectedNotice)
        case let .failed(_, volumeName, reason):
            NoticeBanner(
                tone: .attention,
                icon: "eject.circle",
                title: "Could not eject \(volumeName)"
            ) {
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text("The volume is still mounted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Retry Eject", action: viewModel.ejectSourceVolume)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityIdentifier(LauncherAccessibilityID.completeRetryEject)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(LauncherAccessibilityID.completeEjectFailureNotice)
        case .unavailable, .ready, .ejecting:
            EmptyView()
        }
    }

    @MainActor
    static func completionSecondaryActions(for viewModel: LauncherViewModel) -> [ResultAction] {
        var actions: [ResultAction] = []
        switch viewModel.ejectState {
        case .ready:
            actions.append(
                ResultAction(
                    title: "Eject Card",
                    accessibilityIdentifier: LauncherAccessibilityID.completeEjectCard,
                    action: viewModel.ejectSourceVolume
                )
            )
        case .ejecting:
            actions.append(
                ResultAction(
                    title: "Ejecting…",
                    isEnabled: false,
                    accessibilityIdentifier: LauncherAccessibilityID.completeEjectCard,
                    action: viewModel.ejectSourceVolume
                )
            )
        case .unavailable, .ejected, .failed:
            break
        }
        if viewModel.canOpenNewFinalMediaDirectories {
            actions.append(
                importAnotherCardAction(
                    for: viewModel,
                    accessibilityIdentifier: LauncherAccessibilityID.completeImportAnotherCard
                )
            )
        }
        return actions
    }

    @MainActor
    private static func importAnotherCardAction(
        for viewModel: LauncherViewModel,
        accessibilityIdentifier: String
    ) -> ResultAction {
        let ejectInProgress: Bool
        switch viewModel.ejectState {
        case .ejecting:
            ejectInProgress = true
        case .unavailable, .ready, .ejected, .failed:
            ejectInProgress = false
        }
        return ResultAction(
            title: "Import Another Card",
            isEnabled: !ejectInProgress,
            accessibilityIdentifier: accessibilityIdentifier,
            action: viewModel.importAnotherCard
        )
    }

    private var completionSummary: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(viewModel.completionSummaryTitle)
                        .font(.headline)
                    Text(viewModel.completionOutcomeText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    completionStatGrid

                    if let sidecarNote = viewModel.completionSidecarNoteText {
                        Text(sidecarNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let filmModeText = viewModel.completionFilmModeText {
                    Divider()
                    Label(filmModeText, systemImage: "film")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)

                    if let noticeText = viewModel.filmModeRawSkipNoticeText {
                        NoticeBanner(tone: .attention, text: noticeText)
                    }
                } else if let noticeText = viewModel.filmModeRawSkipNoticeText {
                    NoticeBanner(tone: .attention, text: noticeText)
                }

                if let hashChangedNotice = viewModel.libraryFileHashChangedNoticeText {
                    NoticeBanner(tone: .attention, text: hashChangedNotice)
                }

                HStack(alignment: .center, spacing: 10) {
                    Text(viewModel.completionReceiptText)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 8)

                    Button("Show Receipt", action: viewModel.openReceipt)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!viewModel.canOpenReceipt)
                        .fixedSize()
                        .accessibilityIdentifier(LauncherAccessibilityID.completeShowReceipt)
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var completionStatGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 12) {
            ForEach(Array(viewModel.completionStatRows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(row) { stat in
                        StatItem(title: stat.title, value: stat.value)
                    }
                }
            }
        }
    }

    private var failureSection: some View {
        LauncherPaneLayout(spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                LauncherImportRoutePanel(
                    sourceName: viewModel.importSourceDisplayName,
                    sourcePath: viewModel.importSourceDisplayPath,
                    destinationName: viewModel.importDestinationDisplayName,
                    destinationPath: viewModel.importDestinationDisplayPath,
                    status: viewModel.resultRouteStatus,
                    onOpenSource: viewModel.canOpenSource ? { viewModel.openSource() } : nil
                )

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(viewModel.failureSummaryTitle)
                                .font(.headline)

                            Text(viewModel.failureMessage)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                // Let the message wrap. Without this the window is sized for one line and cuts the text.
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)

                            if let safetyNote = viewModel.failureSafetyNoteText {
                                Text(safetyNote)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        if let evidenceText = viewModel.failureEvidenceText {
                            Divider()

                            HStack(alignment: .center, spacing: 8) {
                                Text(evidenceText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                Spacer(minLength: 8)

                                ForEach(failureEvidenceActions) { item in
                                    Button(item.title, action: item.action)
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .fixedSize()
                                        .optionalAccessibilityIdentifier(item.accessibilityIdentifier)
                                }
                            }
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if viewModel.hasThroughputTelemetry {
                    activityDisclosureSection(
                        isCompleted: true,
                        liveBytesPerSecond: nil
                    )
                }
            }
        } bottom: {
            ResultActionBar(
                secondaryActions: failureSecondaryActions,
                primaryAction: failurePrimaryAction
            )
        }
    }

    var failureEvidenceActions: [ResultAction] {
        Self.failureEvidenceActions(for: viewModel)
    }

    var failurePrimaryAction: ResultAction {
        Self.failurePrimaryAction(for: viewModel)
    }

    var failureSecondaryActions: [ResultAction] {
        Self.failureSecondaryActions(for: viewModel)
    }

    @MainActor
    static func failureEvidenceActions(for viewModel: LauncherViewModel) -> [ResultAction] {
        var actions: [ResultAction] = []
        if viewModel.canOpenStagingFolder {
            actions.append(
                ResultAction(
                    title: "Show Staging",
                    accessibilityIdentifier: LauncherAccessibilityID.failureShowStaging,
                    action: viewModel.openStagingFolder
                )
            )
        }
        if viewModel.canOpenReceipt {
            actions.append(
                ResultAction(
                    title: "Show Receipt",
                    accessibilityIdentifier: LauncherAccessibilityID.failureShowReceipt,
                    action: viewModel.openReceipt
                )
            )
        }
        return actions
    }

    @MainActor
    static func failurePrimaryAction(for viewModel: LauncherViewModel) -> ResultAction {
        ResultAction(
            title: "Back to Setup",
            accessibilityIdentifier: LauncherAccessibilityID.failureBackToSetup,
            action: viewModel.returnToSetup
        )
    }

    @MainActor
    static func failureSecondaryActions(for viewModel: LauncherViewModel) -> [ResultAction] {
        var actions: [ResultAction] = []
        if viewModel.canOpenDestination {
            actions.append(
                ResultAction(
                    title: "Show Destination",
                    accessibilityIdentifier: LauncherAccessibilityID.failureShowDestination,
                    action: viewModel.openDestination
                )
            )
        }
        actions.append(
            importAnotherCardAction(
                for: viewModel,
                accessibilityIdentifier: LauncherAccessibilityID.failureImportAnotherCard
            )
        )
        return actions
    }
}

private struct LauncherPaneLayout<Top: View, Bottom: View>: View {
    let spacing: CGFloat
    @ViewBuilder let top: Top
    @ViewBuilder let bottom: Bottom

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            top
                .fixedSize(horizontal: false, vertical: true)
            bottom
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LauncherContentHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
