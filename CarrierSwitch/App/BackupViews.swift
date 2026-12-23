import SwiftUI

private enum BackupAlert {
    case restore(BackupItem)
    case delete(BackupItem)
    case cleanUp([BackupItem])

    var title: String {
        switch self {
        case .restore:
            return String(localized: .restoreBackup)
        case .delete:
            return String(localized: .deleteBackup)
        case .cleanUp(let items):
            return String(localized: .deleteOldBackups(items.count))
        }
    }
}

struct AllBackupsView: View {
    @Environment(CarrierSwitchModel.self) private var model
    @State private var activeAlert: BackupAlert?

    var body: some View {
        Group {
            if model.backups.isEmpty {
                ContentUnavailableView {
                    Label(.noBackupsYet, systemImage: "clock.arrow.circlepath")
                } description: {
                    Text(.aBackupOfSWillAppearHereAfterSwitching(model.selectedSlot.title, model.selectedSlot.linkName))
                }
            } else {
                List {
                    Section {
                        ForEach(model.backups) { item in
                            backupRow(item)
                        }
                    } footer: {
                        Text(
                            .tapABackupToRestoreOnlyTheLatestAutomaticBackupIsKeptPerSlotManualBackupsAreNeverRemovedAutomatically
                        )
                    }

                    if !model.oldAutomaticBackups.isEmpty {
                        Section {
                            Button(role: .destructive) {
                                activeAlert = .cleanUp(model.oldAutomaticBackups)
                            } label: {
                                Label(
                                    .deleteOldAutomaticBackups(model.oldAutomaticBackups.count),
                                    systemImage: "trash"
                                )
                            }
                            .accessibilityIdentifier(AccessibilityID.deleteOldBackupsButton)
                            .disabled(model.isWorking)
                        }
                    }
                }
            }
        }
        .navigationTitle(.allBackups)
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            activeAlert?.title ?? "",
            isPresented: .isPresent($activeAlert),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .restore(let item):
                Button(.cancel, role: .cancel) {}
                Button(.restore) {
                    Task { await model.restoreBackup(named: item.name) }
                }
            case .delete(let item):
                Button(.cancel, role: .cancel) {}
                Button(.delete, role: .destructive) {
                    Task { await model.deleteBackups(named: [item.name]) }
                }
            case .cleanUp(let items):
                Button(.cancel, role: .cancel) {}
                Button(.delete, role: .destructive) {
                    Task { await model.deleteBackups(named: items.map(\.name)) }
                }
            }
        } message: { alert in
            switch alert {
            case .restore(let item):
                Text(model.restoreConfirmationMessage(for: item))
            case .delete(let item):
                Text(deleteMessage(for: item))
            case .cleanUp:
                Text(
                    .keepOnlyTheLatestAutomaticBackupForManualBackupsAndTheActiveConfigurationAreNotAffected(
                        model.selectedSlot.title
                    )
                )
            }
        }
    }

    private func deleteMessage(for item: BackupItem) -> String {
        let base = String(
            localized: .deleteTheBackupPointingToThisCannotBeUndoneYourActiveConfigurationIsNotAffected(
                CarrierDescriptor.describe(item.target).summary
            )
        )
        if model.backups.count == 1 {
            return base + "\n\n" + String(localized: .thisIsTheOnlyRemainingBackupForThisSlot)
        }
        return base
    }

    private func backupRow(_ item: BackupItem) -> some View {
        let kind = item.kind.localizedTitle
        let date = model.backupCreatedDate(for: item)
            .formatted(.dateTime.year().month().day().hour().minute())

        return Button {
            activeAlert = .restore(item)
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
        .buttonStyle(.plain)
        .disabled(model.isWorking)
        .accessibilityIdentifier(AccessibilityID.backupRow(item.name))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                activeAlert = .delete(item)
            } label: {
                Label(.delete, systemImage: "trash")
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier(AccessibilityID.swipeDeleteButton)
        }
    }
}
