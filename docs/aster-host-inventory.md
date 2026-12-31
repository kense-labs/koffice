# Aster 仓库 Office 宿主引用盘点与切流映射

对同机 `/Users/roylin/code/aster` 执行 `git grep` 只读盘点后确认，原 `@aster-ai-lab/office` 网页包已从主宿主解耦，当前仅余 **4 处活跃源码/测试文件**仍包含 `aster-office` / `@aster-ai-lab/office` 引用（其余命中均为历史归档与证据文档）：

| Aster 仓库路径 | 角色 | 切流动作 |
| --- | --- | --- |
| `crates/use/tool-acquire/src/catalog.rs` | 工具获取目录 | 将 `aster-office` 工具条目切换指向 `koffice-cli` 交付源与 SHA-256 清单 |
| `k/packages/aster_cli/tool_store.k` | K 侧 CLI 工具仓库 | 将默认 Office 工具解析切至 `koffice-cli`（保留 `office_install_compat` 兼容校验） |
| `crates/rust-reference/acp/src/office_read_tests.rs` | ACP 读取回归测试 | 切换测试夹具调用至 `koffice-cli` 并核对 JSON 输出契约 |
| `k/verification/tui/headless_test.k` | TUI 无头测试 | 更新工具名/能力断言与 `koffice-cli` 对齐 |

## 配合使用的 KOffice 交付工具

- 候选包组装：`PYTHONPATH=scripts python3 -B scripts/build_enterprise_bundle.py --scope <macos|windows|linux|enterprise> --output <dir>`
- 四端交接体检：`PYTHONPATH=scripts python3 -B scripts/ci_cross_platform_checklist.py`
- 切流与回退手册：[aster-cutover-runbook.md](aster-cutover-runbook.md)
