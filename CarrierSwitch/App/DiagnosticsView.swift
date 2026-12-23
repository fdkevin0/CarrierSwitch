import SwiftUI

struct DiagnosticsView: View {
    @Environment(CarrierSwitchModel.self) private var model
    @State private var exportText = ""
    @State private var showFolderPicker = false

    var body: some View {
        Form {
            Section(.environment) {
                if model.status == nil {
                    LabeledContent {
                        ProgressView()
                    } label: {
                        Text(.fileAccess)
                    }
                }
                ForEach(model.diagnosticRows) { row in
                    LabeledContent(row.title) {
                        Text(row.value)
                            .font(row.monospaced ? .caption.monospaced() : nil)
                            .foregroundStyle(toneStyle(for: row.tone))
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                }
                if let error = model.statusAccessErrorText {
                    Text(error)
                        .font(.caption.monospaced())
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
            }

            Section {
                Button {
                    Task {
                        await model.refresh()
                        await reloadExport()
                    }
                } label: {
                    Label(model.isRefreshing ? .checking : .retry, systemImage: "arrow.clockwise")
                }
                .disabled(model.isRefreshing)

                if model.status?.accessReady != true {
                    Button {
                        showFolderPicker = true
                    } label: {
                        Label(.chooseFolder, systemImage: "folder")
                    }
                }

                Button {
                    Task {
                        await model.resetAccessCache()
                        await reloadExport()
                    }
                } label: {
                    Label(.resetAccessCache, systemImage: "arrow.counterclockwise")
                }
                .disabled(model.isWorking || model.isRefreshing)
                .accessibilityIdentifier(AccessibilityID.resetAccessCacheButton)
            } header: {
                Text(.actions)
            } footer: {
                Text(
                    .standardBuildsTryWorseQueryFirstRequiresAppGroupAndFallBackToHotd0GTrollStoreBuildsRunWithoutSandbox
                )
            }

            Section {
                Text(model.accessLogTail.isEmpty ? String(localized: .noLogsRecorded) : model.accessLogTail)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } header: {
                Text(.accessLog)
            } footer: {
                Text(.diagnosticsStayOnDeviceExportedReportsAutomaticallyRedactContainerUuidsAndServiceIdentifiers)
            }
        }
        .navigationTitle(.diagnostics)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: exportText, subject: Text(.carrierSwitchDiagnostics)) {
                    Label(.share, systemImage: "square.and.arrow.up")
                }
                .disabled(exportText.isEmpty)
                .accessibilityIdentifier(AccessibilityID.shareDiagnosticsButton)
            }
        }
        .task {
            await reloadExport()
        }
        .transferFolderImporter(isPresented: $showFolderPicker, model: model) {
            await reloadExport()
        }
    }

    private func reloadExport() async {
        exportText = await model.loadDiagnosticsText()
    }

    private func toneStyle(for tone: DiagnosticRow.Tone) -> AnyShapeStyle {
        switch tone {
        case .positive:
            return AnyShapeStyle(.green)
        case .warning:
            return AnyShapeStyle(.orange)
        case .neutral:
            return AnyShapeStyle(.secondary)
        case .muted:
            return AnyShapeStyle(.tertiary)
        }
    }
}
