import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @EnvironmentObject private var model: CarrierSwitchModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var logTail = ""

    var body: some View {
        NavigationView {
            ZStack {
                AppBackground()
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        overviewCard
                        actionsCard
                        logCard
                        Text("诊断内容只在本机生成，不会自动上传。")
                            .font(.caption2)
                            .foregroundColor(.csMuted)
                            .padding(.horizontal, 2)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                }
            }
            .navigationTitle("信息与诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.foregroundColor(.csAccent)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(copied ? "已复制" : "复制") {
                        Task {
                            UIPasteboard.general.string = await model.loadDiagnosticsText()
                            copied = true
                        }
                    }
                    .foregroundColor(.csAccent)
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { logTail = String(wq_log_text().suffix(6500)) }
    }

    private var overviewCard: some View {
        Card(padding: 17) {
            VStack(alignment: .leading, spacing: 12) {
                Text("当前环境").font(.headline)

                if let status = model.status {
                    infoRow("文件访问", value: status.accessReady ? "已就绪" : "未就绪", tint: status.accessReady ? .csGreen : .csOrange)
                    infoRow("所选卡槽", value: "\(model.selectedSlot.title) · \(model.selectedSlot.linkName)")
                    infoRow("自动识别", value: model.autoDetectionMessage)
                    if !model.autoDetectionDetail.isEmpty {
                        infoRow("识别依据", value: model.autoDetectionDetail, monospaced: true)
                    }
                    infoRow("目录权限", value: "\(status.directoryModeString) · \(status.directoryLocked ? "已锁定" : "可写")")
                    infoRow("符号链接", value: CarrierSwitchModel.linkKindText(status.linkKind))
                    infoRow("当前指向", value: model.currentDescriptor.code == "未检测"
                            ? "未检测"
                            : "\(model.currentDescriptor.fullName) · \(model.currentDescriptor.code)")
                    infoRow("目标路径", value: status.linkTargetExists ? (status.linkTargetIsDirectory ? "可读取（文件夹）" : "可读取") : "App 内无法验证")
                    infoRow("备份数量", value: "\(status.backups.count)")
                    infoRow("worse_query", value: status.worseQueryAvailable ? "可用" : "不可用", tint: status.worseQueryAvailable ? .csGreen : .csMuted)
                    infoRow("App Group", value: status.appGroupIdentifier ?? "未提供", monospaced: true)
                    infoRow("hotd0g", value: status.hotdogStatus, monospaced: true)
                    infoRow("hotd0g 标记", value: CarrierSwitchModel.carrierStateText(status.hotdogCarrierState), tint: status.accessReady ? .csGreen : .csOrange)
                    if let error = model.statusAccessErrorText {
                        Divider()
                        Text(error)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.csOrange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在读取文件状态…").foregroundColor(.csMuted)
                    }
                }

                Divider()
                infoRow("BundleLinks", value: model.status?.directoryPath ?? CarrierPaths.bundleLinks, monospaced: true)
                infoRow("系统", value: "iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)")
            }
        }
    }

    private var actionsCard: some View {
        Card(padding: 15) {
            VStack(alignment: .leading, spacing: 12) {
                Text("排查操作").font(.headline)
                HStack(spacing: 10) {
                    Button {
                        model.refresh()
                        logTail = String(wq_log_text().suffix(6500))
                    } label: {
                        Label(model.isRefreshing ? "检测中…" : "重新检测", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.csAccent))
                    }
                    .buttonStyle(CSPlainButtonStyle())
                    .disabled(model.isRefreshing)

                    if model.status?.accessReady != true {
                        Button {
                            model.pendingOpenFolderPicker = true
                            dismiss()
                        } label: {
                            Label("选择中转文件夹", systemImage: "folder")
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(.csAccent)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(CSPlainButtonStyle())
                    }
                }

                Text("标准版优先使用 worse_query（需签名带 App Group），失败时自动回退 hotd0g（需选择“我的 iPhone”中的文件夹作中转）。TrollStore 版使用 no-sandbox，无需中转。")
                    .font(.caption)
                    .foregroundColor(.csMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var logCard: some View {
        Card(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("访问日志").font(.headline)
                    Spacer()
                    Text("末尾 \(logTail.count) 字符").font(.caption2).foregroundColor(.csMuted)
                }
                Text(logTail.isEmpty ? "（暂无日志）" : logTail)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.csMuted)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func infoRow(_ title: String, value: String, tint: Color? = nil, monospaced: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundColor(.csMuted)
                .frame(width: 90, alignment: .leading)
            Text(value)
                .font(monospaced ? .system(size: 11, design: .monospaced) : .system(size: 13, weight: .medium))
                .foregroundColor(tint ?? .primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}
