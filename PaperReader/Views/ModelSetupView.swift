import SwiftUI

/// First-run model installation sheet: shown when an AI action is attempted
/// before the on-device model has been downloaded. One model, one button.
struct ModelSetupView: View {
    @ObservedObject private var modelStore = ModelStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Spacer()

                if !DeviceCapability.supportsLocalModel {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 44))
                        .foregroundStyle(.orange)

                    Text("此设备暂不支持本地 AI 模型")
                        .font(.title3.bold())

                    Text("本地大模型需要 8GB 及以上运行内存才能流畅运行，你的设备内存较小，勉强运行也容易卡顿、发热、被系统强制关闭。建议改用「设置」里的「自定义 API」，连接你自己的云端服务。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                } else {
                    Image(systemName: "cpu")
                        .font(.system(size: 44))
                        .foregroundStyle(.tint)

                    Text("下载本地 AI 模型")
                        .font(.title3.bold())

                    Text("AI 功能完全在你的设备上运行（Qwen3-VL-2B），论文内容不会离开设备。只需下载一次，之后完全离线可用。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)

                    Text(String(format: String(localized: "%@，建议在 Wi-Fi 下下载"), ModelStore.totalSizeDescription))
                        .font(.caption)
                        .foregroundStyle(.tertiary)

                    if modelStore.isDownloading, let progress = modelStore.downloadProgress {
                        VStack(spacing: 8) {
                            ProgressView(value: progress)
                                .padding(.horizontal, 40)
                            Text(String(format: String(localized: "正在下载%@ %d%%"),
                                        modelStore.downloadStage == 2
                                            ? String(localized: "视觉组件（第2/2个文件）")
                                            : String(localized: "模型（第1/2个文件）"),
                                        Int(progress * 100)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("取消下载") { modelStore.cancelDownload() }
                                .font(.caption)
                        }
                    } else if modelStore.isInstalled {
                        Label("模型已安装", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button("完成") { dismiss() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button {
                            modelStore.download()
                        } label: {
                            Label("开始下载", systemImage: "arrow.down.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .padding(.horizontal, 40)

                        Link("在 ModelScope 查看模型", destination: ModelStore.modelScopePageURL)
                            .font(.caption)
                    }

                    if let error = modelStore.downloadError {
                        Text(String(format: String(localized: "下载失败：%@"), error))
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 28)
                    }
                }

                Spacer()
                Spacer()
            }
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
