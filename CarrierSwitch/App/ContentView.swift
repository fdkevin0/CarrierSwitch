import CarrierSwitchCore
import SwiftUI

struct ContentView: View {
    @Environment(CarrierSwitchModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var pendingSwitchTarget: CarrierTarget?
    @State private var showFolderPicker = false

    private enum ScreenState: Equatable {
        case loading
        case ready
        case unavailable
    }

    private var screenState: ScreenState {
        guard let status = model.status else {
            return .loading
        }
        return status.accessReady ? .ready : .unavailable
    }

    var body: some View {
        @Bindable var bindable = model

        NavigationStack {
            Group {
                if let status = model.status {
                    if status.accessReady {
                        readyForm(status: status)
                            .transition(.opacity)
                    } else {
                        accessUnavailableView(status: status)
                            .transition(.opacity)
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: screenState)
            .navigationTitle(Text(verbatim: "CarrierSwitch"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        Label(.diagTitle, systemImage: "info.circle")
                    }
                    .accessibilityIdentifier(AccessibilityID.diagnosticsButton)
                }
            }
        }
        .transferFolderImporter(isPresented: $showFolderPicker, model: model)
        .alert(
            .confirmSwitchTitle,
            isPresented: .isPresent($pendingSwitchTarget),
            presenting: pendingSwitchTarget
        ) { target in
            Button(.actionCancel, role: .cancel) {}
            Button(.actionSwitch) {
                Task { await model.performSwitch(to: target) }
            }
        } message: { target in
            Text(model.switchConfirmationMessage(for: target))
        }
        .alert(
            model.alert?.title ?? "",
            isPresented: .isPresent($bindable.alert),
            presenting: model.alert
        ) { _ in
            Button(.actionOk, role: .cancel) {}
        } message: { alert in
            Text(alert.message)
        }
        .sheet(item: $bindable.operationSummary) { summary in
            OperationSummaryView(summary: summary)
        }
        .sensoryFeedback(trigger: model.feedbackEvent) { _, event in
            switch event?.kind {
            case .success:
                return .success
            case .error:
                return .error
            case .selection:
                return .selection
            case nil:
                return nil
            }
        }
        .onAppear {
            model.start()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, model.status != nil {
                Task { await model.refresh() }
            }
        }
    }

    private func accessUnavailableView(status: WorkspaceStatus) -> some View {
        ContentUnavailableView {
            Label(
                status.directoryExists
                    ? String(localized: .accessRequiredTitle)
                    : String(localized: .accessMissingTitle),
                systemImage: status.directoryExists ? "folder.badge.questionmark" : "simcard"
            )
        } description: {
            VStack(spacing: 8) {
                Text(
                    status.directoryExists
                        ? String(localized: .accessRequiredDescription)
                        : String(localized: .accessMissingDescription)
                )
                if let error = model.statusAccessErrorText {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        } actions: {
            if status.directoryExists {
                VStack(spacing: 12) {
                    Button {
                        showFolderPicker = true
                    } label: {
                        Label(.actionChooseFolder, systemImage: "folder")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier(AccessibilityID.chooseFolderButton)

                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Label(model.isRefreshing ? .actionChecking : .actionRetry, systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isRefreshing)
                    .accessibilityIdentifier(AccessibilityID.retryAccessButton)
                }
            } else {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label(model.isRefreshing ? .actionChecking : .actionRetry, systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(model.isRefreshing)
                .accessibilityIdentifier(AccessibilityID.retryAccessButton)
            }
        }
    }

    private func readyForm(status: WorkspaceStatus) -> some View {
        @Bindable var bindable = model

        return Form {
            Section {
                Picker(
                    .commonSim,
                    selection: Binding(
                        get: { model.selectedSlot },
                        set: { model.selectSlot($0) }
                    )
                ) {
                    ForEach(CarrierSlot.allCases) { slot in
                        Text(slot.title).tag(slot)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(model.isWorking)
                .accessibilityIdentifier(AccessibilityID.slotPicker)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                slotDetectionFooter
            }

            Section {
                if !model.isLinkHealthy {
                    Label {
                        Text(status.linkState.localizedTitle)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                } else if case .custom(let name) = model.currentDescriptor {
                    targetLabel(
                        name,
                        model.currentDescriptor.code,
                        active: true,
                        working: false
                    )
                }

                ForEach(CarrierTarget.allCases) { target in
                    let active = model.currentTarget == target
                    Button {
                        if model.canSwitch(to: target) {
                            pendingSwitchTarget = target
                        }
                    } label: {
                        targetLabel(
                            target.title,
                            "\(target.code) · \(target.subtitle)",
                            active: active,
                            working: model.switchingTarget == target
                        )
                    }
                    .disabled(!active && !model.canSwitch(to: target))
                    .accessibilityIdentifier(AccessibilityID.targetRow(target.rawValue))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            } header: {
                Text(.homeSectionCarrierBundle)
            } footer: {
                Text(.commonRestartNotice)
            }

            Section {
                Toggle(
                    isOn: Binding(
                        get: { model.isDirectoryLocked },
                        set: { locked in
                            Task { await model.setBundleLinksLocked(locked) }
                        }
                    )
                ) {
                    VStack(alignment: .leading) {
                        Text(.homeLockDirectory)
                        Text(status.directoryModeString)
                            .font(.caption.monospaced())
                            .foregroundStyle(status.directoryLocked ? Color.orange : Color.secondary)
                            .contentTransition(.numericText())
                            .animation(.snappy(duration: 0.25), value: status.directoryModeString)
                            .accessibilityIdentifier(AccessibilityID.directoryModeLabel)
                    }
                }
                .disabled(model.isWorking || model.isRefreshing)
                .accessibilityIdentifier(AccessibilityID.lockDirectoryToggle)

                Toggle(.homeLockAfterSwitch, isOn: $bindable.lockAfterSwitch)
                    .disabled(model.isWorking)
            } header: {
                Text(.homeSectionDirectoryProtection)
            } footer: {
                Text(.homeDirectoryProtectionFooter)
            }

            Section {
                NavigationLink {
                    AllBackupsView()
                } label: {
                    LabeledContent {
                        Text("\(model.backups.count)")
                            .contentTransition(.numericText())
                            .animation(.snappy(duration: 0.25), value: model.backups.count)
                    } label: {
                        Text(.backupsTitle)
                        if let active = model.activeBackup {
                            let summary = CarrierDescriptor.describe(active.target).summary
                            let date = model.backupCreatedDate(for: active)
                                .formatted(.dateTime.month().day().hour().minute())
                            Text(verbatim: "\(summary) · \(date)")
                        }
                    }
                }
                .accessibilityIdentifier(AccessibilityID.allBackupsLink)
            }
        }
        .refreshable {
            await model.refresh()
        }
    }

    @ViewBuilder
    private var slotDetectionFooter: some View {
        let detectedOther = model.autoDetectedSlot.flatMap { $0 != model.selectedSlot ? $0 : nil }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(model.autoDetectionMessage)
                if let detected = detectedOther {
                    Spacer(minLength: 8)
                    useDataSimButton(for: detected)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(model.autoDetectionMessage)
                if let detected = detectedOther {
                    useDataSimButton(for: detected)
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: detectedOther)
    }

    private func useDataSimButton(for slot: CarrierSlot) -> some View {
        Button(.actionUseDataSim) {
            model.selectSlot(slot)
        }
        .font(.footnote)
        .accessibilityIdentifier(AccessibilityID.useDataSlotButton)
    }

    private func targetLabel(_ title: String, _ subtitle: String, active: Bool, working: Bool) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(title)
                    .foregroundStyle(.primary)
                Text(verbatim: subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Group {
                if working {
                    ProgressView()
                        .transition(.scale.combined(with: .opacity))
                } else if active {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.accentColor)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: active)
            .animation(.snappy(duration: 0.25), value: working)
        }
        .contentShape(Rectangle())
    }
}
