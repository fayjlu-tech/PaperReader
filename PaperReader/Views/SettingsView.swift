import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var subscriptions = SubscriptionManager.shared
    @ObservedObject private var modelStore = ModelStore.shared
    @State private var showingPaywall = false
    @State private var showingModelSetup = false
    @State private var showingDeleteConfirm = false

    @State private var byokEnabled = BYOKConfig.isEnabled
    @State private var byokProvider = BYOKConfig.provider
    @State private var byokBaseURL = BYOKConfig.baseURL
    @State private var byokModel = BYOKConfig.model
    @State private var byokAPIKey = BYOKConfig.apiKey
    @State private var byokWebSearchEnabled = BYOKConfig.webSearchEnabled
    @State private var isTestingByok = false
    @State private var byokTestResult: String?

    var body: some View {
        NavigationStack {
            List {
                // ── Subscription ──────────────────────────────────────────────
                Section("订阅") {
                    LabeledContent("订阅状态") {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(subscriptions.isSubscribed ? .green : .orange)
                                .frame(width: 8, height: 8)
                            Text(subscriptions.isSubscribed ? "已订阅" : "未订阅")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !subscriptions.isSubscribed {
                        Button("订阅 AI 会员（本地模型不限次数）") {
                            showingPaywall = true
                        }
                    } else {
                        Button("管理订阅") {
                            if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                }

                // ── Local model ─────────────────────────────────────────────
                Section {
                    LabeledContent("检测到的内存") {
                        Text(String(format: "%.2f GB", DeviceCapability.physicalMemoryGB))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !DeviceCapability.supportsLocalModel {
                        Label("此设备内存不足以运行本地模型", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        LabeledContent("Qwen3-VL-2B") {
                            if modelStore.isInstalled {
                                Label("已安装", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            } else {
                                Text("未下载")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if modelStore.isDownloading, let progress = modelStore.downloadProgress {
                            VStack(alignment: .leading, spacing: 4) {
                                ProgressView(value: progress)
                                HStack {
                                    Text(String(format: String(localized: "下载中 %d%%"), Int(progress * 100)))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("取消") { modelStore.cancelDownload() }
                                        .font(.caption2)
                                }
                            }
                        } else if !modelStore.isInstalled {
                            Button(String(format: String(localized: "下载模型（%@）"), ModelStore.totalSizeDescription)) {
                                showingModelSetup = true
                            }
                        } else {
                            Button("删除模型文件", role: .destructive) {
                                showingDeleteConfirm = true
                            }
                        }
                        if let error = modelStore.downloadError {
                            Text(String(format: String(localized: "下载失败：%@"), error))
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                } header: {
                    Text("本地模型")
                } footer: {
                    Text(DeviceCapability.supportsLocalModel
                         ? "AI 分析在你的设备上运行，论文内容不离开设备，下载一次后完全离线可用。"
                         : "本地大模型需要 8GB 及以上运行内存。你的设备内存较小，建议改用下方的「自定义 API」连接你自己的云端服务。")
                }

                // ── Custom API (BYOK) ───────────────────────────────────────
                Section {
                    Toggle("使用自定义 API", isOn: $byokEnabled)
                        .onChange(of: byokEnabled) { _, newValue in
                            BYOKConfig.isEnabled = newValue
                        }
                    if byokEnabled {
                        Picker("接口格式", selection: $byokProvider) {
                            Text("OpenAI").tag("openai-chat")
                            Text("Anthropic").tag("anthropic")
                        }
                        .onChange(of: byokProvider) { _, newValue in
                            BYOKConfig.provider = newValue
                        }
                        TextField("Base URL", text: $byokBaseURL)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .onChange(of: byokBaseURL) { _, newValue in
                                BYOKConfig.baseURL = newValue
                            }
                        TextField("模型名称", text: $byokModel)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .onChange(of: byokModel) { _, newValue in
                                BYOKConfig.model = newValue
                            }
                        SecureField("API Key", text: $byokAPIKey)
                            .onChange(of: byokAPIKey) { _, newValue in
                                BYOKConfig.apiKey = newValue
                            }
                        Toggle("AI 问答时启用联网搜索", isOn: $byokWebSearchEnabled)
                            .onChange(of: byokWebSearchEnabled) { _, newValue in
                                BYOKConfig.webSearchEnabled = newValue
                            }

                        Button {
                            Task { await testByokConnection() }
                        } label: {
                            if isTestingByok {
                                HStack {
                                    ProgressView()
                                    Text("测试中…")
                                }
                            } else {
                                Text("连接测试")
                            }
                        }
                        .disabled(isTestingByok || byokBaseURL.isEmpty || byokAPIKey.isEmpty || byokModel.isEmpty)

                        if let byokTestResult {
                            Text(byokTestResult)
                                .font(.caption)
                                .foregroundStyle(byokTestResult.hasPrefix("✅") ? .green : .red)
                        }
                    }
                } header: {
                    Text("自定义 API")
                } footer: {
                    Text("开启后，AI 功能改为从设备直接连接你填写的云端服务（不再使用本地模型），不受订阅限制。「联网搜索」只对 AI 问答生效，且需要你填写的服务本身支持内置联网搜索（如 OpenAI 官方接口或兼容中转），否则会被对方忽略。本地模型无法联网。")
                }

                // ── About ───────────────────────────────────────────────────
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 50))
                            .foregroundStyle(.tint)
                        Text("爱读文献")
                            .font(.title2.bold())
                        Text("双栏论文重排版 · 本地 AI 摘要/翻译/问答")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }

                Section("关于") {
                    Text("PDF 重排版（双栏转单栏）完全在本机完成，不需要网络。AI 摘要、翻译、问答和图表解读默认由手机上的本地大模型完成，论文内容不会离开设备；只有开启「自定义 API」时，你主动发起的操作才会把对应文字发送给你自己填写的服务。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("AI 生成的摘要、翻译和问答仅供参考，可能存在理解偏差，请以论文原文为准。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showingPaywall) {
                PaywallView()
            }
            .sheet(isPresented: $showingModelSetup) {
                ModelSetupView()
            }
            .confirmationDialog("删除已下载的模型文件？", isPresented: $showingDeleteConfirm, titleVisibility: .visible) {
                Button("删除", role: .destructive) { modelStore.deleteModel() }
            } message: {
                Text("删除后 AI 功能将不可用，需要重新下载。")
            }
        }
    }

    private func testByokConnection() async {
        isTestingByok = true
        byokTestResult = nil
        defer { isTestingByok = false }

        let credentials = RelayCredentials(
            provider: byokProvider, baseURL: byokBaseURL, apiKey: byokAPIKey, model: byokModel
        )
        do {
            _ = try await DirectAIClient.testConnection(credentials: credentials)
            byokTestResult = "✅ " + String(localized: "连接成功")
        } catch {
            byokTestResult = "❌ " + String(format: String(localized: "连接失败：%@"), error.localizedDescription)
        }
    }
}
