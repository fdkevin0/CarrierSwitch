import CarrierSwitchCore
import SwiftUI

struct DiagnosticsView: View {
    @Environment(CarrierSwitchModel.self) private var model
    @State private var exportText = ""
    @State private var showFolderPicker = false

    var body: some View {
        Form {
            Section(.diagSectionEnvironment) {
                if model.status == nil {
                    LabeledContent {
                        ProgressView()
                    } label: {
                        Text(DiagnosticRow.fileAccessTitle)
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
                        exportText = ""
                        await model.refresh()
                        await reloadExport()
                    }
                } label: {
                    Label(model.isRefreshing ? .actionChecking : .actionRetry, systemImage: "arrow.clockwise")
                }
                .disabled(model.isWorking || model.isRefreshing)

                if model.status?.accessReady != true {
                    Button {
                        showFolderPicker = true
                    } label: {
                        Label(.actionChooseFolder, systemImage: "folder")
                    }
                    .disabled(model.isWorking || model.isRefreshing)
                }

                Button(role: .destructive) {
                    Task {
                        exportText = ""
                        await model.resetAccessCache()
                        await reloadExport()
                    }
                } label: {
                    Label(.actionResetAccessCache, systemImage: "arrow.counterclockwise")
                }
                .disabled(model.isWorking || model.isRefreshing)
                .accessibilityIdentifier(AccessibilityID.resetAccessCacheButton)
            } header: {
                Text(.diagSectionActions)
            } footer: {
                Text(.diagActionsFooter)
            }

            Section {
                Text(model.accessLogTail.isEmpty ? String(localized: .diagNoLogs) : model.accessLogTail)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } header: {
                Text(.diagSectionAccessLog)
            } footer: {
                Text(.diagPrivacyFooter)
            }
        }
        .navigationTitle(.diagTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: exportText, subject: Text(.diagShareSubject)) {
                    Label(.actionShare, systemImage: "square.and.arrow.up")
                }
                .disabled(exportText.isEmpty)
                .accessibilityIdentifier(AccessibilityID.shareDiagnosticsButton)
            }
        }
        .task {
            await reloadExport()
        }
        .transferFolderImporter(isPresented: $showFolderPicker, model: model) {
            exportText = ""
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
