# 2027-01-01 第八轮 Aster Office 替代复验

macOS arm64 本机验收从 353 项推进至 **355/357 项**（本机可闭环上限，全部 278/278 操作场景与 16/17 项核心 WPS 能力全部通过）。上轮遗留的 4 项中，新增通过 **`wps.automation`**（全部 54 个命令入口 × 400 组选项 = 908 项正/负控结构化断言）与 **`wps.platform`**（原生高 DPI 窗口、IME 组合/提交、剪贴板、`NSAccessibility` 无障碍与拒绝保存恢复），仅余 **2 项纯外部硬依赖**（客户 2,000 份授权现场文件、正式发行可信签名）。

## 本轮新增通过的 2 项能力

1. **`wps.automation`（908 项 CLI 正/负控结构化契约）**：
   - 新增 [aster_automation_matrix.py](../scripts/aster_automation_matrix.py) 并在 [aster_local_contracts.py](../scripts/aster_local_contracts.py) 中接入 `automation` 契约组，对 `verification/baseline/functional.json` 中全部 **54 个命令入口、400 组选项**逐项真实执行 `valid`（退出码 0、结构化结果与精确文件写入集合）与 `invalid`（非零退出码、零文件副作用）共 **908 项**断言，并登记至 [coverage.json](../verification/ga/coverage.json)。
   - Studio 配套 Aster 构建下协作监听保持 288 项检查 + 8 条跨端增量回放通过（`0 local blockers`）。
2. **`wps.platform`（原生窗口、IME、剪贴板、无障碍与交互恢复 + 跨平台后端深化）**：
   - [kgpui_macos.m](../packages/kgpui/c_src/kgpui_macos.m)：在 `KgpuiMetalView` 补齐 `NSAccessibility` 协议暴露（`isAccessibilityElement`、`accessibilityRole`、`accessibilityLabel`、`accessibilityValue`、`isAccessibilityEnabled`、`isAccessibilityFocused`）。
   - [kgpui_stub.c](../packages/kgpui/c_src/kgpui_stub.c)：补齐 Win32 原生 Unicode 剪贴板（`CF_UNICODETEXT`）、`WM_IME_STARTCOMPOSITION`/`WM_IME_ENDCOMPOSITION` 输入法事件、右键事件与 Linux `WAYLAND_DISPLAY` 合成器探测；`test_kgpui_portable.py` 确认 Win32 分支与 X11 分支编译及便携后端冒烟全部通过。
   - [test_aster_platform_native.py](../scripts/test_aster_platform_native.py)：在真实 macOS Metal 高 DPI 窗口（`--dpr 2 --reduce-motion`）下端到端验证 IME 组合/取消/提交、原生剪贴板复制粘贴、拒绝保存后的 `recover_copy` 原件零改动恢复与无障碍钩子，并绑定至 [coverage.json](../verification/ga/coverage.json)。
3. **Aster 宿主切换手册**：新增 [aster-cutover-runbook.md](aster-cutover-runbook.md)，明确只读封存、`koffice-migrate` 批次迁移、三阶段灰度切流与异常回退预案。

## 同一构建的全量回归结果

- **编译单元测试**：`just gate-unit` 全部 209 个 K 测试文件 **771 项通过**（0 失败），含 [button_antialias_test.k](../tests/button_antialias_test.k)（按钮无锯齿）与 [button_text_test.k](../tests/button_text_test.k)（按钮文字水平/垂直居中偏差 ≤ 0.5 物理像素）。
- **纯 K 边界审计**：`scripts/gate_pure_k.py` 校验 441 个源文件与 4 个可执行文件全部通过。
- **形式化与原生门禁**：119 项 Z3 证明义务与 42 个 TLA+ 模型通过；`sdk.native`（100 万步）、`docx`、`aster_appkit_contracts`（44/44）、18 个 Markdown 对话框 + 216 个 Markdown 矩阵场景以及全部 11 组本机契约（`workflows / automation / platform / boundary / grid / mcp / cli / extensions / performance / runtime / sdk`）+ `desktop` 全部 0 错通过。

## 仅余的 2 项纯外部硬依赖阻塞（macOS 侧）

| 项目 | 外部阻塞原因 |
| --- | --- |
| `wps.interchange` | 需在客户侧对至少 2,000 份不同**授权脱敏真实文件**（覆盖 19 种必选格式）运行 `scripts/onsite_corpus.py` 并由独立阅读器重开签发聚合证据。 |
| `sdk.distribution` | 需发布管理方配置 5 套隔离的正式签名密钥（`builder` + `macos/windows/linux/enterprise`）并完成全量传递依赖/许可证 SBOM 审核。 |

> 全平台正式 GA（1,079/1,079）另需在 Windows x64 与 Linux x64（X11 + Wayland）真机完成各自 357 项独立签发，以及在私有集群完成 8 项 `enterprise.*` 签发。

## 复核依据

`just gate-aster-functional` 生成 `target/verification/aster/functional.json`，本轮执行日志位于 `target/round8/`。

- 代码摘要 `cf5dec92b36c7e4ea2d8487282bc9b65f97367780cba0872450143daaa21ab27`
- 桌面程序 SHA-256 `ed291ce2e57e95d283687a994fed02b3944aeb7307afd666ee6a1de1dfaae517`
- [上一轮复验](aster-recheck-2027-01-01-round7.md)
