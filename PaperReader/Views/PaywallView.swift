import SwiftUI
import StoreKit

struct PaywallView: View {
    @ObservedObject private var subscriptions = SubscriptionManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                Image(systemName: "sparkles")
                    .font(.system(size: 50))
                    .foregroundStyle(.tint)

                VStack(spacing: 8) {
                    Text("AI 会员")
                        .font(.title2.bold())
                    Text("解锁本地 AI 分析（摘要/翻译/问答/图表解读），模型在你的手机上运行，论文内容不出设备、次数不限。重排版阅读始终免费。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                if let product = subscriptions.product {
                    VStack(spacing: 12) {
                        Text(product.displayPrice + " / 月")
                            .font(.title3.bold())

                        Button {
                            Task { await subscriptions.purchase() }
                        } label: {
                            if subscriptions.isPurchasing {
                                ProgressView().frame(maxWidth: .infinity)
                            } else {
                                Text("订阅").frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(subscriptions.isPurchasing)
                    }
                    .padding(.horizontal, 32)
                } else {
                    ProgressView()
                }

                Button("恢复购买") {
                    Task { await subscriptions.restorePurchases() }
                }
                .font(.footnote)

                if let error = subscriptions.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 32)
                }

                Spacer()
                Spacer()
            }
            .frame(maxWidth: 480) // keeps the card from stretching edge-to-edge on iPad
            .frame(maxWidth: .infinity)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .task {
            subscriptions.clearError()
            await subscriptions.loadProduct()
        }
        .onChange(of: subscriptions.isSubscribed) { _, subscribed in
            if subscribed { dismiss() }
        }
    }
}
