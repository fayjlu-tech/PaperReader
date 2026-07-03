# PDFReflowEngine 修改说明与注意事项

更新时间：2026-07-01 13:07 GMT+8

本文记录本轮对 `PDFReflowEngine` 的实际修改、当前质量状态、验证方式和后续注意事项。项目当前不是 git 仓库，不能依赖 `git diff` 查看变更；请以本文和 `regression/reflow_snapshots` 作为后续交接依据。

---

## 1. 修改范围

核心修改文件：

- `PaperReader/Services/PDFReflowEngine.swift`

新增诊断/回归工具：

- `diag_multicol/main.swift`
- `diag_reflow_actions/main.swift`
- `diag_titlepage/main.swift`
- `diag_titlepage/list.swift`
- `regression/reflow_snapshots/`
  - `cases.tsv`
  - `main.swift`
  - `run.sh`
  - `baselines/*.txt`

详细诊断过程记录在：

- `/Users/heo/.qclaw/workspace/paperreader_multicol_diag_20260701.md`

真实 PDF 语料目录：

- `/Users/heo/Desktop/文献/STEMI-CMR/`

---

## 2. 已完成的主要修复

### 2.1 `mergeStrayFragments` 收紧

目的：修复初始 y-clustering 后的小碎片合并逻辑过宽的问题。

已做：

1. **首尾 visual band 保护**
   - 不允许第一/最后 band 被合并；
   - 也不允许其他 band 合并进第一/最后 band。

原因：`reflow(page:)` 会把最终第一行/最后一行当作 header/footer。如果 `mergeStrayFragments` 先把正文吞进首尾 band，会导致页眉/页脚污染，甚至正文首行消失。

2. **动态重算 `strayThreshold`**
   - 每次循环都基于当前 `result` 重新计算 median-based threshold。
   - 避免级联合并后阈值 stale，扩大后续误吞范围。

3. **收紧合并条件**
   - `mergeDistance` 从 `yClusterThreshold * 2.0` 收紧到 `* 1.5`。
   - 新增 x-range 兼容检查：orphan 的 x-mid 必须落在目标 band x-range ±12pt 内。

### 2.2 标题页 asymmetric sidebar guard

目的：修 `Diagnostic_performance...pdf` page 1 这类 Frontiers 标题页：左侧窄 metadata sidebar + 右侧宽主栏。如果继续按普通双栏 gutter 处理，会把边栏和主栏错误混排。

新增逻辑：在普通 `detectGutter` 前先尝试：

```swift
if let asymmetric = detectAsymmetricSidebarLayout(rows: rows,
                                                  contentMinX: contentMinX,
                                                  contentWidth: contentWidth) {
    return reflowAsymmetricSidebarPage(rows: rows, layout: asymmetric)
}
```

新增结构/函数：

- `AsymmetricSidebarLayout`
- `detectAsymmetricSidebarLayout`
- `looksLikeArticleTitlePage`
- `asymmetricSplitPoint`
- `reflowAsymmetricSidebarPage`

触发条件很窄，必须同时满足：

1. 标题页 metadata marker 至少命中 3 个：
   - `OPENACCESS`
   - `PUBLISHED`
   - `RECEIVED`
   - `ACCEPTED`
   - `CORRESPONDENCE`
   - `CITATION`
   - `COPYRIGHT`
   - `DOI`
2. 几何上至少 6 行重复出现左窄边栏 + 右宽主栏：
   - 左侧从 `contentMinX` 附近开始；
   - 左侧宽度 ≤ 180pt；
   - 右侧 main start ≥ `contentMinX + 120`；
   - 左右 gap ≥ 45pt；
   - 分界位于页面中点左侧，避免普通双栏误触发。

在 14 篇语料中，该 guard 当前只触发：

```text
Diagnostic_performance_of_cardiac_magnetic_resonance_se page 1
```

即触发面为 1 页。

### 2.3 标题页 orphan 二次吸附

目的：只在 asymmetric title page 路径内处理短碎片，例如：

```text
rst authorshipSP o
D14July 2022CITATION Gräni nb
C, StarkAW, Fischer K, FürholzM, W a
```

这些通常是 PDFKit glyph y-jitter 造成的短 orphan，而不是独立内容。

新增结构/函数：

- `LinePiece`
- `xWidth`
- `mergeOrphans`

规则：只在 `reflowAsymmetricSidebarPage` 内生效，普通正文页不受影响。

吸附条件：

- row 跨 `layout.mainStart`；
- 一侧是 tiny fragment：字符数 ≤ 3 或 x 宽度 ≤ 12pt；
- orphan 吸附到同列最近真实 line；
- y 距离 ≤ 18pt；
- orphan x-mid 落在目标 line x-range ±20pt 内。

---

## 3. 当前质量状态

总体判断：**可用，中上质量，正文页较稳，标题页复杂排版仍不是完美版面理解。**

已经改善：

- 大规模字符丢失/乱序问题明显收敛；
- `Diagnostic_performance` page 1 的左边栏 + 右主栏混排已被定向处理；
- 标题页短 orphan 碎片已被二次吸附；
- 普通正文双栏逻辑没有扩大改动；
- 14 篇 STEMI-CMR 真实语料跑完；
- iOS Simulator Debug build 通过。

仍有残留：

- `Diagnostic_performance` page 1 页底仍有一行复杂混排，例如：

```text
no LGE (i.e., LGE–). Diagnosticperf rm nce of SCS for
```

这不是短 orphan，而是页底整行复杂混排。本轮没有继续扩大规则处理。

- 标题页的语义结构还不是完美重排：标题、作者、单位、metadata、摘要没有做完整 semantic layout understanding。
- `fringe` 数量仍然较大，但多数是正常多栏排版中的词间距/短簇假阳性，不等于实际错误行。

---

## 4. 已建立的回归快照工具

目录：

```text
regression/reflow_snapshots/
```

用途：固定当前 `PDFReflowEngine.reflow(page:)` 的高信号页面输出，后续改算法前后必须跑，防止无意回归。

当前纳入 5 个 case：

1. `diagnostic_performance_p1`
   - Frontiers asymmetric title page，当前最关键修复页。
2. `comprehensive_p1`
   - handoff known-good 标题页对照。
3. `optimized_p1`
   - known-good 标题页/普通页对照。
4. `optimized_p7`
   - dense reference/body page，对抗过宽 sidebar/title 启发式。
5. `prognostic_deformation_p1`
   - handoff known-good 代表页。

运行方式：

```bash
cd /Users/heo/PaperReader

# 校验当前输出是否和 baseline 一致
regression/reflow_snapshots/run.sh verify "/Users/heo/Desktop/文献/STEMI-CMR" regression/reflow_snapshots/baselines

# 只有当确认输出变化是预期提升时，才刷新 baseline
regression/reflow_snapshots/run.sh record "/Users/heo/Desktop/文献/STEMI-CMR" regression/reflow_snapshots/baselines
```

当前 verify 结果：

```text
[ok] diagnostic_performance_p1
[ok] comprehensive_p1
[ok] optimized_p1
[ok] optimized_p7
[ok] prognostic_deformation_p1
[result] OK: 5 case(s)
```

---

## 5. 全量诊断与构建命令

### 5.1 reflow action 诊断

```bash
cd /Users/heo/PaperReader
xcrun swiftc -framework PDFKit \
  -o /tmp/diag2_orphan \
  PaperReader/Services/PDFReflowEngine.swift \
  diag_reflow_actions/main.swift

/tmp/diag2_orphan "/Users/heo/Desktop/文献/STEMI-CMR" > /tmp/diag2_orphan.out 2>&1
```

当前核心结果：

```text
rows = 8906
reflow blocks = 3851
sidebar = 112
multi_region = 142
fringe = 2468
```

### 5.2 asymmetric title page 触发面检查

```bash
cd /Users/heo/PaperReader
cp diag_titlepage/list.swift /tmp/main.swift
xcrun swiftc -framework PDFKit \
  -o /tmp/list_title_orphan \
  PaperReader/Services/PDFReflowEngine.swift \
  /tmp/main.swift

/tmp/list_title_orphan "/Users/heo/Desktop/文献/STEMI-CMR"
```

当前输出：

```text
Diagnostic_performance_of_cardiac_magnetic_resonance_se: p1(n=17,b=176.3,m=222.8)
total pages=1
```

### 5.3 iOS Simulator build

```bash
cd /Users/heo/PaperReader
xcodebuild \
  -project PaperReader.xcodeproj \
  -scheme PaperReader \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  build
```

当前结果：

```text
** BUILD SUCCEEDED **
```

可能仍会出现既有 warning：

```text
PDFViewerView.swift: cannot use class 'ModelContext' ... SwiftData was not imported by this file
```

这是既有 warning，非本轮 `PDFReflowEngine` 修改引入。

---

## 6. 后续修改注意事项

### 6.1 不要轻易扩大 title-page guard

`detectAsymmetricSidebarLayout` 当前刻意加了 metadata marker + 几何重复双条件。不要只凭几何条件触发，否则会误伤正文页、参考文献页、表格页。

尤其不要把：

```swift
looksLikeArticleTitlePage(rows)
```

去掉。

### 6.2 不要把 asymmetric title page 逻辑泛化到普通双栏

`reflowAsymmetricSidebarPage` 是专门为左窄 metadata sidebar + 右宽主栏标题页设计的。普通正文双栏仍应走原来的 `detectGutter` + rowOwnLargestGap path。

### 6.3 不要继续盲目追求 “fringe = 0”

`fringe` 很多是正常多栏中的词间自然分段、参考文献、表格、短簇造成的假阳性。把它当作 bug 数量会误导。

### 6.4 每次改 `PDFReflowEngine` 后必须跑快照 verify

最低 gate：

```bash
cd /Users/heo/PaperReader
regression/reflow_snapshots/run.sh verify "/Users/heo/Desktop/文献/STEMI-CMR" regression/reflow_snapshots/baselines
```

如果有 diff：

1. 先人工看 diff；
2. 确认是预期提升，再 `record` 刷 baseline；
3. 不要为了让测试通过直接刷新 baseline。

### 6.5 继续提升建议

如果后续还要继续提升，推荐顺序：

1. **增加更多 golden snapshot cases**
   - 比继续写启发式更安全。
2. **针对页底复杂混排单独诊断**
   - 例如 `no LGE... Diagnosticperf rm nce...`。
   - 不要混进 title-page orphan 规则里。
3. **如果要做标题页语义重排，先做独立实验脚本**
   - 不要直接改生产 `PDFReflowEngine`。
   - 需要单独识别标题、作者、单位、abstract、metadata，启发式风险明显高于当前修复。

---

## 7. 当前建议状态

当前版本建议作为一个稳定 checkpoint：

- 正文页逻辑相对稳定；
- asymmetric title page 已做窄范围特判；
- orphan 短碎片已做局部吸附；
- 有 5 个 golden snapshots 可防回归；
- 不建议继续无边界扩大几何启发式。
