import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @EnvironmentObject private var model: CarrierSwitchModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var logTail = ""

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        Card(padding: 17) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("当前环境").font(.headline)
                                if model.status == nil {
                                    HStack(spacing: 8) { ProgressView(); Text("正在读取文件状态…").foregroundColor(.csMuted) }
                                }
                                ForEach(model.diagnosticRows) { row in
                                    HStack(alignment: .top, spacing: 12) {
                                        Text(row.title).font(.caption.weight(.medium)).foregroundColor(.csMuted).frame(width: 90, alignment: .leading)
                                        Text(row.value)
                                            .font(row.monospaced ? .system(size: 11, design: .monospaced) : .system(size: 13, weight: .medium))
                                            .foregroundColor(row.tint ?? .primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .textSelection(.enabled)
                                        Spacer(minLength: 0)
                                    }
                                }
                                if let error = model.statusAccessErrorText {
                                    Divider()
                                    Text(error).font(.system(size: 11, design: .monospaced)).foregroundColor(.csOrange).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }

                        Card(padding: 15) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("排查操作").font(.headline)
                                HStack(spacing: 10) {
                                    Button {
                                        model.refresh()
                                        logTail = String(wq_log_text().suffix(6500))
                                    } label: {
                                        Label(model.isRefreshing ? "检测中…" : "重新检测", systemImage: "arrow.clockwise")
                                            .font(.subheadline.weight(.semibold)).foregroundColor(.white)
                                            .padding(.horizontal, 14).padding(.vertical, 10)
                                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.csAccent))
                                    }
                                    .buttonStyle(CSPlainButtonStyle())
                                    .disabled(model.isRefreshing)

                                    if model.status?.accessReady != true {
                                        Button { model.pendingOpenFolderPicker = true; dismiss() } label: {
                                            Label("选择中转文件夹", systemImage: "folder").font(.subheadline.weight(.medium)).foregroundColor(.csAccent).padding(.vertical, 10)
                                        }
                                        .buttonStyle(CSPlainButtonStyle())
                                    }
                                }
                                Text("标准版优先使用 worse_query（需签名带 App Group），失败时自动回退 hotd0g（需选择“我的 iPhone”中的文件夹作中转）。TrollStore 版使用 no-sandbox，无需中转。")
                                    .font(.caption).foregroundColor(.csMuted).fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        Card(padding: 15) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text("访问日志").font(.headline)
                                    Spacer()
                                    Text("末尾 \(logTail.count) 字符").font(.caption2).foregroundColor(.csMuted)
                                }
                                Text(logTail.isEmpty ? "（暂无日志）" : logTail)
                                    .font(.system(size: 10, design: .monospaced)).foregroundColor(.csMuted)
                                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        Text("诊断内容只在本机生成，不会自动上传。").font(.caption2).foregroundColor(.csMuted).padding(.horizontal, 2)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 14)
                }
            }
            .navigationTitle("信息与诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.foregroundColor(.csAccent) }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(copied ? "已复制" : "复制") {
                        Task { UIPasteboard.general.string = await model.loadDiagnosticsText(); copied = true }
                    }
                    .foregroundColor(.csAccent)
                }
            }
        }
        .onAppear { logTail = String(wq_log_text().suffix(6500)) }
    }
}
