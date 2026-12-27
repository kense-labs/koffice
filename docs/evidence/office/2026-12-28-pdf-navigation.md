# 2026-12-28 窄窗校对、PDF 视图和审批复验

**完整替代与企业发布仍被阻断。** 本轮在 macOS arm64 上复验，接续[上轮记录](2026-12-28-desktop.md)。生产代码为 `c20aeff`，包含上游 `694fee3` 与 `6fcbfc5`。沿用 K 与 KGPUI 的直连架构。

| 核对对象 | SHA-256 |
| --- | --- |
| k.lock | `2a20854d9ab78b55c2b41b84b66f503e795b05d60efb39f91e895261e606cff1` |
| target/bin/koffice | `55111817848bdfb3544e3420da36d846e9e5eeb8c1e898c421fdea12356baa60` |
| target/sdk/koffice/lib/libkoffice.dylib | `229d6d694170edc95cd90b851cbca48fb33a40150fdb3e7452541947c3b566eb` |

## 桌面与编辑器

- [Word 桌面脚本](../../../scripts/test_word_desktop_proofing.py)在 320、375、420 像素宽度分别使用 1 倍和 2 倍显示比例。每种配置下检查有无选区时的缩小、放大和校对入口，共 36 组。缩放从 90% 分别变成 80% 和 100%，无选区时点击校对位置不会打开弹窗。另做 6 组应用、保存和重开，KOffice 和 Aster 均读到选区语言 en-GB，东亚语言与复杂文字语言保留。
- [纯 K 校对走查](../../../verification/aster/proofing.k)核对英文标题、420px 弹窗四角和输入框开合。建议列表收起后按 25ms 间隔检查 13 次，确认草稿和焦点稳定，末帧无选项残留。Tab 后焦点转向应用按钮，原版要求的跟随样式按钮仍缺失。
- PDF 桌面脚本通过 44 项，含 640、899、900、1280 像素的前后翻页和边界。SDK 走查核对 37 次页码变化、只读权限、缩略图、旧版本拒绝和视图隔离。原版三页样本的只读翻页改变正文画面，返回首页后原帧与会话快照均恢复。
- `just gate-e2e` 通过 102 个样本、11 条桌面路径、实际 WebSocket 同步和 GPU 检查。五格式 TLS 协作、DOCX/XLSX 合成试点的迁移、重新审批、重启和 Aster 重开均通过。
- 本轮系统锁屏，原生 E2E 报 `No key window for file tabs`。原生 Bombadil 在第 16 步报 `No key window for bombadil-xlsx`，轨迹位于本机 `target/verification/bombadil/run-mfdq_q0k/walk.bin`。当前构建仍缺三档 Word 宽度的 AppKit 实窗复验。
- 像素对照 280 帧均不完全相同，无缺失基线、跳过或比较错误。总差异 10,118,888 像素。对照上轮同一基线，只有 640 和 768 像素宽的 16 帧 PDF 发生变化，14 帧差异增加、2 帧减少，净增 1,444 像素。差异最大的单帧为英文浅色 Word 1280×900、2 倍显示，140,852 个差异像素中有 98,677 个位于功能区面板。详见本机 `target/verification/visual-parity/index.html`。

## 证明与回放

- `just gate-formal` 使用 K v0.9.2（runtime `2cc3ef25422c`）对 `packages/koffice_surface/workspace.k` 执行 `k verify`，参数为 `--solver builtin --stats --no-cache --json`。通过 148 条证明义务，29 条为桌面具名契约。新增 `pdf_step_page` 覆盖范围、前进、后退、首尾停止五项。独立 Z3 重放 119 条策略义务，42 个 TLC 模型探索 1,743,329 个不同状态。
- 校对走查入口另跑内置验证，3,837 项由编译器证明，148 项由求解器验证，71 项为外部调用假设。无反例、空证、弱规格、未知或失败。计时、文件系统和像素由实际走查检查。
- SDK 双会话及五格式交错走查各生成并回放 10,000 步。草稿回放 64 步，Markdown 回放 234 个场景，无窗口诊断回放 57 种动作共 114 步。这些结果均未计入原生窗口凭据。
- `KOFFICE_UNIT_WORKERS=5 just gate-unit` 通过 189 个文件、715 项编译测试，用时 1,097,749ms，零失败、跳过和筛除。`gate_ga.check_formal` 已对照本轮源码、锁文件和测试声明复核。
- `just gate-sdk` 在仓库外核对 60 个 C 导出、102 个文件、K/C/macOS 宿主与 274 次 MCP 调用。新增[第 2 页旋转审批](../../sdk-ga.md#pdf-翻页与指定审批)的跨页验证，检查提案人不能自批、批准后只生效一次、撤销重做和重开。篡改目标页、当前页或最终角度的回执均被拒绝。

## Aster 与 GA

- 234 个 Markdown 场景、132 个快捷键探针仍有 6 项引擎保存回调未验证。[其他 44 个场景](../../aster-journeys.md)中 41 个有部分证据。213 条断言核对 145 条，未发现不一致，剩余 68 条。基础控件布局、普通动效和减少动效尚未执行。
- `just gate-aster-functional` 返回 1。macOS 本机仅离线安装兼容和形式化两项满足完整观测，剩余 355 项。格式交换仍缺现场授权的真实文件聚合记录。
- `python3 scripts/test_ga.py` 通过 30 项。365 项要求中 360 项有部分测试，3 项已绑定，2 项未登记。正式 `python3 scripts/gate_ga.py` 返回 1，缺经评审的候选构建授权和签发方。macOS、Windows、Linux 各 0/357，企业 0/8。
- `python3 scripts/gate_ga.py --report-only`、`python3 -B scripts/gate_aster.py --report-only` 和本机功能报告的源码清单摘要为 `e7f2818f69070d84ed953cd109eac1f0464c4165a8e8e991b494b5ccf4802133`。诊断报告不批准发布。
- SDK 门禁更新后已重跑合成协作试点，旧回执失效问题已清除。文件、CLI、MCP 组本地检查无阻断。编辑器缺原生 E2E 和原生 Bombadil，协作缺原生联调，SDK 预览打包仍受原生 Bombadil 阻断。企业组只接受签发凭据。
