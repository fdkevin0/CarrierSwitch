import CarrierSwitchCore
import SwiftUI

struct OperationSummaryView: View {
    let summary: OperationSummary
    @Environment(\.dismiss) private var dismiss
    @State private var appeared = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Image(
                            systemName: summary.isRestore
                                ? "arrow.uturn.backward.circle.fill"
                                : "checkmark.circle.fill"
                        )
                        .font(.system(size: 44))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(summary.isRestore ? Color.accentColor : Color.green)
                        .symbolEffect(.bounce, value: appeared)
                        Text(summary.title)
                            .font(.title2.bold())
                        Text(summary.message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 4, trailing: 16))

                Section {
                    LabeledContent(String(localized: .summaryPrevious), value: summary.before)
                    LabeledContent(String(localized: .summaryCurrent), value: summary.after)
                    LabeledContent {
                        Text(summary.directoryModeString)
                            .font(.callout.monospaced())
                    } label: {
                        Text(.summaryDirectoryMode)
                    }
                    switch summary.kind {
                    case .switched(let savedBackup):
                        monospacedRow(.summarySavedBackup, value: savedBackup)
                    case .restored(let restoredBackup, let savedPreviousAs):
                        monospacedRow(.summaryRestoredBackup, value: restoredBackup)
                        if let savedPreviousAs {
                            monospacedRow(.summaryPreviousLinkSavedAs, value: savedPreviousAs)
                        }
                    }
                } header: {
                    Text(.summarySectionDetails)
                } footer: {
                    Label(.commonRestartNotice, systemImage: "arrow.triangle.2.circlepath")
                }

                if !summary.warnings.isEmpty {
                    Section(.summarySectionWarnings) {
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
            .listSectionSpacing(.compact)
            .contentMargins(.top, 0, for: .scrollContent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(.actionDone) {
                        dismiss()
                    }
                    .accessibilityIdentifier(AccessibilityID.summaryDoneButton)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            appeared = true
        }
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
