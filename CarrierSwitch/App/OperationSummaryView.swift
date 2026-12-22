import SwiftUI

struct OperationSummaryView: View {
    let summary: OperationSummary
    @Environment(\.dismiss) private var dismiss

    private var isRestore: Bool { summary.kind == .restored }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack {
                        Image(systemName: isRestore ? "arrow.uturn.backward.circle.fill" : "checkmark.circle.fill")
                            .font(.largeTitle)
                            .imageScale(.large)
                            .foregroundStyle(isRestore ? Color.accentColor : Color.green)
                        Text(summary.title)
                            .font(.title2.bold())
                        Text(summary.message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)

                Section("Details") {
                    LabeledContent("Previous", value: summary.before)
                    LabeledContent("Current", value: summary.after)
                    LabeledContent("Directory Mode") {
                        Text(summary.directoryModeAfter)
                            .font(.callout.monospaced())
                    }
                    if let backup = summary.result.backupName {
                        LabeledContent(isRestore ? "Restored Backup" : "Saved Backup") {
                            Text(backup)
                                .font(.caption2.monospaced())
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                    }
                    if let saved = summary.result.savedCurrentAs {
                        LabeledContent("Previous Link Saved As") {
                            Text(saved)
                                .font(.caption2.monospaced())
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                    }
                }

                if !summary.warnings.isEmpty {
                    Section("Warnings") {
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
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
