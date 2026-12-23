import SwiftUI

struct OperationSummaryView: View {
    let summary: OperationSummary
    @Environment(\.dismiss) private var dismiss

    private var isRestore: Bool {
        summary.kind == .restored
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: isRestore ? "arrow.uturn.backward.circle.fill" : "checkmark.circle.fill")
                            .font(.largeTitle)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(isRestore ? Color.accentColor : Color.green)
                        Text(summary.title)
                            .font(.title2.bold())
                        Text(summary.message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical)
                }
                .listRowBackground(Color.clear)

                Section {
                    Label {
                        Text(.restartIPhoneToApplyChanges)
                    } icon: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .foregroundStyle(Color.accentColor)
                    }
                }

                Section(.details) {
                    LabeledContent(String(localized: .previous), value: summary.before)
                    LabeledContent(String(localized: .current), value: summary.after)
                    LabeledContent {
                        Text(summary.directoryModeString)
                            .font(.callout.monospaced())
                    } label: {
                        Text(.directoryMode)
                    }
                    if let backup = summary.backupName {
                        monospacedRow(isRestore ? .restoredBackup : .savedBackup, value: backup)
                    }
                    if let saved = summary.savedCurrentAs {
                        monospacedRow(.previousLinkSavedAs, value: saved)
                    }
                }

                if !summary.warnings.isEmpty {
                    Section(.warnings) {
                        Label {
                            Text(summary.warnings.joined(separator: "\n"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(.done) {
                        dismiss()
                    }
                    .accessibilityIdentifier(AccessibilityID.summaryDoneButton)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func monospacedRow(_ label: LocalizedStringResource, value: String) -> some View {
        LabeledContent {
            Text(value)
                .font(.caption2.monospaced())
                .lineLimit(2)
                .truncationMode(.middle)
        } label: {
            Text(label)
        }
    }
}
