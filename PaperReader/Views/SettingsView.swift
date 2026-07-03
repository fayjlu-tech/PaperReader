import SwiftUI

struct SettingsView: View {
    @State private var baseURL: String = AppConfig.baseURL
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = AuthManager.shared
    @State private var showingSignIn = false

    var body: some View {
        NavigationStack {
            Form {
                Section("账号") {
                    if auth.isSignedIn {
                        Button("退出登录", role: .destructive) {
                            auth.signOut()
                        }
                    } else {
                        Button("使用 Apple 账号登录") {
                            showingSignIn = true
                        }
                    }
                }

                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 50))
                            .foregroundStyle(.tint)
                        Text("论文速读")
                            .font(.title2.bold())
                        Text("双栏论文重排版 · AI 摘要/翻译/问答")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }

                Section("关于") {
                    Text("PDF 重排版（双栏转单栏）完全在本机完成，不需要网络、不依赖 AI，导入的论文内容不会离开设备。只有你主动发起的摘要、翻译、提问操作会把对应文字发送给后端处理。")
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

                Section("后端服务") {
                    TextField("Base URL", text: $baseURL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        AppConfig.baseURL = baseURL
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(isPresented: $showingSignIn) {
                SignInView()
            }
        }
    }
}
