# diag_layout — 版面模型原型（重排 v2 路线验证）

**这是一个独立原型，不属于生产代码，不会被 App 编译进去。** 目的是回答重排版重设计方案里唯一的关键未知数：

> 一个开源的文档版面分析模型，能不能在真实医学期刊页面上，把 标题 / 作者栏 / 摘要 / 正文栏 / 图 / 图注 / 表 / 页眉页脚 这些区域框对？

如果能，就可以用「版面模型分区 → 区域内排序」取代现在 `PDFReflowEngine` 纯几何猜测那一层，一次性消灭标题页、非对称边栏、页边 running-head 等所有长尾难题。如果框不准，就说明这条路对医学期刊泛化不行，维持现状。

**结论：这条路已验证可行，且端到端跑通。** 完整结果与逐轮过程见 `RESULTS.md`（先读它顶部的「当前状态综述」）。本 README 只做工具入口说明。

## 用的什么

- **版面模型**：`ds4sd/docling-layout-heron`（IBM Docling，RT-DETR v2；**权重 apache-2.0、代码 MIT**，可闭源付费上架）。第一轮试过 DocLayout-YOLO，效果同样好但是 AGPL-3.0 不能上架，第二轮已换成 heron 并复验质量追平——所以 `run_layout.py`（DocLayout-YOLO 的老脚本）已弃用，别再跑它。
- **渲染**：poppler `pdftoppm`，150dpi。App 里最终会换成 PDFKit 渲染（几何一致），原型阶段用 poppler 更快。
- **环境**：`scratchpad/layoutenv` venv（临时，会被清理，重建见下）。**注意 coremltools 只支持到 Python 3.11**——真要把 heron 转 CoreML 打进 App，需要另开一个 3.11 环境，这是原型之外的工程步骤。

## 三个脚本（接力流水线）

| 脚本 | 作用 |
|---|---|
| `run_layout_docling.py` | 渲染 + 跑 heron，输出带彩色区域框的标注 PNG，供**人工核对**模型框得准不准 |
| `dump_layout_boxes.py` | 同一个 heron 模型，把框写成 `layout_boxes.json`，供下游 Swift 装配层读取 |
| `diag_assemble/main.swift` | 第三层装配（独立 driver，只读复用生产 `PDFReflowEngine.swift`）：把 heron 框 + 字符行几何路由成阅读顺序，并与现有几何引擎并排对比 |

**确切命令、参数、dpi 对齐要求、回归金快照工具** 全在 `RESULTS.md` 的「复现」段（四步：核对 → 导出 → 装配对比 → 回归防护），这里不重复，避免两处走样。

## 评估看什么

1. 双栏正文页：两个正文栏是不是各自独立框出（而不是糊成一块或被切碎）
2. 标题页：标题、作者、摘要、以及 Frontiers 那种窄边栏元数据，是不是各归其类
3. 图/表：是不是被单独框出（顺带解决 v1 一直没做的图表显示）
4. 页眉页脚（Page-header / Page-footer 类）：是不是被识别出来好剔除
5. 漏检/误检率：有没有整块正文没框到，或把正文误判成图

## venv 重建

```bash
python3 -m venv <scratchpad>/layoutenv
<scratchpad>/layoutenv/bin/pip install docling-ibm-models huggingface_hub torch pillow
# poppler（pdftoppm）用 Homebrew：brew install poppler
```

heron 权重首次运行时由 `snapshot_download(repo_id="ds4sd/docling-layout-heron")` 自动拉取并缓存。换 heron 之外的模型时，改 `run_layout_docling.py` / `dump_layout_boxes.py` 里 `snapshot_download` 那几行即可，下游 Swift 装配层不用动。
