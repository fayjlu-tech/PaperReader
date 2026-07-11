# Xcode Cloud 构建指南 - PaperReader

## 概述

Xcode Cloud 是 Apple 提供的 CI/CD 服务，可自动构建、测试和分发 iOS 应用。

## 前置要求

1. **Apple Developer 账号**：需要付费的 Apple Developer 账号
2. **Git 仓库**：项目必须在 GitHub、Bitbucket 或 GitLab 上
3. **Xcode 15+**：用于配置 Xcode Cloud

## 设置步骤

### 第一步：将项目推送到 Git 仓库

```bash
cd /Users/heo/PaperReader

# 初始化 Git（如果尚未初始化）
git init

# 添加所有文件（排除不需要的）
echo -e ".DS_Store\n*.xcuserstate\n*.xcworkspace/xcuserdata\nbuild/\n.venv/\n.venv_api/" > .gitignore

git add .
git commit -m "Initial commit: PaperReader"

# 添加远程仓库（替换为您的仓库地址）
git remote add origin https://github.com/YOUR_USERNAME/PaperReader.git
git push -u origin main
```

### 第二步：在 App Store Connect 中启用 Xcode Cloud

1. 登录 [App Store Connect](https://appstoreconnect.apple.com)
2. 进入 **Xcode Cloud** → **My Apps**
3. 点击您的 App (PaperReader)
4. 在左侧菜单选择 **Xcode Cloud** → **Builds**
5. 点击 **Create Build Configuration** 或使用 Xcode 菜单

### 第三步：在 Xcode 中配置 Xcode Cloud

1. 用 Xcode 打开项目：
   ```bash
   open PaperReader.xcodeproj
   ```

2. 菜单栏选择 **Product** → **Xcode Cloud** → **Create Workflow**

3. 配置工作流：
   - **Build**: 选择 `PaperReader` scheme
   - **Test**: 选择 `PaperReaderTests`
   - **Archive**: Release 配置

4. 设置触发条件：
   - 推送到 main 分支时自动构建
   - Pull Request 时运行测试

### 第四步：配置构建产物

在 Xcode Cloud 工作流中：

| 设置项 | 值 |
|--------|-----|
| Scheme | PaperReader |
| Configuration | Release |
| Device | iOS Simulator (测试用) |
| Deployment Target | iOS 17.0 |
| Team | 3TT2U862VL |

## 依赖处理

### Frameworks (本地)

`llama.xcframework` 已在项目中：
- 路径：`Frameworks/llama.xcframework`
- Xcode Cloud 会自动处理

### SPM 依赖

如果使用 Swift Package Manager，Xcode Cloud 会自动解析 `Package.swift`。

### CocoaPods

如果使用 CocoaPods，确保 `Podfile` 存在，Xcode Cloud 会自动运行 `pod install`。

## App Store 分发

### 创建分发工作流

1. 在 Xcode Cloud 工作流中添加 **Distribute** 操作
2. 选择分发目标：
   - **App Store Connect**: TestFlight / App Store
   - **External Testing**: 外部测试

### 签名配置

Xcode Cloud 使用 App Store Connect 中的证书和描述文件：

1. 在 App Store Connect → **Certificates, Identifiers & Profiles** 创建分发证书
2. 在 Xcode Cloud 工作流中选择：
   - **Signing Method**: Automatic
   - **Team**: 3TT2U862VL

## 环境变量（可选）

如果需要设置环境变量（如 API 密钥），在 Xcode Cloud 工作流中：

1. 进入工作流设置
2. 选择 **Environment Variables**
3. 添加变量（注意：敏感信息使用 Secret）

## 常见问题

### Q: Xcode Cloud 找不到项目？
A: 确保项目已推送到 Git 仓库，Xcode Cloud 需要从 Git 获取代码。

### Q: 构建失败找不到 framework？
A: 确保 `llama.xcframework` 在 `Frameworks/` 目录，且被正确添加到项目中。

### Q: 代码签名失败？
A: 检查 App Store Connect 中的证书状态，确保 Team ID 正确 (3TT2U862VL)。

## 参考文档

- [Xcode Cloud 文档](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts)
- [Xcode Cloud 工作流配置](https://developer.apple.com/documentation/xcode/configuring-your-xcode-cloud-workflow)
- [App Store Connect API](https://developer.apple.com/documentation/appstoreconnectapi)
