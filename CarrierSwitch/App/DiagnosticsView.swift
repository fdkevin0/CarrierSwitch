import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WQAccess

struct DiagnosticsView: View {
    @EnvironmentObject private var model: CarrierSwitchModel
    @State private var copied = false
    @State private var logTail = ""
    @State private var showFolderPicker = false

    var body: some View {
        Form {
            Section("Environment") {
                if model.status == nil {
                    LabeledContent("File Access") {
                        ProgressView()
                    }
                }
                ForEach(model.diagnosticRows) { row in
                    LabeledContent(row.title) {
                        Text(row.value)
                            .font(row.monospaced ? .caption.monospaced() : nil)
                            .foregroundStyle(row.tint ?? .secondary)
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
                    model.refresh()
                    logTail = String(wq_log_text().suffix(6500))
                } label: {
                    Label(model.isRefreshing ? "Checking…" : "Retry", systemImage: "arrow.clockwise")
                }
                .disabled(model.isRefreshing)

                if model.status?.accessReady != true {
                    Button {
                        showFolderPicker = true
                    } label: {
                        Label("Choose Folder…", systemImage: "folder")
                    }
                }
            } header: {
                Text("Actions")
            } footer: {
                Text("Standard builds try worse_query first (requires App Group) and fall back to hotd0g. TrollStore builds run without sandbox.")
            }

            Section {
                Text(logTail.isEmpty ? String(localized: "No logs recorded.") : logTail)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } header: {
                Text("Access Log")
            } footer: {
                Text("Diagnostics are generated locally and never uploaded.")
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(copied ? "Copied" : "Copy") {
                    Task {
                        UIPasteboard.general.string = await model.loadDiagnosticsText()
                        copied = true
                    }
                }
            }
        }
        .onAppear { logTail = String(wq_log_text().suffix(6500)) }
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
    }
}
