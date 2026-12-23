import SwiftUI
import UniformTypeIdentifiers

extension View {
    func carrierFolderImporter(isPresented: Binding<Bool>, model: CarrierSwitchModel) -> some View {
        fileImporter(
            isPresented: isPresented,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { model.setCarrierFolder(url) }
            case .failure(let error) where (error as NSError).code != NSUserCancelledError:
                model.alert = ModelAlert(
                    title: String(localized: .unableToOpenFolderPicker),
                    message: error.localizedDescription
                )
            default:
                break
            }
        }
    }
}

struct ContentView: View {
    @Environment(CarrierSwitchModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var pendingSwitchTarget: CarrierTarget?
    @State private var showFolderPicker = false

    var body: some View {
        @Bindable var bindableModel = model

        NavigationStack {
            content
                .navigationTitle(Text(verbatim: "CarrierSwitch"))
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            DiagnosticsView()
                        } label: {
                            Label(.diagnostics, systemImage: "info.circle")
                        }
                        .accessibilityIdentifier(AccessibilityID.diagnosticsButton)
                    }
                }
        }
        .carrierFolderImporter(isPresented: $showFolderPicker, model: model)
        .alert(
            .switchCarrierBundle,
            isPresented: Binding(
                get: { pendingSwitchTarget != nil },
                set: { if !$0 { pendingSwitchTarget = nil } }
            ),
            presenting: pendingSwitchTarget
        ) { target in
            Button(.cancel, role: .cancel) {}
            Button(.switch) { model.performSwitch(to: target) }
        } message: { target in
            Text(model.switchConfirmationMessage(for: target))
        }
        .alert(
            model.alert?.title ?? "",
            isPresented: Binding(
                get: { model.alert != nil },
                set: { if !$0 { model.alert = nil } }
            ),
            presenting: model.alert
        ) { _ in
            Button(.ok, role: .cancel) {}
        } message: { alert in
            Text(alert.message)
        }
        .sheet(item: $bindableModel.operationSummary) { summary in
            OperationSummaryView(summary: summary)
        }
        .sensoryFeedback(trigger: model.feedbackEvent) { _, event in
            switch event {
            case .success: .success
            case .error: .error
            case .selection: .selection
            case nil: nil
            }
        }
        .onAppear { model.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refresh() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let status = model.status {
            if status.accessReady {
                readyForm(status: status)
            } else {
                accessUnavailableView(status: status)
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func accessUnavailableView(status: WorkspaceStatus) -> some View {
        ContentUnavailableView {
            Label(
                model.accessBannerTitle,
                systemImage: status.directoryExists ? "folder.badge.questionmark" : "simcard"
            )
        } description: {
            VStack(spacing: 8) {
                Text(model.accessBannerMessage)
                if let error = model.statusAccessErrorText {
                    Text(error)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        } actions: {
            if status.directoryExists {
                Button {
                    showFolderPicker = true
                } label: {
                    Label(.chooseFolder, systemImage: "folder")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(AccessibilityID.chooseFolderButton)
            }

            Button {
                model.refresh()
            } label: {
                Label(model.isRefreshing ? .checking : .retry, systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(model.isRefreshing)
            .accessibilityIdentifier(AccessibilityID.retryAccessButton)
        }
    }

    private func readyForm(status: WorkspaceStatus) -> some View {
        Form {
            slotScopeSection
            carrierBundleSection(status: status)
            protectionSection(status: status)
            backupsSection
        }
        .refreshable {
            await model.refreshNow()
        }
    }

    private var slotScopeSection: some View {
        Section {
            Picker(
                .sim,
                selection: Binding(get: { model.selectedSlot }, set: { model.selectSlot($0) })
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
            HStack {
                Text(model.autoDetectionMessage)
                    .accessibilityIdentifier(AccessibilityID.autoDetectionMessage)
                if let detected = model.autoDetectedSlot, detected != model.selectedSlot {
                    Spacer()
                    Button(.useDataSim) { model.selectSlot(detected) }
                        .font(.footnote)
                        .accessibilityIdentifier(AccessibilityID.useDataSlotButton)
                }
            }
        }
    }

    private func carrierBundleSection(status: WorkspaceStatus) -> some View {
        Section {
            if !model.isLinkHealthy {
                Label {
                    Text(CarrierSwitchModel.linkKindText(status.linkKind))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } else if model.currentTarget == nil, model.currentDescriptor.isKnown {
                HStack {
                    VStack(alignment: .leading) {
                        Text(model.currentDescriptor.fullName)
                        Text(model.currentDescriptor.code)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.accentColor)
                }
            }

            ForEach(CarrierTarget.allCases) { target in
                targetRow(target)
            }
        } header: {
            Text(.carrierBundle)
        } footer: {
            Text(.restartIPhoneToApplyChanges)
        }
    }

    private func targetRow(_ target: CarrierTarget) -> some View {
        let isActive = model.currentTarget == target
        let isSwitching = model.switchingTarget == target

        return Button {
            if model.canSwitch(to: target) {
                pendingSwitchTarget = target
            }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(target.spec.title)
                        .foregroundStyle(.primary)
                    Text(verbatim: "\(target.spec.code) · \(target.spec.subtitle)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isSwitching {
                    ProgressView()
                } else if isActive {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isActive && !model.canSwitch(to: target))
        .accessibilityIdentifier(AccessibilityID.targetRow(target.rawValue))
        .accessibilityValue(isActive ? "active" : "")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func protectionSection(status: WorkspaceStatus) -> some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.isDirectoryLocked },
                set: { model.setBundleLinksLocked($0) }
            )) {
                VStack(alignment: .leading) {
                    Text(.lockDirectory)
                    Text(status.directoryModeString)
                        .font(.caption.monospaced())
                        .foregroundStyle(status.directoryLocked ? Color.orange : Color.secondary)
                        .accessibilityIdentifier(AccessibilityID.directoryModeLabel)
                }
            }
            .disabled(model.isWorking || model.isRefreshing)
            .accessibilityIdentifier(AccessibilityID.lockDirectoryToggle)

            Toggle(
                .lockAfterSwitch,
                isOn: Binding(
                    get: { model.lockAfterSwitch },
                    set: { model.setLockAfterSwitch($0) }
                )
            )
            .disabled(model.isWorking)
            .accessibilityIdentifier(AccessibilityID.lockAfterSwitchToggle)
        } header: {
            Text(.directoryProtection)
        } footer: {
            Text(.lockingSetsPermissionsTo0555IfUnlockingFailsLaterRestore0755InAFileManager)
        }
    }

    private var backupsSection: some View {
        Section {
            NavigationLink {
                AllBackupsView()
            } label: {
                LabeledContent {
                    Text("\(model.backups.count)")
                } label: {
                    Text(.allBackups)
                    if let active = model.activeBackup {
                        let summary = CarrierDescriptor.describe(active.target).summary
                        let date = model.backupCreatedDate(for: active)
                        Text("\(summary) · \(date.formatted(.dateTime.month().day().hour().minute()))")
                    }
                }
            }
            .accessibilityIdentifier(AccessibilityID.allBackupsLink)
        }
    }
}
