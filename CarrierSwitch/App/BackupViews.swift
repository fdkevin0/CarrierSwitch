import CarrierSwitchCore
import SwiftUI

private enum BackupDialog {
    case restore(BackupItem)
    case delete(BackupItem)
    case cleanUp([BackupItem])

    var title: String {
        switch self {
        case .restore:
            return String(localized: .confirmRestoreTitle)
        case .delete:
            return String(localized: .confirmDeleteTitle)
        case .cleanUp(let items):
            return String(localized: .confirmCleanupTitle(items.count))
        }
    }
}

struct AllBackupsView: View {
    @Environment(CarrierSwitchModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var activeDialog: BackupDialog?

    var body: some View {
        Group {
            if model.backups.isEmpty {
                ContentUnavailableView {
                    Label(.backupsEmptyTitle, systemImage: "clock.arrow.circlepath")
                } description: {
                    Text(.backupsEmptyDescription(model.selectedSlot.title, model.selectedSlot.linkName))
                }
                .transition(.opacity)
            } else {
                List {
                    Section {
                        ForEach(model.backups) { item in
                            backupRow(item)
                        }
                    } footer: {
                        Text(.backupsFooter)
                    }

                    if !model.oldAutomaticBackups.isEmpty {
                        Section {
                            Button(role: .destructive) {
                                activeDialog = .cleanUp(model.oldAutomaticBackups)
                            } label: {
                                Label(
                                    .backupsDeleteOldButton(model.oldAutomaticBackups.count),
                                    systemImage: "trash"
                                )
                            }
                            .accessibilityIdentifier(AccessibilityID.deleteOldBackupsButton)
                            .disabled(model.isWorking)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.default, value: model.backups)
        .navigationTitle(.backupsTitle)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            activeDialog?.title ?? "",
            isPresented: .isPresent($activeDialog),
            titleVisibility: .visible,
            presenting: activeDialog
        ) { dialog in
            switch dialog {
            case .restore(let item):
                Button(.actionRestore) {
                    Task {
                        if await model.restoreBackup(named: item.name) {
                            dismiss()
                        }
                    }
                }
                Button(.actionCancel, role: .cancel) {}
            case .delete(let item):
                Button(.actionDelete, role: .destructive) {
                    Task { await model.deleteBackups(named: [item.name]) }
                }
                Button(.actionCancel, role: .cancel) {}
            case .cleanUp(let items):
                Button(.actionDelete, role: .destructive) {
                    Task { await model.deleteBackups(named: items.map(\.name)) }
                }
                Button(.actionCancel, role: .cancel) {}
            }
        } message: { dialog in
            switch dialog {
            case .restore(let item):
                Text(model.restoreConfirmationMessage(for: item))
            case .delete(let item):
                Text(deleteMessage(for: item))
            case .cleanUp:
                Text(.confirmCleanupMessage(model.selectedSlot.title))
            }
        }
    }

    private func deleteMessage(for item: BackupItem) -> String {
        let base = String(localized: .confirmDeleteMessage(CarrierDescriptor.describe(item.target).summary))
        if model.backups.count == 1 {
            return base + "\n\n" + String(localized: .confirmDeleteOnlyRemainingNote)
        }
        return base
    }

    private func backupRow(_ item: BackupItem) -> some View {
        let kind = item.kind.localizedTitle
        let date = model.backupCreatedDate(for: item)
            .formatted(.dateTime.year().month().day().hour().minute())

        return Button {
            activeDialog = .restore(item)
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(CarrierDescriptor.describe(item.target).summary)
                        .foregroundStyle(.primary)
                    Text(verbatim: "\(kind) · \(date)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(item.name)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "arrow.uturn.backward")
                    .foregroundStyle(Color.accentColor)
            }
            .contentShape(Rectangle())
        }
        .disabled(model.isWorking)
        .accessibilityIdentifier(AccessibilityID.backupRow(item.name))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                activeDialog = .delete(item)
            } label: {
                Label(.actionDelete, systemImage: "trash")
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier(AccessibilityID.swipeDeleteButton)
        }
    }
}
