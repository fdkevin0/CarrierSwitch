import SwiftUI
import UniformTypeIdentifiers

extension Binding where Value == Bool {
    @MainActor
    static func isPresent<T>(_ source: Binding<T?>) -> Binding<Bool> {
        Binding(get: { source.wrappedValue != nil }, set: { if !$0 { source.wrappedValue = nil } })
    }
}

extension View {
    func transferFolderImporter(isPresented: Binding<Bool>, model: CarrierSwitchModel) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                model.setTransferFolder(url)
            } else if case .failure(let err) = result, (err as NSError).code != NSUserCancelledError {
                model.alert = ModelAlert(title: String(localized: .unableToOpenFolderPicker), message: err.localizedDescription)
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
        @Bindable var bindable = model

        NavigationStack {
            Group {
                if let status = model.status {
                    if status.accessReady { readyForm(status: status) } else { accessUnavailableView(status: status) }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(Text(verbatim: "CarrierSwitch"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { DiagnosticsView() } label: { Label(.diagnostics, systemImage: "info.circle") }
                        .accessibilityIdentifier(AccessibilityID.diagnosticsButton)
                }
            }
        }
        .transferFolderImporter(isPresented: $showFolderPicker, model: model)
        .alert(.switchCarrierBundle, isPresented: .isPresent($pendingSwitchTarget), presenting: pendingSwitchTarget) { target in
            Button(.cancel, role: .cancel) {}
            Button(.switch) { Task { await model.performSwitch(to: target) } }
        } message: { Text(model.switchConfirmationMessage(for: $0)) }
        .alert(model.alert?.title ?? "", isPresented: .isPresent($bindable.alert), presenting: model.alert) { _ in
            Button(.ok, role: .cancel) {}
        } message: { Text($0.message) }
        .sheet(item: $bindable.operationSummary) { OperationSummaryView(summary: $0) }
        .sensoryFeedback(trigger: model.feedbackEvent) { _, event in
            switch event { case .success: .success; case .error: .error; case .selection: .selection; case nil: nil }
        }
        .onAppear { model.start() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await model.refresh() } } }
    }

    private func accessUnavailableView(status: WorkspaceStatus) -> some View {
        ContentUnavailableView {
            Label(status.directoryExists ? String(localized: .fileAccessRequired) : String(localized: .bundleLinksNotFound),
                  systemImage: status.directoryExists ? "folder.badge.questionmark" : "simcard")
        } description: {
            VStack(spacing: 8) {
                Text(status.directoryExists
                    ? String(localized: .chooseAnyFolderUnderOnMyIPhoneAsATemporaryTransferFolderForHotd0GExistingFilesAreNotModified)
                    : String(localized: .makeSureASimCardIsInsertedAndCarrierBundlesHaveBeenInitialized))
                if let error = model.statusAccessErrorText { Text(error).font(.caption.monospaced()).foregroundStyle(.secondary) }
            }
        } actions: {
            if status.directoryExists {
                Button { showFolderPicker = true } label: { Label(.chooseFolder, systemImage: "folder") }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier(AccessibilityID.chooseFolderButton)
            }
            Button { Task { await model.refresh() } } label: { Label(model.isRefreshing ? .checking : .retry, systemImage: "arrow.clockwise") }
                .buttonStyle(.bordered).disabled(model.isRefreshing).accessibilityIdentifier(AccessibilityID.retryAccessButton)
        }
    }

    private func readyForm(status: WorkspaceStatus) -> some View {
        Form {
            Section {
                Picker(.sim, selection: Binding(get: { model.selectedSlot }, set: { model.selectSlot($0) })) {
                    ForEach(CarrierSlot.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).disabled(model.isWorking).accessibilityIdentifier(AccessibilityID.slotPicker)
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            } footer: {
                HStack {
                    Text(model.autoDetectionMessage)
                    if let detected = model.autoDetectedSlot, detected != model.selectedSlot {
                        Spacer()
                        Button(.useDataSim) { model.selectSlot(detected) }.font(.footnote).accessibilityIdentifier(AccessibilityID.useDataSlotButton)
                    }
                }
            }

            Section {
                if !model.isLinkHealthy {
                    Label { Text(status.linkKind.localizedTitle) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                } else if model.currentTarget == nil, model.currentDescriptor.isKnown {
                    targetLabel(model.currentDescriptor.fullName, model.currentDescriptor.code, active: true, working: false)
                }
                ForEach(CarrierTarget.allCases) { target in
                    let active = model.currentTarget == target
                    Button { if model.canSwitch(to: target) { pendingSwitchTarget = target } } label: {
                        targetLabel(target.meta.title, "\(target.meta.code) · \(target.meta.subtitle)", active: active, working: model.switchingTarget == target)
                    }
                    .buttonStyle(.plain).disabled(!active && !model.canSwitch(to: target))
                    .accessibilityIdentifier(AccessibilityID.targetRow(target.rawValue))
                    .accessibilityValue(active ? "active" : "").accessibilityAddTraits(active ? .isSelected : [])
                }
            } header: { Text(.carrierBundle) } footer: { Text(.restartIPhoneToApplyChanges) }

            Section {
                Toggle(isOn: Binding(get: { model.isDirectoryLocked }, set: { locked in Task { await model.setBundleLinksLocked(locked) } })) {
                    VStack(alignment: .leading) {
                        Text(.lockDirectory)
                        Text(status.directoryModeString).font(.caption.monospaced())
                            .foregroundStyle(status.directoryLocked ? Color.orange : Color.secondary)
                            .accessibilityIdentifier(AccessibilityID.directoryModeLabel)
                    }
                }
                .disabled(model.isWorking || model.isRefreshing).accessibilityIdentifier(AccessibilityID.lockDirectoryToggle)

                Toggle(.lockAfterSwitch, isOn: Binding(get: { model.lockAfterSwitch }, set: { model.setLockAfterSwitch($0) }))
                    .disabled(model.isWorking)
            } header: { Text(.directoryProtection) } footer: {
                Text(.lockingSetsPermissionsTo0555IfUnlockingFailsLaterRestore0755InAFileManager)
            }

            Section {
                NavigationLink { AllBackupsView() } label: {
                    LabeledContent { Text("\(model.backups.count)") } label: {
                        Text(.allBackups)
                        if let active = model.activeBackup {
                            Text(verbatim: "\(CarrierDescriptor.describe(active.target).summary) · \(model.backupCreatedDate(for: active).formatted(.dateTime.month().day().hour().minute()))")
                        }
                    }
                }
                .accessibilityIdentifier(AccessibilityID.allBackupsLink)
            }
        }
        .refreshable { await model.refresh() }
    }

    private func targetLabel(_ title: String, _ subtitle: String, active: Bool, working: Bool) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(title).foregroundStyle(.primary)
                Text(verbatim: subtitle).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if working { ProgressView() } else if active { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor) }
        }
        .contentShape(Rectangle())
    }
}
