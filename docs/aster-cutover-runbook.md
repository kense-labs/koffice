# Aster Office → KOffice 生产切换与回退手册

本文档提供 Aster Studio / Desktop / Work 宿主从 `@aster-ai-lab/office 0.312.0` 与 `aster-office-cli 0.45.0` 正式切换至 KOffice 原生引擎（K API / C ABI / `koffice-cli` / `koffice-server`）的标准操作流程与回退预案。

## 1. 切换前置条件

1. **门禁就绪**：目标平台达到 `355/357` 本机功能闭环（含 `wps.automation` 908 项 CLI 契约与 `wps.platform` 原生窗口/IME/无障碍验证），且目标企业候选已通过 `just enterprise-check`（1,079/1,079 签发验证）。
2. **宿主接口对齐**：参照 [aster-api-map.md](aster-api-map.md) 将原有 npm/React/Vue 调用迁移至 `sdk/include/koffice.h`（60 个稳定 `ko_v1_*` C 导出）或 `import koffice_sdk;`。
3. **只读封存**：原 Aster 系统的历史操作记录、审批流与权限留在原系统只读归档；仅将已保存的最终物理文件（DOCX/XLSX/PPTX/PDF/MD）纳入迁移批次。

## 2. 迁移与灰度切换步骤

```sh
# 1. 预检原目录并生成确定性批次清单（零写入）
koffice-migrate scan --source /path/to/aster-export --manifest /path/to/batch.json --json

# 2. 试运行导入并独立校验文件完整性
koffice-migrate import --manifest /path/to/batch.json --target /path/to/koffice-vault --dry-run --json

# 3. 正式导入并核对源目录零改动与批次 SHA-256
koffice-migrate import --manifest /path/to/batch.json --target /path/to/koffice-vault --json

# 4. 启动独立 KOffice TLS 协作服务并执行双客户端烟雾验证
just gate-aster-pilot gate-room-drafts gate-aster-migration
```

### 宿主灰度切流顺序
1. **阶段 A（只读预览灰度）**：宿主通过 `ko_v1_session_open(..., readonly=1)` 与 `ko_v1_editor_render` 承接 10% 流量，核对渲染与公式重算零回归。
2. **阶段 B（受控编辑与 AI 审批灰度）**：接入 `ko_v1_room_connect`、`ko_v1_room_open_review` 与 `ko_v1_room_apply`，验证并发冲突、离线草稿（`room_prepare` / `room_resume`）与即时撤权。
3. **阶段 C（CLI/MCP 全量切流）**：将自动化脚本与 Agent 工具切换至 `koffice-cli` 与 `koffice-sdk-mcp`，保留 `office_install_compat` 离线修复能力。

## 3. 异常回退预案

- **触发条件**：任一格式出现无法重开的损坏产物、协作提交出现未预期 `KO_COMMIT_UNKNOWN` 无法恢复，或延迟 P95 持续超出 200ms SLA。
- **回退动作**：
  1. 停止新会话写入，调用 `ko_v1_room_export` 导出当前最新已确认版本；
  2. 通过 `koffice-migrate verify` 核对原封存基线未被修改；
  3. 宿主切回原 Aster 只读/编辑通道，并保留 `koffice-server` 权威日志与 PostgreSQL 账本供事后审计。
