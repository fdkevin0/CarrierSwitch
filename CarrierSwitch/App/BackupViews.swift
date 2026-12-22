import SwiftUI

struct RestorePrompt: Identifiable {
    let id = UUID()
    let name: String
    let target: String
    let originalDirectoryMode: UInt32

    func confirmationMessage(slot: CarrierSlot) -> String {
        let descriptor = CarrierDescriptor.describe(target)
        let mode = String(format: "%04o", originalDirectoryMode)
        return "\(slot.title) 的 \(slot.linkName) 将指向 \(descriptor.fullName)（\(descriptor.code)）。\n\n当前链接会另存为备份，并取代这张卡之前的自动备份。完成后 BundleLinks 的权限会恢复为 \(mode)。\n\n重启 iPhone 后生效。"
    }
}

struct BackupSectionView: View {
    @EnvironmentObject private var model: CarrierSwitchModel
    @State private var restorePrompt: RestorePrompt?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading("备份与恢复", subtitle: "每张卡只保留最新一份自动备份")

            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    if let record = model.backupRecord, let item = model.activeBackup {
                        activeBackupRow(record: record, item: item)
                    } else {
                        HStack(alignment: .top, spacing: 12) {
                            IconBadge(systemName: "arrow.uturn.backward", color: .csTeal)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(model.backups.isEmpty ? "还没有备份" : "没有最近一次的备份记录")
                                    .font(.subheadline.weight(.semibold))
                                Text(model.backups.isEmpty
                                     ? "切换时会自动把当前的符号链接保存为备份。"
                                     : "可以在全部历史备份里选择一份恢复。")
                                    .font(.caption)
                                    .foregroundColor(.csMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    if !model.backups.isEmpty {
                        Divider()
                        Button { model.showAllBackups = true } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "clock.arrow.circlepath")
                                Text("查看全部历史备份（\(model.backups.count)）")
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.csAccent)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(CSPlainButtonStyle())
                        .accessibilityIdentifier("all-backups-button")
                    }
                }
            }
        }
        .alert(
            "恢复这个备份？",
            isPresented: Binding(get: { restorePrompt != nil }, set: { if !$0 { restorePrompt = nil } }),
            presenting: restorePrompt
        ) { prompt in
            Button("取消", role: .cancel) {}
            Button("恢复") { model.restoreBackup(named: prompt.name) }
        } message: { prompt in
            Text(prompt.confirmationMessage(slot: model.selectedSlot))
        }
    }

    private func activeBackupRow(record: BackupRecord, item: BackupItem) -> some View {
        let descriptor = CarrierDescriptor.describe(item.target)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                IconBadge(systemName: "arrow.uturn.backward", color: .csTeal)
                VStack(alignment: .leading, spacing: 3) {
                    Text("恢复到 \(descriptor.fullName)").font(.subheadline.weight(.semibold))
                    Text("上一次的配置 · \(descriptor.code) · 备份于 \(CSDateFormatters.backupDisplay.string(from: record.createdAt))")
                        .font(.caption)
                        .foregroundColor(.csMuted)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Button("恢复") {
                    restorePrompt = RestorePrompt(
                        name: item.name,
                        target: item.target,
                        originalDirectoryMode: record.originalDirectoryMode
                    )
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.csTeal)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.csTeal.opacity(0.12)))
                .buttonStyle(CSPlainButtonStyle())
                .disabled(model.isWorking)
            }

            HStack(spacing: 6) {
                Image(systemName: "doc.on.doc").font(.system(size: 10))
                Text(record.name)
                    .font(.system(size: 10, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundColor(.csMuted.opacity(0.85))
        }
    }
}

private enum BackupSheetAlert {
    case restore(RestorePrompt)
    case delete(BackupItem)
    case cleanUp([BackupItem])
    case problem(ModelAlert)

    var title: String {
        switch self {
        case .restore: return "恢复这个备份？"
        case .delete: return "删除这个备份？"
        case .cleanUp(let items): return "删除 \(items.count) 份旧的自动备份？"
        case .problem(let alert): return alert.title
        }
    }
}

struct AllBackupsView: View {
    @EnvironmentObject private var model: CarrierSwitchModel
    @Environment(\.dismiss) private var dismiss
    @State private var activeAlert: BackupSheetAlert?

    var body: some View {
        NavigationView {
            ZStack {
                AppBackground()
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        if model.backups.isEmpty {
                            emptyState
                        } else {
                            Text("只显示 \(model.selectedSlot.title) 的 \(model.selectedSlot.linkName) 备份。自动备份只保留最新一份，手工备份不会被自动清理。删除备份不影响当前配置。")
                                .font(.footnote)
                                .foregroundColor(.csMuted)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 2)

                            if !model.oldAutomaticBackups.isEmpty {
                                cleanUpButton
                            }

                            ForEach(model.backups) { backupRow($0) }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
            }
            .navigationTitle("全部历史备份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.foregroundColor(.csAccent)
                }
            }
        }
        .navigationViewStyle(.stack)
        .alert(
            activeAlert?.title ?? "",
            isPresented: Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } }),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .restore(let prompt):
                Button("取消", role: .cancel) {}
                Button("恢复") {
                    model.pendingRestoreBackupName = prompt.name
                    dismiss()
                }
            case .delete(let item):
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { delete([item]) }
            case .cleanUp(let items):
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { delete(items) }
            case .problem:
                Button("知道了", role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .restore(let prompt):
                Text(prompt.confirmationMessage(slot: model.selectedSlot))
            case .delete(let item):
                let descriptor = CarrierDescriptor.describe(item.target)
                let extra = model.backups.count == 1 ? "\n\n这是这张卡仅剩的一份备份。" : ""
                Text("将删除 \(model.selectedSlot.title) 指向 \(descriptor.fullName)（\(descriptor.code)）的备份，删除后无法找回。当前配置不受影响。\(extra)")
            case .cleanUp:
                Text("\(model.selectedSlot.title) 只保留最新一份自动备份，删除后无法找回。手工备份和当前配置不受影响。")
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

    private var cleanUpButton: some View {
        Button { activeAlert = .cleanUp(model.oldAutomaticBackups) } label: {
            HStack(spacing: 8) {
                Image(systemName: "trash")
                Text("删除旧的自动备份（\(model.oldAutomaticBackups.count)）")
                Spacer()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.red)
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.red.opacity(0.10)))
            .contentShape(Rectangle())
        }
        .buttonStyle(CSPlainButtonStyle())
        .accessibilityIdentifier("delete-old-backups-button")
        .disabled(model.isWorking)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 33, weight: .medium))
                .foregroundColor(.csMuted.opacity(0.55))
            Text("还没有历史备份").font(.headline)
            Text("切换一次后，所选卡原来的 \(model.selectedSlot.linkName) 符号链接会出现在这里。")
                .font(.footnote)
                .foregroundColor(.csMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
        .padding(.horizontal, 28)
    }

    private func backupRow(_ item: BackupItem) -> some View {
        let descriptor = CarrierDescriptor.describe(item.target)
        let isCurrentRecord = model.backupRecord?.name == item.name
        return Card(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    IconBadge(systemName: descriptor.iconName, color: .csAccent)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(descriptor.fullName).font(.subheadline.weight(.semibold))
                            if isCurrentRecord {
                                TagPill(text: "应用备份", color: .csTeal)
                            } else if !item.automatic {
                                TagPill(text: "手工备份", color: .csMuted)
                            }
                        }
                        Text("指向 · \(descriptor.code)").font(.caption).foregroundColor(.csMuted)
                    }
                    Spacer(minLength: 4)
                }

                Text(item.name)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.csMuted.opacity(0.9))
                    .lineLimit(2)
                    .truncationMode(.middle)

                HStack {
                    Text(item.target)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.csMuted.opacity(0.8))
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("删除") { activeAlert = .delete(item) }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.red)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.red.opacity(0.10)))
                        .buttonStyle(CSPlainButtonStyle())
                        .accessibilityIdentifier("delete-backup-button")
                        .disabled(model.isWorking)

                    Button("恢复") {
                        activeAlert = .restore(RestorePrompt(
                            name: item.name,
                            target: item.target,
                            originalDirectoryMode: isCurrentRecord ? (model.backupRecord?.originalDirectoryMode ?? 0o755) : 0o755
                        ))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.csAccent))
                    .buttonStyle(CSPlainButtonStyle())
                    .accessibilityIdentifier("restore-backup-button")
                    .disabled(model.isWorking)
                }
            }
        }
    }
}
