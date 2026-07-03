# PaperReader 开发交接文档

生成时间：2026-07-01（首版），2026-07-01 更新。本文档供交接给其他 AI 工具（如 GPT）继续开发时使用，尽量还原完整上下文。

**这次更新的原因**：认证+订阅那条线（Sign in with Apple、StoreKit 订阅、后端部署）在首版文档写完之后，被完整测通了，旧待办清单已经严重过时。这版把状态全部同步成最新的，旧版本如果还留着副本，以这版为准。

## 项目是什么

论文速读（PaperReader），仿照 App Store 上的 "Scholaread"：把双栏排版的学术 PDF 本地重排成手机友好的单栏滚动阅读，配合 AI 摘要/翻译/问答。核心设计原则（用户明确要求）：**PDF 重排版是纯本地运算，零 AI 成本、零网络依赖**；AI 只用于摘要/翻译/问答，且只把本地已提取的纯文本发给后端（不传原始 PDF），payload 更小更快。

## 工作目录

```
/Users/heo/PaperReader/
├── project.yml              # xcodegen 工程描述文件
├── PaperReader.xcodeproj/    # xcodegen generate 生成，不要手动改，改 project.yml 后重新 generate
├── PaperReader/               # iOS App 源码
│   ├── PaperReaderApp.swift
│   ├── Models/
│   │   ├── PaperDocument.swift    # SwiftData 模型：文献库条目
│   │   └── ChatMessage.swift
│   ├── Services/
│   │   ├── PDFReflowEngine.swift  # 核心重排版引擎，612 行，见下方详细说明
│   │   ├── PDFLibraryManager.swift # PDF 导入/落盘管理
│   │   ├── PaperAIClient.swift    # 调用自家后端 /summarize /translate /ask
│   │   ├── AuthManager.swift      # Sign in with Apple 封装，已验证跑通
│   │   ├── SubscriptionManager.swift # StoreKit 2 订阅，已验证跑通
│   │   ├── KeychainStore.swift    # 只存 session token
│   │   └── AppConfig.swift        # 后端 Base URL 配置，默认 https://paper.wenzheng-app.cn
│   └── Views/
│       ├── LibraryView.swift      # 文献库首页，.fileImporter 导入 PDF
│       ├── ReflowReaderView.swift # 重排版阅读器 + AI 操作入口
│       ├── PDFViewerView.swift    # 原生 PDFKit 翻页视图（"原版"回退选项）
│       ├── SignInView.swift / PaywallView.swift
│       ├── SettingsView.swift / AIResultSheet.swift / PaperChatView.swift
├── backend/                   # FastAPI 后端，已部署且确认在跑
│   ├── app/
│   │   ├── main.py            # 路由：/auth/apple /subscription/verify /summarize /translate /ask
│   │   ├── auth.py            # 苹果 JWKS 验证 + session JWT 签发 + StoreKit 交易验证
│   │   ├── db.py              # sqlite3+WAL，users 表
│   │   ├── config.py          # 环境变量读取
│   │   ├── relay.py           # 调用 AI 中转 codex.miaomiaocode.com
│   │   └── apple_certs/AppleRootCA-G3.cer  # StoreKit 验签用苹果根证书
│   ├── requirements.txt
│   ├── .env                   # 真实密钥，已 gitignore，不要提交
│   ├── .env.example           # 字段占位说明
│   └── deploy/paperreader-api.service  # systemd 单元，已部署到远程服务器
├── PDF_REFLOW_MODIFICATIONS.md  # PDFReflowEngine 改动权威记录，改引擎前必读
└── HANDOFF.md                 # 本文档
```

**注意**：`/Users/heo/PaperReader` 目前**不是 git 仓库**（`git status` 报 `not a git repository`）。`HANDOFF.md` + `PDF_REFLOW_MODIFICATIONS.md` + `regression/reflow_snapshots/` 是仅有的变更追踪手段，没有 commit 历史可查。

**有三方可能同时在改这个项目**：这个 Claude Code 会话、GPT（用户主动找的）、以及 Xcode 自带的 "Claude Agent" 编程智能功能（2026-07-01 ~16:03 独立跑过一次 "Test Sign in with Apple and StoreKit sandbox" 测试会话，非本会话触发）。三方互相看不到对方的修改。接手前建议：`stat` 关键文件的修改时间、跑一遍 `regression/reflow_snapshots/run.sh verify` 确认没有意外回归，而不是假设文档说的就是当前状态。

## 已完成且验证过的功能

### iOS 前端
- PDF 导入（`.fileImporter`）+ 文献库列表（SwiftData 持久化）
- **文献删除**：swipe left → "删除" 按钮，`LibraryView.swift` 已补上（之前只有"重命名"，没有删除按钮）
- 原生 PDFKit 翻页查看器（"原版" 回退选项）
- 本地重排版阅读器（详见下方 PDFReflowEngine 部分）
- AI 摘要/翻译/问答：整页工具栏入口 + 段落长按菜单，见 `ReflowReaderView.swift`
- **Sign in with Apple（`AuthManager.swift`）—— 已在交互式 Simulator 里实测走通**：点击按钮 → 触发 `startSignIn()` → 拉起系统 Apple ID 授权 → 拿到 identity token → 换取后端 session token → 存 Keychain，全链路确认无误
- **StoreKit 2 订阅购买（`SubscriptionManager.swift`）—— 已在沙盒实测走通**，商品 ID `com.heo.PaperReader.monthly`。**未明确测过的子路径**：恢复购买（Restore Purchases）流程
- AI 功能门槛：未登录 → 弹登录页；已登录未订阅 → 弹付费页；登录+订阅有效 → 放行。本地重排版/阅读完全不受影响，永久免费不需要登录（代码层面确认 `ReflowPageViewModel`/`blockView`/翻页逻辑不引用 `auth`/`subscriptions`）

### 后端
- FastAPI + SQLite（WAL 模式），`users` 表记录订阅状态
- `POST /auth/apple`：验证 Apple identityToken（走苹果 JWKS），upsert 用户，签发自签 session JWT（30天有效期）
- `POST /subscription/verify`：用苹果官方 `app-store-server-library` 验证 StoreKit 2 交易 JWS（只需要苹果公开根证书，不需要 App Store Server API key），更新订阅状态
- `POST /summarize` `/translate` `/ask`：都挂了 `get_current_subscriber` 依赖（未登录 401，未订阅 403），调用 AI 中转 `codex.miaomiaocode.com`（OpenAI 兼容格式，模型 `gpt-5.4`）
- **已部署到远程服务器并确认在跑**：腾讯云轻量服务器 `81.70.191.248`（跟心研早报共用同一台机器），`ubuntu` 用户，`/home/ubuntu/paperreader_backend/`，systemd 单元 `paperreader-api.service`，绑定 `127.0.0.1:8001`（心研早报用的是 `:8000`，两者互不冲突，都还没对公网开放）。`journalctl -u paperreader-api` 确认过干净重启、401 门槛行为正确
- 部署方式是手动 `tar` 打包 + `scp` + 远程跑 `pip install` + `systemctl`（项目没有 git，服务器也只认密码不认 key，没法自动化，每次部署都要人工过一遍）
- **踩过的坑**：`systemctl enable --now` 对一个已经在跑的服务不会触发重启——文件传上去了但内存里跑着的还是旧代码，每次重新部署完一定要显式 `sudo systemctl restart paperreader-api`，然后再验证

## 用户明确给过的指示（务必遵守，不要自作主张跳过）

1. **不要做真机测试** —— 这台 Mac 装了 Xcode-beta，**确认有可交互的 Simulator GUI**（早期以为没有，是误判，`ps aux`/`find` 从 Bash 里看不到 Simulator 进程是环境隔离的假象，实际用 `xcrun simctl` 操作、或直接让用户在 Xcode-beta 里操作都是有效的）。可以用交互式 Simulator 做任何测试，但**不要用 `devicectl` 连真机**，这条线一直没变过。
2. ~~"App 内购买项目最后再做"~~ —— **这条已经解除**，用户已经主动去 Apple Developer 后台确认了 Sign In with Apple capability（一直开着），并在 App Store Connect 创建了订阅商品，两边都已验证可用。不用再当作"不能碰"的禁区。
3. **修 PDFReflowEngine 这类启发式算法 bug 时，要用真实文档 broad corpus 诊断，不要对着单个新样例瞎调参数**——这条是用户在这个项目里吃过两次亏后明确要求的。已经存了对应的 memory（`~/.claude/projects/-Users-heo/memory/feedback-diagnose-with-broad-corpus.md`）。

## PDFReflowEngine 现状

`PaperReader/Services/PDFReflowEngine.swift`（612 行）用 PDFKit 的逐字符几何信息重建双栏 PDF 的单栏阅读顺序，全程本地运算。**权威的改动记录是 `PDF_REFLOW_MODIFICATIONS.md`，改这个文件之前必读，不要只看这份 HANDOFF 的摘要。**

现状摘要：正文页逻辑稳定；标题页的"窄边栏+宽主栏"非对称布局（Frontiers 期刊那种）已经有专门处理（`detectAsymmetricSidebarLayout` 等），触发条件刻意收得很窄，14 篇语料里只在 1 页上触发；回归快照工具 `regression/reflow_snapshots/run.sh verify` 5/5 通过。

**Claude 审查过这部分新代码，留了两个 PLAUSIBLE 级别、优先级不高的发现（都没有修，可以按需处理）**：
1. `detectAsymmetricSidebarLayout`（约 234 行）：`boundary` 和 `mainStart` 两个值是从各自独立排序的数组里分别取中位数的，虽然它们是按行成对采集的，独立取中位数不保证拼出来的这一对值真的对应某一行的真实几何——下游有 ±55/±25/±20 的容差窗口兜底，真实标题页的边栏格式通常也很规整，所以实际影响大概率很小。
2. `mergeOrphans`（约 358 行）：合并 orphan 碎片时会直接修改目标行的字符列表，导致该行的 x 范围跟着变宽；同一次调用里后处理的 orphan 会拿到"变宽后"的范围去匹配，而不是原始范围，存在合并顺序影响结果的可能性。这跟 round-1 `mergeStrayFragments` 那次记录在案的级联合并问题是同一类，只是这次载体是 x-range 而不是阈值。触发面很窄（全语料库只 1 页触发这条路径），orphan 本身也很小（≤3 字符或 ≤12pt 宽），实际影响有限。

还没解决、明确不追的（详见 `PDF_REFLOW_MODIFICATIONS.md` 和 `pdf-reflow-engine-debugging.md` memory）：页底复杂混排整行、标题跨行无空格断词、普通页面的页边 running-head 串入正文行。

## 网络/部署相关，还没解决的

1. **`paper.wenzheng-app.cn`（App 默认 Base URL）目前没有 DNS 记录**，解析不到任何 IP。同一个根域名下的 `api.wenzheng-app.cn` 是**心研早报**的域名（已经在心研早报的 iOS 代码里硬编码），已经能解析到 `81.70.191.248`——**不要把 PaperReader 也指向 `api.` 这个子域名**，这个坑本次会话踩过一次又改回来了。要用的话需要在 DNSPod 里给 `paper` 单独加一条 A 记录指向同一台服务器。
2. 就算 DNS 配好，服务器的 80/443 端口目前还没对外开放——同一台机器上心研早报也卡在这个问题上，是 ICP 备案没过导致的外部限制，不是代码问题，等备案下来再处理。
3. 备案通过、端口打开之后，这台服务器上会同时跑两个后端（心研早报 `:8000`、PaperReader `:8001`），需要一层 nginx（或类似反向代理）按域名分流到对应端口——**这层目前完全不存在**，需要单独搭。
4. 目前测试这条链路用的是 SSH 隧道：`ssh -L 18001:127.0.0.1:8001 ubuntu@81.70.191.248`，然后把 App 的 Settings → Base URL 改成 `http://127.0.0.1:18001`（`Info.plist` 已经开了 `NSAllowsLocalNetworking`，不需要再改）。模拟器和 Mac 共享网络栈，这个方式对模拟器有效，对真机无效。

## 待办清单（接手方可以直接对照，已经过时的旧清单全部作废）

- [ ] （可选，低优先级）处理上面提到的两个 PLAUSIBLE 级别 PDFReflowEngine 发现，或者干脆不管
- [ ] 给 `paper.wenzheng-app.cn` 在 DNSPod 加 A 记录（指向 `81.70.191.248`），跟 `api.` 那条并存、不要复用
- [ ] 备案通过、80/443 端口打开后，需要搭一层 nginx 按域名把 `paper.wenzheng-app.cn` → `:8001`、`api.wenzheng-app.cn` → `:8000` 分流
- [ ] StoreKit 的"恢复购买"流程还没明确测过，只测了全新购买
- [ ] 真机测试完全没做过（用户目前不要求，但正式提交 App Store 审核前必须至少装一台真机确认签名/证书没问题——模拟器不能代表真机的签名/证书行为）
- [x] 已清理：`PaywallView` 每次弹出时会清空上一次的 `errorMessage`，避免显示过期错误提示
- [x] 已清理：后端 StoreKit 验证当前不消费 `APP_STORE_KEY_ID`/`APP_STORE_ISSUER_ID`/`APP_STORE_PRIVATE_KEY_PATH`，已从 `config.py` 和 `.env.example` 移除占位。真实 `.env` 如果还留着这三个字段，不影响运行，但可以在下次部署时人工删掉
- [ ] 正式上架前的常规准备完全没开始：App 图标、截图、隐私清单/App Privacy 问卷、TestFlight（如果需要）——这些是标准 App Store 提交流程，不是这个项目特有的坑，随时可以开始但目前都还没做
- [ ] 如果接手方要用 git 管理这个项目，目前还没有 `git init`
