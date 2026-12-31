# 2027-01-01 第九轮 Aster Office 替代复验（全量收口与合规打包）

macOS arm64 本机验收保持单机物理上限 **355/357 项**（278/278 操作场景全部通过），并在纳入 19 格式纯 K 内核（`odf.k`、`rtf.k`、`legacy_formats.k`）、桌面 ODT/ODP/RTF 打开与 PDF 导出、SDK 扩展（`extensions.k`）、企业部署清单（`deploy/private-cloud.json`、`deploy/offline.json`）及升级版 CycloneDX 1.5 合规 SBOM 后的最新源码快照上完成全量回归与全套打包核验。

## 本轮新增交付与复验结论

- **全量编译单元测试**：`just gate-unit` 全部 **211/211 个 K 测试文件、775 项编译测试通过**（较第八轮新增 4 项：`interchange_formats_test.k` 3 项 + `sdk_extensions_test.k` 1 项），按钮无锯齿（`button_antialias_test.k`）与按钮文字 ≤ 0.5 物理像素居中（`button_text_test.k`）零回退。
- **形式化与原生门禁**：119 项 Z3 证明义务与 42 个 TLA+ 模型（1,743,329 状态）通过；全部 11 组本机契约（`workflows / automation / platform / boundary / grid / mcp / cli / extensions / performance / runtime / sdk`）+ `desktop` + `sdk.native`（100 万步）+ `docx` + `appkit`（44/44）+ 234 Markdown 原生矩阵 + Bombadil（桌面/无头/格式/草稿/Markdown/SDK）+ E2E + 协作 + 试点 + 迁移全部 0 错通过。
- **合规 CycloneDX 1.5 交付归档与 SBOM**：
  - 桌面包 `koffice-desktop-0.1.0-preview.6-macos-arm64.tar.gz`（36 个文件，CycloneDX 1.5 含文件级许可证与依赖图）：`5e72aae0d37b82b249118a09fbd1d21348d86c3d0e16e98294c07a62aac491fb`
  - SDK 包 & 集成包 `koffice-sdk-0.1.0-preview.6-macos-arm64*.tar.gz`（471 个文件，CycloneDX 1.5 含文件级许可证与依赖图）：`1f23a04461099a8698a8d2ab1fc2a3f9be3806a0842f3c4002e50d2d5b84254e`
- **跨平台 1,079 项交接体检**：新增 [ci_cross_platform_checklist.py](../scripts/ci_cross_platform_checklist.py)，一键输出 macOS / Windows / Linux / Enterprise 四端验收进度、归档 SHA-256、签发公钥状态及外部执行命令。

## 仅余的 2 项纯外部硬依赖阻塞（macOS 侧）

| 项目 | 外部阻塞原因 |
| --- | --- |
| `wps.interchange` | 需在客户侧对 ≥ 2,000 份不同授权脱敏真实文件运行 `scripts/onsite_corpus.py` 并由独立阅读器重开签发聚合证据。 |
| `sdk.distribution` | 需发布管理方配置 5 套隔离的正式签名密钥（`builder` + `macos/windows/linux/enterprise`）并完成正式签发晋级。 |

## 复核依据

`just gate-aster-functional` 生成 `target/verification/aster/functional.json`，本轮完整执行日志位于 `target/round9/`。

- 代码摘要 `7a97c88b02a1249eb84c2b57091067347482bcd4372dc693196897e7398359cd`
- 桌面程序 SHA-256 `a23c9369d7ab12460afb99d4a0302e7c803aa06ac5bcdd2ceaadd849080a9ec0`
- [上一轮复验](aster-recheck-2027-01-01-round8.md)
