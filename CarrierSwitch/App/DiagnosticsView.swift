import SwiftUI

struct DiagnosticsView: View {
    @Environment(CarrierSwitchModel.self) private var model
    @State private var logTail = ""
    @State private var exportText = ""
    @State private var showFolderPicker = false

    var body: some View {
        Form {
            Section(.environment) {
                if model.status == nil { LabeledContent { ProgressView() } label: { Text(.fileAccess) } }
                ForEach(model.diagnosticRows) { row in
                    LabeledContent(row.title) {
                        Text(row.value)
                            .font(row.monospaced ? .caption.monospaced() : nil)
                            .foregroundStyle(row.tone == .positive ? Color.green : row.tone == .warning ? Color.orange : Color.secondary)
                            .multilineTextAlignment(.trailing).textSelection(.enabled)
                    }
                }
                if let error = model.statusAccessErrorText {
                    Text(error).font(.caption.monospaced()).foregroundStyle(.orange).textSelection(.enabled)
                }
            }

            Section {
                Button { Task { await model.refresh(); await reload() } } label: {
                    Label(model.isRefreshing ? .checking : .retry, systemImage: "arrow.clockwise")
                }.disabled(model.isRefreshing)
                if model.status?.accessReady != true {
                    Button { showFolderPicker = true } label: { Label(.chooseFolder, systemImage: "folder") }
                }
                Button {
                    Task {
                        if let problem = await model.resetAccessCache() { model.alert = problem }
                        await reload()
                    }
                } label: { Label(.resetAccessCache, systemImage: "arrow.counterclockwise") }
                .disabled(model.isWorking || model.isRefreshing).accessibilityIdentifier(AccessibilityID.resetAccessCacheButton)
            } header: { Text(.actions) } footer: {
                Text(.standardBuildsTryWorseQueryFirstRequiresAppGroupAndFallBackToHotd0GTrollStoreBuildsRunWithoutSandbox)
            }

            Section {
                Text(logTail.isEmpty ? String(localized: .noLogsRecorded) : logTail)
                    .font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            } header: { Text(.accessLog) } footer: {
                Text(.diagnosticsStayOnDeviceExportedReportsAutomaticallyRedactContainerUuidsAndServiceIdentifiers)
            }
        }
        .navigationTitle(.diagnostics).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: exportText, subject: Text(.carrierSwitchDiagnostics)) { Label(.share, systemImage: "square.and.arrow.up") }
                    .disabled(exportText.isEmpty).accessibilityIdentifier(AccessibilityID.shareDiagnosticsButton)
            }
        }
        .task { await reload() }
        .transferFolderImporter(isPresented: $showFolderPicker, model: model)
    }

    private func reload() async {
        logTail = model.accessLogTail()
        exportText = await model.loadDiagnosticsText()
    }
}
