# 版面模型原型结果（2026-07-02）

## 当前状态综述（读这一段即可，下面是逐轮的过程记录）

本文档按时间顺序追加了十轮工作，早期章节的结论已被后文推翻，**以本节为准**：

- **架构已端到端验证通过，效果决定性优于现有纯几何引擎。** 三层重排 v2（extract → layout-segment → assemble）在真实医学期刊首页（重排最难的一类）上跑通，标题页、非对称边栏、页面中途通栏转双栏这些几何引擎攻不下的长尾，版面模型用单一代码路径原生处理。
- **模型已选定：`ds4sd/docling-layout-heron`（RT-DETR v2，权重 apache-2.0 / 代码 MIT），可闭源付费上架。** 第一轮用的 DocLayout-YOLO 效果同样好但是 AGPL-3.0，第二轮已换成 heron 并复验质量追平，授权硬阻碍已解除。
- **三层各自的落点**：
  - Layer 1 提取：复用生产已验证的 `PDFReflowEngine.extractRows(page:)` 字符行几何，不重造。
  - Layer 2 分区：heron 版面模型，conf≥0.55 去重叠框。
  - Layer 3 装配：`diag_assemble/main.swift`（独立 driver，**不碰生产代码**）——按整行路由进区域 + 通用列聚类定序。
- **验证语料**：STEMI-CMR 19 篇 + FAI 5 篇的首页，含 Frontiers 非对称边栏、Circ/AHA 通栏转双栏、JACC 窄栏距双栏等多出版商模板。
- **原型验证阶段（第一~四轮）未碰生产代码；第五~八轮已工程化落地**：装配逻辑接进生产 `PDFReflowEngine`（`reflowUsingLayoutModel` + fallback），并在真机首测后修复了四个装配 bug（见第六~八轮）。生产 `reflow(page:)` 现为「模型可信→heron 装配，否则→原几何引擎」双路结构。第八轮补上跨区域断词缝合，标题末词/邮编/日期这类被 heron 切在两区之间的词不再被撕开。

**工程化进度（2026-07-02，第五~六轮）**：
1. ✅ **CoreML 转换已完成**（见下文「第五轮」）。heron RT-DETR v2 → `HeronLayout.mlpackage`，与 PyTorch 逐框精确对齐（max|Δbox|=0px、max|Δconf|=0.0000）。**过去写的「coremltools 只到 Python 3.11」是错的**——coremltools 9.0 在 Python 3.12 正常工作，真正的坑是 torch 版本（须 ≤2.7.0）和 fp16（须强制 fp32）。模型 164MB（fp32）。
2. ✅ **Swift 端推理+后处理已封装并验证**：`PaperReader/Services/LayoutModel.swift`，输出与 Python CoreML 参考在同页对齐（标签/坐标 1px 内一致）。
3. ⏳ 端上神经引擎速度实测：Mac 上 18ms/页（fp32 走 GPU，非 ANE）；真机待测。
4. ✅ **回落策略已实现**（见下文「第六轮」）：`PDFReflowEngineLayout.swift` 里三重 fallback 门——模型不可用（Bundle 无 `.mlmodelc`，如 CLI/harness 环境）、区域为空、或 >50% 字符无法归入任一区域，任一命中即返回 nil，`reflow(page:)` 无缝落回现有几何引擎。现有引擎完整保留。极端页显示原版 PDF 由 UI 层入口负责，未动。
5. ✅ **装配逻辑已接进生产 `PDFReflowEngine`**（见下文「第六轮」）：`reflow(page:)` 顶部先试 `reflowUsingLayoutModel(page:rows:)`，返回非 nil 用模型结果，否则落回几何。两套金快照（`regression/reflow_snapshots/` 5/5、`diag_assemble/snapshot.sh` 24/24）均通过——模型缺席时几何输出逐字节不变。
6. （可选优化）NMS/后处理去重原型是裸框靠 conf 阈值粗去重；fp16 选择性量化可减半体积并上 ANE（当前全 fp32 因 RT-DETR 对 fp16 敏感）。

**已知长尾局限（不影响架构结论，未继续追）**：竖排水印文字、上标作者编号、drop-cap 首字母被框成 Picture 丢字、极窄三栏排版目前只做一次二分裂不递归。

---

## 怎么测的

- 模型：DocLayout-YOLO（DocStructBench 权重），CPU 推理
- 渲染：poppler `pdftoppm`，150dpi
- 语料：`~/Desktop/文献/STEMI-CMR/` 全部 19 篇 PDF 的**首页**（首页是重排最难的一类——标题/作者/摘要/边栏/图混排 + 页面中途通栏转双栏）
- 输出：`out/*.png`（原页 + 彩色区域框）+ `out/summary.json`

## 结果

19/19 页全部检测到结构化区域，每页都正确框出 title + 正文块，多数还识别出页眉页脚（abandon 类，正好用来剔除）和图。

逐张人工核对了 4 张，覆盖 4 个不同出版商模板，全部完美：

| 样本 | 期刊模板 | 难点 | 结果 |
|---|---|---|---|
| 05 Diagnostic_performance | Frontiers | 非对称窄边栏 + 右栏大标题（**当年打垮几何引擎、需专门写 `detectAsymmetricSidebarLayout` 还带已知 bug 的那一页**） | 边栏每块元数据各自成框、标题单框、作者/单位/摘要各段分开，全对 |
| 11 Optimized_Prognosis | Circ / AHA | 上半页通栏（标题/摘要）→ 下半页双栏正文的**中途切换** | 通栏元素框成通栏、下方左右两栏各自分开，全对 |
| 13 Prognostic_Implications | JACC / Elsevier | 首页右上角带 Central Illustration 缩略图 | 图单独框成 figure，其余结构全对 |
| 18 Real-World Liver T1 | Wiley | 又一套边栏元数据布局 + 通栏转双栏 | 全对 |

**关键点**：这四种模板正是"每个出版商一套排版规则"的长尾，几何引擎无法跨模板泛化、只能一个个 case 硬写。版面模型用**单一代码路径**全部搞定。所有当年攻不下的难题——非对称边栏、页面中途通栏转双栏、各出版商元数据布局、首页配图——模型原生处理。

## 落地前必须解决的阻碍

1. **授权（硬阻碍）**：DocLayout-YOLO 基于 ultralytics YOLO，是 **AGPL-3.0**。闭源上架的付费 App 不能直接用。原型证明的是「本地版面模型」这条路可行，不是「必须用这个模型」。上架前需二选一：
   - 换宽松授权的版面模型（PP-DocLayout Apache-2.0；或 PubLayNet 训练的 Detectron2/LayoutParser 模型），用**同一套 `run_layout.py` 换权重重跑一遍**验证效果不掉；
   - 或购买 DocLayout-YOLO 商业授权。
2. **CoreML 转换**：coremltools 只支持到 Python 3.11（本原型用的 3.14 装不了）。真要打进 App 需另开 3.11 环境做 `.pt`/`.onnx` → CoreML。模型约 20–40MB。
3. **端上推理速度**：本次是 Mac CPU；iPhone 神经引擎理论上更快，但尚未实测。
4. **降级策略**：模型置信度低/覆盖不全的页 → 回落现有几何引擎（标准双栏正文页本来就稳）；极端页 → 显示原版 PDF（UI 已有入口）。现有引擎保留为 fallback，不删。

## 宽松授权模型复验（2026-07-02，第二轮）

上面 1 号阻碍（AGPL）的解法已验证。换用 **IBM Docling 的版面模型 `ds4sd/docling-layout-heron`**（RT-DETR v2；**权重 apache-2.0**，代码 MIT——闭源付费上架完全可用），用 `run_layout_docling.py` 在同一批 19 篇首页重跑：

- **结论：换成可上架的宽松授权模型后，检测质量追平 DocLayout-YOLO。** 17 个版面类别（Title/Text/Section-header/Caption/Picture/Table/Page-header/Page-footer/Formula/List-item…），比 YOLO 还细。
- 复核了 05（Frontiers 非对称边栏）、11（通栏转双栏中途切换）两张关键页：标题框成单块、左侧边栏每块元数据分开、摘要各段各自成块、下半页左右两栏各自独立不糊、页眉页脚都标出——全对。输出在 `out_docling_hi/`。
- **调参要点**：RT-DETR 裸输出在 conf=0.3 会对同一区域冒多个重叠框（`out_docling/`，Text 计数虚高到 68）；阈值提到 **~0.55** 后重叠消失、计数回归正常（Text 18）。生产里要么用这个阈值，要么移植 docling 管线自带的 NMS/后处理去重（我这原型是裸画原始框，没上后处理）。
- **一个小语义差异**：heron 偶尔把正文大标题标成 `Section-header`（而非 `Title`）、把 running-head 也标成 `Section-header`。几何上仍是单框、对重排路由无影响；若需精确区分，加个「首页最大字号的 section-header = 标题」的小启发式即可，不是阻碍。

**因此授权阻碍解除，落地就用 `docling-layout-heron`（apache-2.0）。** 剩下的仍是工程项：CoreML 转换（另开 Python 3.11 环境）、端上神经引擎速度实测、低置信度回落几何引擎的降级策略。

## 第三层装配原型结果（2026-07-02，第三轮）

用户要求"现在就动手写第三层装配原型"。实现在 `diag_assemble/main.swift`（standalone driver，同 `diag_reflow_actions` 的编译模式，不碰生产代码）：把 heron 框出的区域（`layout_boxes.json`，conf≥0.55）和 `PDFReflowEngine.extractRows(page:)` 的字符行几何路由到一起，重建阅读顺序，和现有纯几何引擎（`PDFReflowEngine.reflow(page:)`）跑同一页对比。

**装配逻辑**：按整行（而不是拆散的单字符）路由进区域——逐字符判定所属区域（最小面积容纳/最近中心兜底），连续同区域字符合成一个 run；行内出现真正跨区域（如同一行左右两栏）才切成多个 run；每个 run 复用生产同款的 `charsToText` 空格判断逻辑生成文本片段，挂到对应区域上。区域间用「通栏元素做分割点，非通栏元素按 x 间隙聚类成列，列内按 y 排序，列间左右排序」的通用启发式定序。

**调试中揪出两个真 bug（非猜测，靠实测样本定位）**：
1. 早期版本让每个区域自己重新算行高阈值（小样本、易失真）——多行被错误合并成一个 band，字符按 x 排序后串行/跨行交错，产生 `"EDITED B YGrigorios Korosoglo u"` 这类乱码。**修复**：改成路由整行（用页级、已验证的 `extractRows` 分行结果），行内只按连续同区域切 run。
2. 单个杂散字符（被相邻/嵌套区域框蹭到 1-2 个字符）会独立成一个极短 run，被扔进错误区域，最后按 y 排序时全部聚成一坨乱码尾巴。**修复**：短 run（<3 字符）合并进较大的相邻 run。
3. 揪出 `extractRows` 自身的一个既有 artifact：同一视觉行如果混排了不同字号（常见于标题），行高阈值会把它错误切成两行，字符按 x 交错分布在两行里，导致单纯拼接两个片段的文本仍然乱序（`"LefAtriaFunctio...o"` + `"tlnhIsn"`）。**修复**：路由前按行间 y 间距（<6pt，明显小于正常行距）把这类被错误拆分的行合并回一行、字符重新按 x 排序，再路由。

**验证结果（在两张已知最难的页上直接对比 `__layout_model.txt` vs `__geometry_engine.txt`）**：
- **05（Frontiers 非对称边栏）**：两边都基本可读；几何引擎把边栏内容整段甩到全文最后（阅读顺序错），版面模型版本正文/边栏分区更清楚（带 `[Section-header]`/`[Text]` 标签），个别竖排水印文字（如"PUBLISHED"竖排日期戳）两边都还会乱，非本次修的问题。
- **11（Circ/AHA 通栏转双栏中途切换）——决定性优势**：几何引擎版本标题被拆散、错位穿插在摘要正文段落中间才出现（阅读顺序完全错乱），左右两栏正文交替乱序拼接。版面模型版本标题在最前，紧接作者/摘要，随后双栏正文按正确顺序衔接——**结构正确，之前"打垮几何引擎"的这类页面现在读顺了**。

**结论**：第三层装配的核心设计（按行路由、通用列聚类定序）验证有效，在最难的两个已知 case 上比现有纯几何引擎有实质性改善，尤其是阅读顺序正确性。仍有的小瑕疵（竖排水印、上标作者编号、drop cap 首字母被单独框成 Picture 丢字）是更细的长尾，不影响架构结论。

## 泛化测试 + 修复窄列距回归（2026-07-02，第四轮）

用户指向一批全新语料（`/Users/heo/Desktop/文献/FAI`，5 篇 FAI/心外膜脂肪相关文献，之前从未跑过）测试第三层装配原型的泛化能力，而非只在已调过参的 STEMI-CMR 语料上自证。

**发现一个真回归**：`oikonomou-et-al-2020-...perivascular-fat-attenuation-index...pdf`（JACC Letters 短评格式，窄栏距）首页输出严重乱码——比同页的纯几何引擎 baseline 还差（baseline 顺序错但每段本身文字干净，版面模型版本连单段内部文字都字符级交错）。

**根因（靠直接读取 `extractRows` 原始输出定位，非猜测）**：heron 把两个真实存在的相邻窄栏（正文段落 + structured-abstract 边栏）识别成了同一个宽 `Text` 框；而且这两栏之间的实际栏距只有约 12.5pt，比原来装配原型里逐行绝对阈值分割用的 `gutterGapThreshold=15` 还小，导致该按行分割的逻辑完全失效，两栏文字在同一行内被拼接。

**两次尝试修复片段排序层都没解决**（column-aware fragment ordering 加/去 spanning 阈值），因为问题根本不在片段排序层，而在更上游的行/区域归属层。

**正确修复**：仿照生产代码自己的 `detectGutter` 思路，改成**按区域（而非按行）、跨多行取中位数**的栏距检测——`splitWideRegionsAtGutter`（`diag_assemble/main.swift`）：对每个宽区域，收集与该区域 y 范围重叠、x 范围重叠 ≥60% 的行，每行找自己内部最大字符间隙，归一化对比该行自己的**平均字符宽度**（而非同行内其它间隙的中位数——因为很多相邻字符的包围盒紧贴甚至重叠，间隙常年为 0，导致间隙中位数本身就是 0，任何"间隙 > 中位数×N"的判断永远通不过，这是第一版实现踩到的一个真 bug，靠直接打印每行间隙数值定位并改用平均字符宽度归一化修复）；间隙>平均字符宽度×2.2 且不贴区域边缘的作为候选栏距 x 坐标；≥3 行的候选落在彼此 25pt 以内即认为一致，取均值作为分割 x，把该区域切成两个更窄的子区域，早于任何行/run 路由逻辑执行，后续逻辑不用改。

**验证结果**：
- oikonomou 页：从"完全无法阅读的字符级乱码"改善为"两段基本连贯的文本块"（仍有残余交错——该页实际可能是三栏窄排版，本次修复只处理了一次二分裂，未递归；已知长尾局限，不影响其余四篇）。
- FAI 语料其余 4 篇：修复前后逐字节比对，输出完全不变，无回归。
- STEMI-CMR 全部 19 篇（含此前验证过的最难两页 page05 Frontiers 非对称边栏、page11 Circ/AHA 通栏转双栏）：重跑逐段核对，与第三轮验证结果一致，无回归。

**结论**：第三层装配原型对全新语料有真实泛化能力，但也确实会遇到调参语料没覆盖到的新失败模式（窄栏距双栏被 heron 识别成单框）——这正是"必须用广谱语料测、不能只对着调过的例子自证"这条项目铁律要防的情况，这次也确实靠广谱测试抓到了一个真回归。窄栏距区域检测目前只做一次二分裂，遇到极窄三栏（如本例 JACC Letters 排版）仍不完美，属已知长尾。已清理调试用的 `DEBUG_ROW`/`DEBUG_GUTTER` 环境变量打印。

## CoreML 转换 + Swift 端推理（2026-07-02，第五轮）

用户要求"先做那几项工程化（CoreML 转换 → 挂进引擎 → fallback）"。本轮完成前两项。

**转换脚本**：`<scratchpad>/convert_heron_coreml.py`（venv `coremlenv`，Python 3.12，`torch==2.7.0 transformers coremltools==9.0 huggingface_hub pillow`）。`AutoModelForObjectDetection.from_pretrained` 加载 heron → 包一层只返回 `(logits, pred_boxes)` 的 wrapper → `torch.jit.trace` → `ct.convert`。产物 `HeronLayout.mlpackage`。

**踩过的坑（都不是可行性问题，是转换器兼容性）**：
1. **旧结论「coremltools 只支持 Python ≤3.11」是错的**。coremltools 9.0 在 Python 3.12 正常。真正卡转换的是 **torch 版本**：torch 2.12 会让 torchscript 图里出现 coremltools 处理不了的算子（`TypeError: only 0-dimensional arrays...`）；降到 **torch==2.7.0**（coremltools 9.0 测过的最高版）后解决。
2. **RT-DETR 里几处「用动态 shape 反推出的整数」会触发 `aten::Int(非标量)`、以及 fp64 的 `arange/meshgrid/outer` 和原地切片赋值，coremltools 全部转不了**。因为 App 里输入固定 640×640，这些量其实是常量。解法是转换前打三个 monkeypatch（都在 `convert_heron_coreml.py`）：
   - `RTDetrV2SinePositionEmbedding.forward` → 预热期算好正弦位置编码，trace 时直接返回缓存常量；
   - `RTDetrV2Model.generate_anchors` → 同理，anchors/valid_mask 缓存成常量（避开 `grid_xy[...,0] /= width` 那类原地赋值）；
   - `multi_scale_deformable_attention_v2` → 用 Python int 的 shape 重写默认（grid_sample）分支，让所有 reshape/view 的维度 bake 成常量。
   每个 patch 都配了 warmup（未 trace 的前向）先填缓存，trace 时才命中，把那堆算子彻底挡在图外。
3. **默认 fp16 会毁掉精度**：mlprogram 默认 fp16，导致 RT-DETR 分类 logits/sigmoid 崩坏（score 相关性掉到 0.18、框从 25 个跌到 10 个）。**强制 `compute_precision=ct.precision.FLOAT32` 后逐框精确对齐**（见下）。代价是模型 82MB→164MB、且 fp32 不走 ANE（走 GPU）。

**PyTorch-vs-CoreML 数值对齐（脚本末尾 `parity()`，喂同一张真实页面、同一套预处理）**：
- FAI 首页：PyTorch 25 框 = CoreML 25 框，`max|Δconf|=0.0000  max|Δbox|=0.00px`。
- STEMI-CMR 首页：18 框 = 18 框，同样 0 误差。
- 预处理 = resize 640×640 + ÷255，**不做 mean/std 归一化**（`preprocessor_config.json` 里 `do_normalize:false`）；÷255 用 `ct.ImageType(scale=1/255)` bake 进模型，Swift 直接喂 CGImage。

**标签映射坑**：模型原始 argmax（0–16）配 `config.id2label` 是小写 `text`；而原型 `layout_boxes.json` 和 `main.swift` 路由用的是 `LayoutPredictor` 的规范名 `Text/Section-header/Page-footer`。二者语义等价（`shifted_canonical[i+1] == id2label[i]`，那个 +1 只是给 index 0 留了 `Background`）。`LayoutModel.swift` 里直接硬编码规范名数组，和原型逐字对齐。

**Swift 端**：`PaperReader/Services/LayoutModel.swift`（`LayoutModel.shared`，`detect(pageImage:)→[LayoutRegion]`）。核心后处理是无 Bundle 依赖的 static 方法（`postprocess`/`makeSquarePixelBuffer`），已用独立 driver（`swiftc` 编 `LayoutModel.swift`+driver，加载 `xcrun coremlcompiler compile` 出来的 `.mlmodelc`，喂 `pdftoppm` 渲染的真实页面）验证：输出与 Python CoreML 参考同页对齐，标签/坐标 1px 内一致（24 vs 25 框、个别 conf 0.977 vs 0.981 的微差来自 resize 插值不同——CoreGraphics `.high` vs PIL bilinear——不影响装配）。这证明通道序（BGRA→RGB）、stride、argmax 都对。Mac 上 18ms/页（fp32 走 GPU）。

模型已拷进工程：`PaperReader/PaperReader/Resources/HeronLayout.mlpackage`（xcodegen 的 `sources` 会自动收进去、Xcode 编译成 `.mlmodelc`）。

**复现转换 + parity**：
```bash
SP=<scratchpad>
$SP/coremlenv/bin/python $SP/convert_heron_coreml.py --reconvert          # 转换并存 mlpackage
$SP/coremlenv/bin/python $SP/convert_heron_coreml.py "/Users/heo/Desktop/文献/FAI"  # 复用已存模型跑 parity
```

## 复现

当前流水线是三个脚本接力（`run_layout.py` 是第一轮 DocLayout-YOLO 的老脚本，已弃用，别再跑它）。venv 在 scratchpad（临时，会被清理），重建见 README.md；下面用 `SP` 指代 `<scratchpad>/layoutenv`。

**① 可视化核对版面框（人工看模型框得准不准）** —— 渲染 + 跑 heron，输出带彩色区域框的标注 PNG：

```bash
SP=<scratchpad>/layoutenv
$SP/bin/python run_layout_docling.py "/Users/heo/Desktop/文献/STEMI-CMR" out_docling_hi --pages 1 --conf 0.55
```

**② 导出版面框给 Swift 装配层用** —— 同一个 heron 模型，把框写成 JSON（`--conf 0.55` 去重叠框）：

```bash
$SP/bin/python dump_layout_boxes.py "/Users/heo/Desktop/文献/STEMI-CMR" layout_boxes.json --conf 0.55 --dpi 150 --pages 1
# 换语料时同理，例如 FAI：
# $SP/bin/python dump_layout_boxes.py "/Users/heo/Desktop/文献/FAI" layout_boxes_fai.json --conf 0.55 --dpi 150 --pages 1
```

**③ 编译并跑第三层装配，和几何引擎并排对比** —— 独立 driver，链接生产的 `PDFReflowEngine.swift`（只读复用，不改它）；产出每篇的 `*__layout_model.txt`（新方案）和 `*__geometry_engine.txt`（现有几何引擎 baseline）供逐段比对：

```bash
cd ~/PaperReader
xcrun swiftc -O -framework PDFKit -o /tmp/diag_assemble_bin \
    PaperReader/Services/PDFReflowEngine.swift diag_assemble/main.swift
/tmp/diag_assemble_bin "/Users/heo/Desktop/文献/STEMI-CMR" diag_layout/layout_boxes.json diag_assemble/out
# FAI 语料：/tmp/diag_assemble_bin "/Users/heo/Desktop/文献/FAI" diag_layout/layout_boxes_fai.json diag_assemble/out_fai
```

`dpi` 三处要一致（默认 150）：装配层用 `layout_boxes.json` 里记录的 `dpi` 把像素框换算回 PDF 点坐标，和 `dump_layout_boxes.py` 导出时的 `--dpi` 必须对得上。换 heron 之外的模型时，改 `run_layout_docling.py` / `dump_layout_boxes.py` 里 `snapshot_download` 那几行即可，下游 Swift 装配层不用动。

**④ 回归防护（改 `main.swift` 或生产 `PDFReflowEngine.swift` 前后各跑一次）** —— 金快照工具 `diag_assemble/snapshot.sh`，专门守装配层的 `*__layout_model.txt` 输出（几何引擎那条 `*__geometry_engine.txt` 已由 `regression/reflow_snapshots/` 覆盖，这里不重复）：

```bash
diag_assemble/snapshot.sh verify   # 重跑两语料 + 与金快照逐字节 diff，报 [ok]/[diff]
diag_assemble/snapshot.sh record   # 只在人工确认某次 diff 是有意改进后，才刷新金快照
```

金快照存在 `diag_assemble/snapshots/{stemi,fai}/`（当前 19+5=24 篇）。它同时链接生产 `PDFReflowEngine.swift` 和原型 `main.swift`，所以任何一侧改动只要影响到装配输出都会被 diff 抓到——第四轮「其余 4 篇逐字节无回归、STEMI-CMR 19 篇一致」这个结论现在有这套可复跑工具兜底，不再依赖一次性肉眼比对。

## 装配逻辑接进生产引擎 + fallback（2026-07-02，第六轮）

用户要求"先做那几项工程化（CoreML 转换 → 挂进引擎 → fallback）"，本轮完成后两项（第一项 CoreML 转换见第五轮）。把第三/四轮在 `diag_assemble/main.swift` 里验证过的装配逻辑，从独立 driver 搬进生产代码路径。

**新增 `PaperReader/Services/PDFReflowEngineLayout.swift`**（`extension PDFReflowEngine`）：所有类型/函数都嵌套成 private，避免和 `diag_assemble/main.swift` 里同名的顶层符号冲突（两者在 harness 里一起编译）。入口 `reflowUsingLayoutModel(page:rows:) -> [ReflowBlock]?`：
- 检查 `LayoutModel.shared.isAvailable`（Bundle 里有没有 `HeronLayout.mlmodelc`）——CLI/harness 环境天然没有，直接返回 nil。
- `renderPageImage(page:dpi:150)` 用纯 CoreGraphics 渲染（不碰 UIKit，因为两套 harness 在 macOS 上编译），CGContext 左下原点 + `page.draw` + `makeImage()` 得到正立 CGImage（row 0 = 页顶）。
- `LayoutModel.shared.detect` 出区域 → `assemble(regions:page:rows:pixelW:pixelH:)`：像素→PDF 点坐标换算（含 y 翻转）、丢弃 Page-header/Page-footer/Footnote、窄栏距二分裂（`splitWideRegionsAtGutter`）、整行路由进区域（`minRunLength=3` 折叠散字）、通用列聚类定序（`columnOrder`），跨栏/Title/Section-header 出 `.fullWidth` 否则 `.paragraph`。

**三重 fallback 门**（任一命中→返回 nil→`reflow(page:)` 落回几何引擎）：① 模型不可用；② 区域为空；③ 无法归入任一区域的字符 / 总字符 > 0.5（`lmMaxUnassignedRatio`）。

**生产 `PDFReflowEngine.swift` 的改动仅一处**：`reflow(page:)` 在 `extractRows` 之后加钩子——`if let modelBlocks = reflowUsingLayoutModel(page:rows:) { return modelBlocks }`，其余几何代码一字未动。

**回归验证**（两套金快照都在本轮改动前后各跑一次，均通过）：
- `regression/reflow_snapshots/`（几何引擎 baseline，高信号页）：**5/5 [ok]**。
- `diag_assemble/snapshot.sh verify`（装配层 `*__layout_model.txt`，STEMI-CMR 19 + FAI 5）：**24/24 [ok]**。

两套 harness 的编译命令都已加上 `LayoutModel.swift` + `PDFReflowEngineLayout.swift` + `-framework CoreML`（见 `run.sh` / `snapshot.sh`）。因为 CLI 环境 `LayoutModel.shared.isAvailable == false`，模型路径直接 fallback，几何输出逐字节不变——这正是 fallback 门要保证的"模型缺席时零回归"，现在有工具兜底。

**结论**：三项工程化（CoreML 转换 → 挂进引擎 → fallback）全部落地。生产 `reflow(page:)` 现在是「有模型且装配可信 → 走 heron 版面装配；否则无缝落回原几何引擎」的双路结构，几何路径行为不变。剩下的就是把 `HeronLayout.mlpackage` 打进 app（已放 `Resources/`，xcodegen 自动收）后做真机实测——ANE 走通、端上速度、真实页面装配质量。

## 真机首测暴露三个装配 bug + 全部修复（2026-07-03，第七轮）

用户把编译好的 app 装真机，打开一篇全新论文（ESC/EHJ Open 2023 综述，两端对齐紧排正文），重排输出严重乱：标题字符错序（"emergin knowledg y : g e"）、通篇缺空格（"coronaryintervention"）。这是**生产模型路径（渲染→CoreML→装配）第一次真实执行**——两套金快照在 CLI 里 `LayoutModel.isAvailable==false` 永远走几何 fallback，`diag_assemble/snapshot.sh` 验证的是 `main.swift` 原型读预导出 JSON，都没覆盖到这条真机路径。

**复现手段**：给 `LayoutModel.init` 加了个生产安全的测试缝——Bundle 找不到模型时读环境变量 `HERON_MLMODELC_PATH`（真机永不设置）。据此写了 `/tmp/reproenv` 驱动，用真正的 Swift 路径（load `.mlmodelc` → `reflowUsingLayoutModel`）在 Mac 上逐字复现真机输出，不对着截图猜。

**三个根因（都靠实测定位，非猜测）+ 修复**：
1. **标题字符错序**：生产 port `PDFReflowEngineLayout.swift` **漏掉了**第三轮在 `diag_assemble/main.swift` 里验证过的「字号混排行被 extractRows 误拆 → 按 midY<6pt 且 x 重叠>50% 合回」预处理。补回该 row pre-merge，标题错序消失。
2. **通篇缺空格 + 词内多余空格**：`extractRows` 一直**丢弃所有空白字符**（第 556 行），`charsToText` 纯靠几何间隙 `gap>avgWidth*0.9` 猜空格——在两端对齐紧排正文上时高时低，两个方向都错。查证 `page.string` 其实**保留了全部 456 个正确空格**。修复：`CharInfo` 加 `spaceBefore` 标志（extractRows 记录「此字形前有无空白」），`charsToText`/`lmCharsToText` **优先用真实空格**，仅对无编码空格的 PDF 回退几何间隙。这是**共享代码**改动，几何引擎一并受益（几何金快照全部变成空格更正确的输出，已复核为改进后 re-record）。
3. **跨行断词多余空格**（"r estenosis"、"genet ic"）：`page.string` 干净、断词只发生在**几何 y 分行**层（同一单词的字形被分到相邻两行），片段拼接时硬插了空格。修复：片段拼接改为**按下一片段首字符的 `spaceBefore` 决定分隔符**——真实词边界（spaceBefore=true）加空格，跨行断词（false，如 "r"+"estenosis"）不加。

**结果**：该页摘要从「乱码不可读」变为**基本完美的连贯正文**（"Percutaneous coronary intervention (PCI) has evolved significantly over the past four decades. Since its inception, in-stent restenosis (ISR)—the progressive reduction..."）。作者/单位块也全对（Lungarno / Consolare / Niccoli 等此前被拆的词全恢复）。

**回归**：`diag_assemble/snapshot.sh` 24/24 不变（原型自带 charsToText，extractRows 分行未变）；`regression/reflow_snapshots` 5 篇因 `charsToText` 空格改进全 diff，逐块复核确认纯空格改进、块结构不变，已 re-record 为新基线。iOS generic device build 通过。

**仍存长尾（不影响可读性，未追）**：① 标题末词 "pathways" 末尾 "ys" 被路由进下方作者区（区域边界字符归属）；② 一段逻辑文本被 heron 切成多个区域时，边界处的词被拆（"prin"|"t"、"201"|"57"）；③ 行尾连字符 "re-endothelization" 断行未做去连字符；④ 几何 fallback 路径的 `paragraphBlocks` 跨行拼接仍用硬空格（未改，它只是 fallback）。

---

## 真机复测：修跨区域断词撕裂（2026-07-03，第八轮）

第七轮修完后真机复测那篇 ISR 论文，摘要已通顺，但首页仍有几处词被撕开——都是同一机制：**heron 把一条逻辑文本线切成上下相邻两个区域时，跨边界的那个词被撕裂**：

- `...on biological pathwa` | `ys Francesco...`（标题 vs 作者行）→ "pathways" 撕成 "pathwa"|"ys"
- `...Belgioioso 173, 201` | `57 Milan...`（单位 vs 邮编）→ "20157" 撕成 "201"|"57"
- `...publish-ahead-of-prin` | `t 24 August 2023...` → "print" 撕成 "prin"|"t"
- 同一行 `t 24 August 2023 Handling Editor:` 又被区域 x 边界切成 `...202` | `3 Handling...` → "2023" 撕成 "202"|"3"

**可靠信号仍是 `spaceBefore`**：被撕出去的那半（下一个 block 的第一个字形）在 `page.string` 阅读序里前面**没有编码空白**（`leadingSpaceBefore == false`），即 PDF 文本流把两半连着写——它们本是一个 token。

**修复（`PDFReflowEngineLayout.swift` 的 `assemble` 尾部）**：装配出的 block 先收进带 `leadingSpaceBefore` 标志的中间结构，再跑一趟**从左到右的跨区域缝合**：当某 block 的 `leadingSpaceBefore==false`，把它的首个空白分隔 token 挪回上一个 block 末尾（**不加空格**，是词内撕裂）。单趟左→右保证链式撕裂（"202"+"3"→"2023" 再接 "Handling…"）正确解开。**护栏**：上一个 block 以句读终结符 `.,;:!?)]”’"` 结尾时不缝合——真正的词内撕裂绝不会跟在句号后，这条同时挡掉了主要的跨栏假阳性（正文段落多以句号收尾）。

**验证（关键：模型路径没有金快照覆盖，两个 harness 都在 `isAvailable==false` 下跑几何/原型路径，测不到这段代码）**：用复现 driver（`HERON_MLMODELC_PATH` seam 挂真实 `.mlmodelc`）跑**全语料 25 篇首页**，逐篇 word-diff 前后：
- 目标 ISR 篇：四处撕裂全修好，其余一字未动。
- 干净正文（摘要、正文段落）：**零改动**，只有页眉/标题区的真实断词被接回（`PAP`+`ER`、`infarc`+`tion`、`Cli`+`nical`、`U`+`niversity`…）。
- 已经乱掉的复杂边栏/预印本封面页（如 06 Frontiers 边栏双列交织、04 预印本封面）：缝合只是在既有乱码内部挪 token，**不是本轮引入、也不由本轮负责**（那是区域检测层的独立问题）。
- **安全不变量**：对 25 篇逐篇比对拼接后正文的**非空白字符多重集**，前后**完全一致**——缝合只搬运字符、绝不删内容，永远不会丢字。

**回归**：`regression/reflow_snapshots` 5/5、`diag_assemble/snapshot.sh` 24/24 全绿（本轮改动只在 LM 路径，两 harness 不经过）；iOS generic device build 通过。

**仍存长尾（未追）**：① heron 边栏/封面页的字符交织（区域重叠导致，属检测层，非装配层）；② 行尾连字符 "re-endothelization" 未去连字符；③ 几何 fallback 的 `paragraphBlocks` 跨行仍用硬空格。

**追加：安全的引导点清理（同轮）**：真机复测那篇 ISR 又暴露了装点性首页（graphical-abstract / keyword 框）把点引导线 `………` 和对象替换符 `￼` 当正文渲染出来（"Graphical Abstract………"、"Keyword……"）。用户在「安全清理 / 啃检测层 / 先这样」里选了**安全清理**。做法（`stripDecorativeLeaders`，作用于每个最终 block）：把 **≥6 个连续点**的引导线折成一个空格（≤5 点的省略号不动，DOI 单点不动）、去掉 `￼`，再归一化空白；清空的 block 丢弃。全语料 page0 验证：只有 1 篇变化且仅去掉一个 `￼`（无正文改动），ISR page1 的点引导线全清（"Graphical Abstrac"、"Keywo ts"——底层 scramble 是检测层问题、本次不碰，但点噪声已除）。两 harness 5/5、24/24 全绿，device build 通过。**明确不碰的检测层长尾**（已向用户说明、用户同意先放）：① "re- endothelization" 是文本流里真实存在的行内空格（非折行连字符，盲删「连字符后空格」会毁掉 "pre- and post-operative" 这类合法写法）；② "duration" 撕裂是摘要末行被 heron 并入页底 Footnote 区被丢弃（区域标注问题，非连字符）；③ "steny"/"tissueoc"/"hypellular"/"atntion" 是重叠区域字符级互窜（检测层）。

---

## 第九轮：区域重叠 NMS —— 评估后否决（2026-07-03）

用户点名要「啃检测层」，本轮试图用区域级 NMS 消掉 heron 封面/边栏页的字符互窜（"steny"→"stents" 一类）。`LayoutModel.postprocess` 末尾加 `nonMaxSuppress`，用 25 篇语料 page0+page1 的裸框输出做前后对照（非空白字符多重集 diff 判有无丢字）。

**结论：任何安全形态的 NMS 在本语料都无收益，已整段撤除。**
- **containment>0.80 规则**（丢「大部分被更大框套住」的小框）：改了 17 个文件，其中 ISR page1 关键词确有好转（steny→stents、Hypersensitivit→Hypersensitivity），**但同时在 4 个文件里静默丢正文字符**（02_p0 −70、05_p1 −16、12_p0 −31、16_p0 −9，如 commercial→commerci）。这正是「单例侥幸修复、广语料塌方」——被 `feedback-diagnose-with-broad-corpus` 规则明令禁止。
- **iou>0.55 规则**（只丢真·近重复框）：多重集 diff 显示**全语料 0 文件变化**——RT-DETR 在这批 PDF 上根本没吐真重复框，IoU 支路从不触发，是一个可验证的空操作。
- 故 ISR 那点好转完全来自 containment 规则的副作用（丢了区域顺带把字符重新拼了），而非真正消歧；留一个无收益空操作也没意义。整段 `nonMaxSuppress` 删除，`postprocess` 回到 `return out`（原地留注释记录此次评估）。

**验证**：撤除后 repro 输出与「无 NMS 基线」逐字节相同（0 文件差异）；两 harness 5/5、24/24 全绿；device build 通过。

**留给检测层的真长尾（NMS 修不了，本轮确认根因）**：steny / tissueoc / hypellular / atntion / patiteent 这类不是区域重叠，而是 `extractRows` 的**亚行 y-分带泄漏**——同一视觉行里 y 微差的字符（如 "oc" 在 y≈409）被分到相邻行带（y=413 而非 y=404），字符级互窜。要修得动 extractRows 的行聚类容差，风险直接压在生产提取层，需广语料兜底，未在本轮动。

## 第十轮：基线泄漏修复 `repairBaselineLeaks` —— 保守整段搬移 pass（2026-07-03）

承第九轮定位的根因（亚行 y-分带泄漏），本轮实施用户选的 **A 保守整段搬移 pass**。先做只读诊断量化确认假设：**用文本基线 `bounds.minY` 聚行比用框心 `bounds.midY` 紧 ~5 倍**（全语料每行 MAD 中位数 0.07pt vs 0.34pt）——同一视觉行的字形无论字号都共享基线，而 midY 把基线和逐字形高度（升部/x-高）搅在一起。诊断在广语料上数出 **459 处泄漏，横跨 27/75 页**，且大量在普通正文（acute→ute、participate→tici），不止封面页。

**做法**（`PDFReflowEngine.repairBaselineLeaks`，接在 `extractRows` 里 `mergeStrayFragments` 之后）：对每个非首非尾的行带，逐字算它的 minY 到本行带基线中位数的偏差 `own`，与相邻行带基线比 `bestD`；当 `bestD≤1.0 且 own≥2.5 且 own−bestD≥2.0`（且相邻基线在 `lineHeight*1.2` 内）就把该字搬到匹配的邻带。**可证移动式（move-only）**：搬移前后比非空白字符多重集，只挪不增删。降部/标点（g j p q y , . ; : 等）天然坠到基线下，`minY` 会假性匹配下一行，**列为 neutral 排除**独立搬移（除非紧跟一个 x-相邻正在搬的字才随行）；首/尾行带从不作源。

**效果**：全语料泄漏 **459 → 18**（**441 处真修复，跨 27 页**）；"tube-like"（曾 "b tu e-like"）、"tissue"（曾 "tissueoc"）等字符级撕裂消除。

**验证（完整协议全过）**：
- **几何 `reflow()` 生产路径**（regression harness 5 案）：**逐字零丢失**、move-only 证实；diff 全是泄漏修复的重排 + 分块重组（某页 103→97 块但正文字符多重集不变）。
- **装配路由路径**（diag_assemble 24 案 / 真机 LM 路径 25 篇）：5 案改善（重排），**唯 1 案（"Global longitudinal strain" 那篇）丢 2 字**——"(LV) remodeling"→"(LV remodelng"（丢 `)` 与 `i`）。
- iOS generic device build 通过。两 harness 已按用户决定**重录黄金快照**，现 5/5、24/24 全绿。

**那 2 字丢在装配层、不在本修复**：根因是 `PDFReflowEngineLayout.regionFor`——每字先按 heron 区域包含判定，再取 40pt 内最近区域，否则返回 `nil` 被丢弃；被搬到正文带的 `)`/`i` 落到 `nil`。这是装配层**既有性质**（几何路径无此路由，故零丢失）。修它要放宽/去掉那个 40pt 丢弃阈值（保证最近区域兜底），但会把 running-head/footnote 拉进正文、churn 大量快照——正是「只把正文路由进正文区域」那个已另立的独立步骤。本保守 pass **不碰**，也未加任何提取层 gate（此前试的 seamMin 下界→泄漏 199、x-containment→164、宽度 gate→134，三种都毁真修复，全撤）。用户拍板：**发布 + 重录快照，regionFor 丢字另开任务**（净 −2 字 vs 441 修复）。

---

## 第十一轮：装配路由不再静默丢正文字符 —— 短 run 折叠护栏（2026-07-03）

承第十轮结尾另立的「body-region-routing」任务，修 `PDFReflowEngineLayout` 装配层丢字。目标：**装配路由永不静默丢正文字符，同时绝不把 running-head/page-footer/footnote/装点文本拉进正文**。

**关键：第十轮对根因的假设是错的。** 复现 driver（`HERON_MLMODELC_PATH` 挂真实 `.mlmodelc`）在目标篇 page0 逐字插桩后发现：`(LV) remodeling` 丢的 `)`（cx=362 cy=168）与 `i`（cx=403 cy=168）**都被 `regionFor` 正确地按包含判定路由进正文 Text 区（region 0）**——根本没落到 `regionFor` 的 40pt `nil` 兜底。真凶是**短 run 折叠**（`assemble` 里 `minRunLength=3` 那段）：该行是一条亚行 y-分带泄漏行，正文字符 `)i`（2 字，region 0）与一段 26 字的 `nil` run（互窜进来的作者/单位文本 `arremodeling*SebastianJ.Re`）挤在一起；旧折叠规则把「短 run 折进更大的邻居并**继承邻居的区域**」，于是 `)i` 被折进那个 `nil` run、随之被丢弃。

**修复（`assemble` 折叠循环）**：短 run 折叠时会继承目标邻居的区域，所以**把一个 `regionFor` 已路由到真实区域的 run 折进 `nil` 邻居 = 静默丢正文字符**。加护栏：**带真实区域的短 run 只能折进同样有区域的邻居；若两侧邻居都是 `nil`，就让它独立留存、发到自己的区域**。短 `nil` run 行为不变（仍可折进任一邻居——那是清理游离字形的本意）。此改**可证 move-only**：只搬运/保留 `regionFor` 已路由的字符、永不删字，也**绝不把 `nil`（元数据）文本折进正文**。

**为什么不动 `regionFor` 的 40pt 阈值（否决「redesign」naive 版）**：全语料插桩量化两种丢字机制——
- **DROP-FOLD（本轮修的）= 5 非空白字**（4 Text + 1 Key-Value）：`regionFor` 已给真实区域、却被折进 `nil`。
- **DROP-REGIONFOR = 8931 字**：`regionFor` 自身返回 `nil`。逐页抽样这 8931 字的拼接文本，**全是元数据**：单位地址（`University Clinic of Internal Medicine III, Cardiology...Innsbruck, Austria`）、通讯作者邮箱（`sebastian.reinstadler@gmail.com`）、期刊 DOI 页脚（`Clinical Cardiology .../s00392-020-...`）、试验注册号（`NCT00712101, 03/07/2008; TATEMI...`）、`www.nature.com` 页脚、点引导线 `………`。**这正是该丢的东西**。放宽 40pt 阈值会把它们全拉进正文——就是任务警告的「churn 快照 + 拉垃圾进正文」。故 redesign 不做，護栏折叠即完整解法（且更外科手术、更安全）。

**验证（完整协议全过）**：
- **LM 装配路径（复现 driver 全语料 26 篇 × page0/page1 = 52 页，非空白字符多重集前后 diff）**：**+6 −0**——`00_p0`（目标）+2（`)i` 复原）、`12_p0` +3（`)`, `h`, `i`，且 `(MACE)` 右括号正确接回）、`16_p1` +1（`l`）；**其余 49 页逐字不变，全语料零删字**。
- **可读性**：目标篇 `(LV) remodeling`——两字已不再静默丢失；但因该行是**亚行 y-分带泄漏**（第九/十轮已定性的检测/提取层长尾），复原后按其真实坐标落位为 `long)ier`（未能接回 `(LV)`/`remodeling`）。这不是装配层缺陷（装配层无从得知这俩字形属于 100pt 外的词），且**保住字符 >> 静默丢字**（用户第十轮已就此权衡拍板）。`12_p0` 的 `(MACE)` 则正确接回，是干净改善。
- **两 golden harness**：`regression/reflow_snapshots` 5/5、`diag_assemble` 24/24 全绿且**快照零变化**——本轮改动只在 LM `assemble`，两 harness 均走几何/原型路径（`isAvailable==false`），不经过这段代码，故**无需重录**（与第十轮几何路径改动会动快照不同）。
- iOS generic device build 通过。

**仍存的检测/提取层长尾（本轮不碰，已多轮定性）**：亚行 y-分带泄漏导致的字符/词错位（如 `long)ier`）；行尾连字符未去连字符；几何 fallback 的 `paragraphBlocks` 跨行硬空格。

## 第十二轮：几何 fallback 行尾连字符安全去连字符（2026-07-04）

承第十一轮结尾列出的长尾之一：几何 fallback 路径（`paragraphBlocks`/`fallbackReflowFromPageString`，CLI/harness 走的正是这条路径，因为构建环境 `.mlmodelc` 不可用）用 `lines.joined(separator: " ")` 拼段落，行尾若因排版换行被截断（如 `high-` 换行后接 `risk`），会被拼成带多余空格的 `high- risk`，而不是 `high-risk`。

**语料扫描**：`diag_parajoin`（新诊断工具，只读）对全语料跑 `PDFReflowEngine.reflow()`，用正则 `([A-Za-z]{2,})([-–]) ([a-z]{2,})` 抓"连字符+空格"模式，命中 707 处，但逐条人工过滤后**真正属于换行拼接边界的只有 30 处**——其余都是原文本内正常的连字符用法（如 `age- and sex-matched` 里的 `age-` 后接真实空格，不是换行产物），必须原样保留。

**修复**：`joinWrappedLines` 辅助函数（放在 `paragraphBlocks` 前）替换全部 5 处 `.joined(separator: " ")` 拼段落调用点。只做**去连字符两种安全操作里的一半**：若上一行以连字符结尾，只删除拼接处那个多余的空格，**连字符本身永远保留**（不猜测是复合词`high-risk`还是软换行`treat-ment`该合并成`treatment`——猜错了才是真正的破坏性风险；只删空格不可能损坏任何单词）。加了 `and/or/nor` 悬挂连词护栏：若连字符后紧跟这三个词之一（如软换行产生的 `-\nand`），视为真实空格，不删除，防止误连成 `-and`。

**验证**：
- 30 处真实换行边界中约一半是复合词（`high-risk`、`two-tailed`、`end-diastolic`、`CMR-derived`，连字符保留符合预期）、约一半是软换行（`treat-ment` 等空格被去除，紧凑但连字符仍在——这是本轮承诺的"安全一半"，不做真正的连字符消除）；`and/or/nor` 护栏验证 0 处误粘连。
- **多重集证明**：非空白字符多重集改动前后**完全一致**——本轮改动只删空格（空白字符），不增不减任何非空白字符，provably lossless。
- 新增 golden case `cmr_ft_wraphyphen_p2`（`regression/reflow_snapshots/cases.tsv`）专门覆盖这类密集换行连字符页面。
- **两 golden harness**：`regression/reflow_snapshots` **6/6**（含新 case）、`diag_assemble` **24/24** 全绿——后者不经过几何 fallback 路径，快照零变化。
- iOS generic device build 通过。
- 已与第十一轮（装配层短-run 折叠护栏）合并：两轮改动分属不同代码路径（几何 fallback vs LM 装配），互不冲突，`git merge --no-ff` 无冲突。

**仍存的长尾（本轮不碰）**：连字符本身的消歧义合并（`treat-ment`→`treatment`）——需要词典或更强的启发式判断是否为真实复合词，误判有破坏单词的风险，留待后续评估是否值得做；narrow 三栏页面的递归拆分；abstract 误落入 Footnote 区（②-1，与第十一轮同一文件，未做，因当时并行编辑冲突风险已避让，现可评估是否补做）。

## 第十三轮：三篇新语料测试暴露的跨列误拼字符级乱码——`mergedRows` 同区域护栏（2026-07-04）

用户提供三篇之前从未跑过的新论文（`2024 LANCET IVUS-ACS.pdf`、一篇阿司匹林综述 `1774964820_...pdf`、`NEJMra2405153_pdf.pdf`）做语料外测试。Lancet 首页作者单位侧栏（窄单栏，x≈[483,565]）出现比此前任何长尾都严重的**字符级乱码**——不是错位或丢字，而是把不相关的两处文本拼成完全不可读的字符流。

**根因**：`assemble()` 里的 `mergedRows` 融合逻辑（第九轮验证过的"同一视觉行因字号混排被 `extractRows` 误切成两行"修复，重合校验只看两行 x 范围重叠 > 50%）在**融合发生于路由到具体区域之前**，无法区分"一条标题行因字号被切两半"和"两个完全不同栏位（窄侧栏 vs 宽正文栏）恰好落在同一 midY 带"——当窄侧栏行的宽度（如 60–76pt）远小于正文行宽度（450–530pt）时，窄行几乎必然被正文行的 x 范围"包含"，50% 重叠阈值形同虚设，触发误融合，融合后按 x 纯排序把两栏字符交错拼接，产出乱码。

**语料扫描定位问题规模**：把 STEMI(19)+FAI(5)+3 篇新语料共 27 篇的前两页跑一遍融合候选扫描，命中 **65 处**触发融合的行对——远超此前只验证过的 1-2 个标题案例，说明这不是孤例，是整个融合逻辑的系统性弱点（第九轮验证范围不够广）。

**修复**：给融合条件加一条独立护栏——两行各自按字符逐一做 region-containment 投票（复用已有的 `regionFor`，新增 `dominantRegion` 辅助函数），只有当两行的"多数所属区域"**相同**时才允许融合。原理：真正的字号切分行，两个片段本就属于同一个 Title/Section-header 检测框；跨栏误拼的两行分属两个不同检测框（如侧栏 Text 区 vs 正文 Text 区）。`regions` 数组在融合循环运行前已经算好，零额外开销。

**验证**：
- 用同一 65 处融合候选重跑护栏：**10 处 ACCEPT**（同区域，多为表格数字列/标题字号切分，符合预期）、**54 处 REJECT**（跨区域，含全部 Lancet 侧栏误拼案例）、1 处 NOREGION。
- Lancet 首页侧栏融合前乱码，融合后人工核对**完全可读连续文本**（`1 *Contributed equally †Study group members are listed in appendix 2 (pp 5–7) Nanjing First Hospital, ...`）。
- ISR 论文标题案例（第九轮护栏的原始验证案例）复测仍正确融合，未被新护栏误伤。
- **两 golden harness**：`regression/reflow_snapshots` 6/6、`diag_assemble` 24/24 全绿，零变化。
- **多重集安全性**：对 STEMI+FAI+3 篇新语料共 27 篇文档（374 页）跑 `reflow()` 多重集比对，修复前后**逐页字符计数完全一致**（该指标只对丢字/增字敏感，融合顺序改变不影响多重集，但至少证明本轮改动未引入任何字符丢失/重复）。已存在的少量多重集差异（书目/脚注区数字字符缺失）是 `lmDroppedLabels` 设计内行为，与本轮改动无关（同一批文档在改动前后差异完全相同）。
- iOS generic device build 通过。

**仍存的长尾**：多重集比对无法验证"顺序"是否正确，只能证明字符不丢不增；本轮验证依赖对少数案例的人工可读性核对，未做全语料逐页可读性人工复核（成本过高）。三篇新语料中阿司匹林综述 p1 的 192 处句号缺失、NEJM 论文的字符损失尚未逐一根因定位——初步观察与 Lancet 同源（书目/脚注区被设计性丢弃），但未逐页确认，留待后续如有需要再深入。
