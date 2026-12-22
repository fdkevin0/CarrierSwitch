import SwiftUI

private func restoreConfirmationMessage(target: String, mode: UInt32, slot: CarrierSlot) -> String {
    let summary = CarrierDescriptor.describe(target).summary
    let modeText = String(format: "%04o", mode)
    return String(localized: "Point \(slot.title) (\(slot.linkName)) to \(summary) and restore directory permissions to \(modeText). The current link will be saved as a backup. Restart iPhone to apply.")
}

struct BackupSectionView: View {
    @EnvironmentObject private var model: CarrierSwitchModel
    @State private var restoringItem: (BackupItem, UInt32)?

    var body: some View {
        Section {
            if let record = model.backupRecord, let item = model.activeBackup {
                let d = CarrierDescriptor.describe(item.target)
                LabeledContent {
                    Button("Restore") {
                        restoringItem = (item, record.originalDirectoryMode)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isWorking)
                } label: {
                    Text(d.summary)
                    Text(record.createdAt, format: .dateTime.year().month().day().hour().minute())
                }
            } else if model.backups.isEmpty {
                Text("No Backups")
                    .foregroundStyle(.secondary)
            }

            if !model.backups.isEmpty {
                NavigationLink {
                    AllBackupsView()
                } label: {
                    LabeledContent("All Backups", value: "\(model.backups.count)")
                }
                .accessibilityIdentifier("all-backups-link")
            }
        } header: {
            Text("Backups")
        }
        .alert("Restore Backup?",
               isPresented: Binding(get: { restoringItem != nil }, set: { if !$0 { restoringItem = nil } }),
               presenting: restoringItem) { item, _ in
            Button("Cancel", role: .cancel) {}
            Button("Restore") { model.restoreBackup(named: item.name) }
        } message: { item, mode in
            Text(restoreConfirmationMessage(target: item.target, mode: mode, slot: model.selectedSlot))
        }
    }
}

private enum BackupAlert {
    case restore(BackupItem, UInt32), delete(BackupItem), cleanUp([BackupItem]), problem(ModelAlert)

    var title: String {
        switch self {
        case .restore: return String(localized: "Restore Backup?")
        case .delete: return String(localized: "Delete Backup?")
        case .cleanUp(let items): return String(localized: "Delete \(items.count) Old Backups?")
        case .problem(let alert): return alert.title
        }
    }
}

struct AllBackupsView: View {
    @EnvironmentObject private var model: CarrierSwitchModel
    @State private var activeAlert: BackupAlert?

    var body: some View {
        Group {
            if model.backups.isEmpty {
                ContentUnavailableView {
                    Label("No Backups Yet", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("A backup of \(model.selectedSlot.title)'s \(model.selectedSlot.linkName) will appear here after switching.")
                }
            } else {
                List {
                    Section {
                        ForEach(model.backups) { backupRow($0) }
                            .onDelete { offsets in
                                if let index = offsets.first, model.backups.indices.contains(index) {
                                    activeAlert = .delete(model.backups[index])
                                }
                            }
                    } footer: {
                        Text("Only the latest automatic backup is kept per slot. Manual backups are never removed automatically.")
                    }

                    if !model.oldAutomaticBackups.isEmpty {
                        Section {
                            Button(role: .destructive) {
                                activeAlert = .cleanUp(model.oldAutomaticBackups)
                            } label: {
                                Label("Delete Old Automatic Backups (\(model.oldAutomaticBackups.count))", systemImage: "trash")
                            }
                            .accessibilityIdentifier("delete-old-backups-button")
                            .disabled(model.isWorking)
                        }
                    }
                }
            }
        }
        .navigationTitle("All Backups")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !model.backups.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                        .disabled(model.isWorking)
                }
            }
        }
        .alert(activeAlert?.title ?? "",
               isPresented: Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } }),
               presenting: activeAlert) { alert in
            switch alert {
            case .restore(let item, _):
                Button("Cancel", role: .cancel) {}
                Button("Restore") { model.restoreBackup(named: item.name) }
            case .delete(let item):
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { delete([item]) }
            case .cleanUp(let items):
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { delete(items) }
            case .problem:
                Button("OK", role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .restore(let item, let mode):
                Text(restoreConfirmationMessage(target: item.target, mode: mode, slot: model.selectedSlot))
            case .delete(let item):
                let summary = CarrierDescriptor.describe(item.target).summary
                let base = String(localized: "Delete the backup pointing to \(summary)? This cannot be undone. Your active configuration is not affected.")
                let extra = model.backups.count == 1 ? "\n\n" + String(localized: "This is the only remaining backup for this slot.") : ""
                Text(base + extra)
            case .cleanUp:
                Text("Keep only the latest automatic backup for \(model.selectedSlot.title). Manual backups and the active configuration are not affected.")
            case .problem(let problem):
                Text(problem.message)
            }
        }
    }

    private func delete(_ items: [BackupItem]) {
        Task {
            if let problem = await model.deleteBackups(named: items.map(\.name)) { activeAlert = .problem(problem) }
        }
    }

    private func backupRow(_ item: BackupItem) -> some View {
        let d = CarrierDescriptor.describe(item.target)
        let isCurrentRecord = model.backupRecord?.name == item.name
        let restoreMode = isCurrentRecord ? (model.backupRecord?.originalDirectoryMode ?? 0o755) : 0o755
        let kindLabel = item.automatic ? String(localized: "Automatic") : String(localized: "Manual")

        return LabeledContent {
            Button("Restore") {
                activeAlert = .restore(item, restoreMode)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("restore-backup-button")
            .disabled(model.isWorking)
        } label: {
            Text(d.summary)
            Text(kindLabel)
            Text(item.name)
                .font(.caption2.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .contextMenu {
            Button {
                activeAlert = .restore(item, restoreMode)
            } label: {
                Label("Restore", systemImage: "arrow.uturn.backward")
            }
            .disabled(model.isWorking)

            Button(role: .destructive) {
                activeAlert = .delete(item)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(model.isWorking)
        }
    }
}
