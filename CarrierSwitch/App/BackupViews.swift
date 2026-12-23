import SwiftUI

private enum BackupAlert {
    case restore(BackupItem)
    case delete([BackupItem])
    case cleanUp([BackupItem])
    case problem(ModelAlert)

    var title: String {
        switch self {
        case .restore:
            return String(localized: .restoreBackup)
        case .delete(let items):
            return items.count == 1
                ? String(localized: .deleteBackup)
                : String(localized: .deleteBackups(items.count))
        case .cleanUp(let items):
            return String(localized: .deleteOldBackups(items.count))
        case .problem(let alert):
            return alert.title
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
                        .onDelete { offsets in
                            let targets = offsets.compactMap { index in
                                model.backups.indices.contains(index) ? model.backups[index] : nil
                            }
                            if !targets.isEmpty {
                                activeAlert = .delete(targets)
                            }
                        }
                    } footer: {
                        Text(.tapABackupToRestoreOnlyTheLatestAutomaticBackupIsKeptPerSlotManualBackupsAreNeverRemovedAutomatically)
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
        .toolbar {
            if !model.backups.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                        .disabled(model.isWorking)
                }
            }
        }
        .alert(
            activeAlert?.title ?? "",
            isPresented: Binding(
                get: { activeAlert != nil },
                set: { if !$0 { activeAlert = nil } }
            ),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .restore(let item):
                Button(.cancel, role: .cancel) {}
                Button(.restore) { model.restoreBackup(named: item.name) }
            case .delete(let items), .cleanUp(let items):
                Button(.cancel, role: .cancel) {}
                Button(.delete, role: .destructive) { delete(items) }
            case .problem:
                Button(.ok, role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .restore(let item):
                Text(model.restoreConfirmationMessage(for: item))
            case .delete(let items):
                Text(deleteMessage(for: items))
            case .cleanUp:
                Text(.keepOnlyTheLatestAutomaticBackupForManualBackupsAndTheActiveConfigurationAreNotAffected(model.selectedSlot.title))
            case .problem(let problem):
                Text(problem.message)
            }
        }
    }

    private func delete(_ items: [BackupItem]) {
        Task {
            if let problem = await model.deleteBackups(named: items.map(\.name)) {
                activeAlert = .problem(problem)
            }
        }
    }

    private func deleteMessage(for items: [BackupItem]) -> String {
        if items.count == 1, let item = items.first {
            let summary = CarrierDescriptor.describe(item.target).summary
            let base = String(localized: .deleteTheBackupPointingToThisCannotBeUndoneYourActiveConfigurationIsNotAffected(summary))
            let extra = model.backups.count == 1
                ? "\n\n" + String(localized: .thisIsTheOnlyRemainingBackupForThisSlot)
                : ""
            return base + extra
        }
        return String(localized: .deleteSelectedBackupsThisCannotBeUndoneYourActiveConfigurationIsNotAffected(items.count))
    }

    private func backupRow(_ item: BackupItem) -> some View {
        let descriptor = CarrierDescriptor.describe(item.target)
        let kindLabel = item.automatic ? String(localized: .automatic) : String(localized: .manual)
        let timestamp = model.backupCreatedDate(for: item).formatted(.dateTime.year().month().day().hour().minute())

        return Button {
            activeAlert = .restore(item)
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(descriptor.summary)
                        .foregroundStyle(.primary)
                    Text(verbatim: "\(kindLabel) · \(timestamp)")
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
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                activeAlert = .restore(item)
            } label: {
                Label(.restore, systemImage: "arrow.uturn.backward")
            }
            .tint(.accentColor)
            .disabled(model.isWorking)
            .accessibilityIdentifier(AccessibilityID.swipeRestoreButton)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                activeAlert = .delete([item])
            } label: {
                Label(.delete, systemImage: "trash")
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier(AccessibilityID.swipeDeleteButton)
        }
        .contextMenu {
            Button {
                activeAlert = .restore(item)
            } label: {
                Label(.restore, systemImage: "arrow.uturn.backward")
            }
            .disabled(model.isWorking)

            Button(role: .destructive) {
                activeAlert = .delete([item])
            } label: {
                Label(.delete, systemImage: "trash")
            }
            .disabled(model.isWorking)
        }
    }
}
