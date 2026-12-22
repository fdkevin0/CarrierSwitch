import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var model: CarrierSwitchModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSwitchConfirmation = false
    @State private var showFolderPicker = false

    var body: some View {
        NavigationStack {
            Form {
                statusSection
                if let status = model.status, !status.accessReady { accessSection }
                targetSection
                permissionsSection
                BackupSectionView()
                disclaimerSection
            }
            .navigationTitle("CarrierSwitch")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        Label("Diagnostics", systemImage: "info.circle")
                    }
                    .accessibilityIdentifier("diagnostics-button")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    Button { showSwitchConfirmation = true } label: {
                        HStack {
                            if model.isWorking { ProgressView() }
                            Text(model.switchButtonTitle)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!model.canSwitch)
                    .accessibilityIdentifier("switch-button")
                    .padding()
                }
                .background(.bar)
                .alert("Switch Carrier Bundle?", isPresented: $showSwitchConfirmation) {
                    Button("Cancel", role: .cancel) {}
                    Button("Switch") { model.performSwitch() }
                } message: {
                    Text(model.switchConfirmationMessage)
                }
            }
        }
        .fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { model.setCarrierFolder(url) }
            case .failure(let error) where (error as NSError).code != NSUserCancelledError:
                model.alert = ModelAlert(title: String(localized: "Unable to Open Folder Picker"),
                                         message: error.localizedDescription)
            default: break
            }
        }
        .alert(model.alert?.title ?? "",
               isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }),
               presenting: model.alert) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0.message) }
        .sheet(item: $model.operationSummary) { OperationSummaryView(summary: $0) }
        .onAppear { model.start() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.refresh() } }
    }

    private var statusSection: some View {
        Section {
            Picker("SIM", selection: Binding(get: { model.selectedSlot }, set: { model.selectSlot($0) })) {
                ForEach(CarrierSlot.allCases) { slot in
                    Text(slot.title).tag(slot)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.isWorking)
            .accessibilityIdentifier("slot-picker")

            if let status = model.status {
                let healthy = status.accessReady && status.linkKind == .symbolicLink
                LabeledContent("Current") {
                    Text(model.currentDescriptor.summary)
                        .foregroundStyle(healthy ? Color.primary : Color.orange)
                }
                LabeledContent("Symlink") {
                    Text(status.linkName)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("symlink-row")
                LabeledContent("Directory") {
                    if !status.accessReady {
                        Text("Unavailable")
                            .foregroundStyle(.orange)
                    } else {
                        Text(status.directoryLocked
                             ? String(localized: "Locked (\(status.directoryModeString))")
                             : String(localized: "Writable (\(status.directoryModeString))"))
                            .foregroundStyle(status.directoryLocked ? Color.orange : Color.secondary)
                    }
                }
            } else {
                LabeledContent("Current") {
                    ProgressView()
                }
            }
        } footer: {
            HStack {
                Text(model.autoDetectionMessage)
                    .accessibilityIdentifier("auto-detection-message")
                if let detected = model.autoDetectedSlot, detected != model.selectedSlot {
                    Spacer()
                    Button("Use Data SIM") { model.selectSlot(detected) }
                        .font(.footnote)
                        .accessibilityIdentifier("use-data-slot")
                }
            }
        }
    }

    private var accessSection: some View {
        Section {
            Label(model.accessBannerTitle, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)

            Button { showFolderPicker = true } label: {
                Label("Choose Folder…", systemImage: "folder")
            }

            Button { model.refresh() } label: {
                Label(model.isRefreshing ? "Checking…" : "Retry", systemImage: "arrow.clockwise")
            }
            .disabled(model.isRefreshing)
        } footer: {
            VStack(alignment: .leading) {
                Text(model.accessBannerMessage)
                    .fixedSize(horizontal: false, vertical: true)
                if let error = model.statusAccessErrorText {
                    Text(error)
                        .font(.caption.monospaced())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var targetSection: some View {
        Section {
            Picker("Target Bundle", selection: Binding(get: { model.selectedTarget }, set: { model.selectTarget($0) })) {
                ForEach(CarrierTarget.allCases) { target in
                    VStack(alignment: .leading) {
                        Text(target.spec.title)
                        Text(verbatim: "\(target.spec.code) · \(target.spec.subtitle)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(target)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("Target Bundle")
        } footer: {
            Text("Prefer NonPublicNetwork on Qualcomm modems.")
        }
    }

    private var permissionsSection: some View {
        let ready = model.status?.accessReady ?? false
        return Section {
            Toggle("Writable", isOn: Binding(get: { !model.isDirectoryLocked }, set: { model.setBundleLinksLocked(!$0) }))
                .disabled(!ready || model.isWorking || model.isRefreshing)
                .accessibilityIdentifier("bundlelinks-writable-toggle")

            Toggle("Lock After Switch", isOn: Binding(get: { model.lockAfterSwitch }, set: { model.setLockAfterSwitch($0) }))
                .disabled(model.isWorking)
                .accessibilityIdentifier("lock-after-switch-toggle")
        } header: {
            Text("BundleLinks Directory")
        } footer: {
            Text("Locking sets permissions to 0555. If unlocking fails later, restore 0755 in a file manager.")
        }
    }

    private var disclaimerSection: some View {
        Section {
            EmptyView()
        } footer: {
            Text("Modifies only the selected slot's symlink in BundleLinks. Restart iPhone to apply changes.")
        }
    }
}
