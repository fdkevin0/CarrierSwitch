import SwiftUI

private enum BackupAlert {
    case restore(BackupItem), delete([BackupItem]), cleanUp([BackupItem]), problem(ModelAlert)
    var title: String {
        switch self {
        case .restore: String(localized: .restoreBackup)
        case .delete(let items): items.count == 1 ? String(localized: .deleteBackup) : String(localized: .deleteBackups(items.count))
        case .cleanUp(let items): String(localized: .deleteOldBackups(items.count))
        case .problem(let alert): alert.title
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
                        ForEach(model.backups) { backupRow($0) }
                            .onDelete { offsets in
                                let targets = offsets.compactMap { model.backups.indices.contains($0) ? model.backups[$0] : nil }
                                if !targets.isEmpty { activeAlert = .delete(targets) }
                            }
                    } footer: { Text(.tapABackupToRestoreOnlyTheLatestAutomaticBackupIsKeptPerSlotManualBackupsAreNeverRemovedAutomatically) }

                    if !model.oldAutomaticBackups.isEmpty {
                        Section {
                            Button(role: .destructive) { activeAlert = .cleanUp(model.oldAutomaticBackups) } label: {
                                Label(.deleteOldAutomaticBackups(model.oldAutomaticBackups.count), systemImage: "trash")
                            }
                            .accessibilityIdentifier(AccessibilityID.deleteOldBackupsButton).disabled(model.isWorking)
                        }
                    }
                }
            }
        }
        .navigationTitle(.allBackups).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !model.backups.isEmpty { ToolbarItem(placement: .topBarTrailing) { EditButton().disabled(model.isWorking) } }
        }
        .alert(activeAlert?.title ?? "", isPresented: .isPresent($activeAlert), presenting: activeAlert) { alert in
            switch alert {
            case .restore(let item):
                Button(.cancel, role: .cancel) {}
                Button(.restore) { Task { await model.restoreBackup(named: item.name) } }
            case .delete(let items), .cleanUp(let items):
                Button(.cancel, role: .cancel) {}
                Button(.delete, role: .destructive) {
                    Task { if let problem = await model.deleteBackups(named: items.map(\.name)) { activeAlert = .problem(problem) } }
                }
            case .problem: Button(.ok, role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .restore(let item): Text(model.restoreConfirmationMessage(for: item))
            case .delete(let items): Text(deleteMessage(for: items))
            case .cleanUp: Text(.keepOnlyTheLatestAutomaticBackupForManualBackupsAndTheActiveConfigurationAreNotAffected(model.selectedSlot.title))
            case .problem(let problem): Text(problem.message)
            }
        }
    }

    private func deleteMessage(for items: [BackupItem]) -> String {
        guard items.count == 1, let item = items.first else {
            return String(localized: .deleteSelectedBackupsThisCannotBeUndoneYourActiveConfigurationIsNotAffected(items.count))
        }
        let base = String(localized: .deleteTheBackupPointingToThisCannotBeUndoneYourActiveConfigurationIsNotAffected(CarrierDescriptor.describe(item.target).summary))
        return model.backups.count == 1 ? base + "\n\n" + String(localized: .thisIsTheOnlyRemainingBackupForThisSlot) : base
    }

    private func backupRow(_ item: BackupItem) -> some View {
        let kind = item.automatic ? String(localized: .automatic) : String(localized: .manual)
        let date = model.backupCreatedDate(for: item).formatted(.dateTime.year().month().day().hour().minute())
        return Button { activeAlert = .restore(item) } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(CarrierDescriptor.describe(item.target).summary).foregroundStyle(.primary)
                    Text(verbatim: "\(kind) · \(date)").font(.footnote).foregroundStyle(.secondary)
                    Text(item.name).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "arrow.uturn.backward").foregroundStyle(Color.accentColor)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(model.isWorking).accessibilityIdentifier(AccessibilityID.backupRow(item.name))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { activeAlert = .delete([item]) } label: { Label(.delete, systemImage: "trash") }
                .disabled(model.isWorking).accessibilityIdentifier(AccessibilityID.swipeDeleteButton)
        }
    }
}
