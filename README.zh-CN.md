# KOffice

[English README](README.md) · [MIT 许可证](LICENSE)

KOffice 是完全使用 **K 和 KGPUI** 构建的原生优先 Office 平台。它的核心价值是让办公文件在同一套直连架构中保持可编辑、可互操作、可自动化和可验证。

KOffice 面向需要完整工作流的团队。文件可以从原生桌面编辑器进入脚本、嵌入式 SDK、协作房间或受控的模型建议流程，同时保留文件内容、审阅历史和明确的审批边界。

## KOffice 提供什么

- **办公格式**：DOCX、XLSX、PPTX、PDF、Markdown、UTF-8 TXT、CSV、TSV，以及部分 HTML/HTM、XLS 和 ODS 路径。
- **原生桌面编辑**：macOS arm64 应用，使用 AppKit 和 KGPUI 的 GPU 后端，覆盖文档标签、审阅、批注、演讲者备注、公式、PDF 标记和协作流程。
- **直连自动化**：同一个 K 可执行文件提供桌面端、CLI、受限 MCP 服务、迁移工具和结构化命令架构，不额外增加包装性的 CLI 层。
- **可嵌入 SDK**：K 包、稳定 C ABI、头文件、AppKit 宿主示例，以及由宿主管理编辑建议的受限 MCP 进程。
- **协作能力**：本机房间和显式启用的 TLS 房间，支持角色、同步编辑、审阅、历史、授权变更、恢复和离线导出路径，相关跨设备能力仍在持续验收。
- **证据驱动的质量门禁**：K 单元测试、原生桌面流程、格式与 SDK 回放、协作检查、Bombadil 轨迹、Z3/TLA+ 验证和性能门禁都保留为可审查的证据。

## 架构原则

KOffice 使用纯 K 实现产品逻辑，使用 KGPUI 承担原生呈现层。代码按文档模型、服务、呈现、SDK 和验证等 DDD 边界组织。依赖通过 K 包声明并锁定在 `k.lock` 中。产品运行不依赖 Aster。

兼容性和验证边界保持清晰。Aster 只作为只读对照来源，KOffice 自己负责文档模型、运行时、桌面应用、服务和 SDK。

## 当前状态

KOffice 当前是 **macOS arm64 开发预览版和集成候选版本**。桌面、SDK、协作、格式和形式化验证的功能门禁均提供本地复验入口。

企业 GA 仍需要外部签发证据和评审权威。当前准备度报告还记录了 31 项仅存在于参考宿主、尚未完成映射证据的 Aster 断言。完整边界请查看 [GA 准备度](docs/ga-readiness.md) 和 [Aster 替代进度](docs/aster-replacement.md)。

## 真实产品截图

以下图片来自 KOffice 视觉对照验收套件中的真实 macOS 桌面截图。每张图片都标注了对应场景和生成来源。

| 产品截图 | 验证场景 | 来源 |
| --- | --- | --- |
| ![KOffice 文档编辑器](docs/screenshots/koffice-word.png) | 1280×800、英文浅色主题下的 DOCX 稳定首屏 | `target/verification/visual-parity/document-1280x800-en-US-light-2x.actual.png`，由 `just gate-visual-parity` 生成 |
| ![KOffice 表格编辑器](docs/screenshots/koffice-spreadsheet.png) | 1280×800、中文浅色主题下的 XLSX 稳定首屏 | `target/verification/visual-parity/spreadsheet-1280x800-zh-CN-light-2x.actual.png`，由 `just gate-visual-parity` 生成 |
| ![KOffice 演示编辑器](docs/screenshots/koffice-presentation.png) | 900×800、英文浅色主题下的 PPTX 稳定首屏 | `target/verification/visual-parity/presentation-900x800-en-US-light-1x.actual.png`，由 `just gate-visual-parity` 生成 |
| ![KOffice PDF 编辑器](docs/screenshots/koffice-pdf.png) | 900×800、英文浅色主题下的 PDF 页面视图 | `target/verification/visual-parity/pdf-900x800-en-US-light-1x.actual.png`，由 `just gate-visual-parity` 生成 |
| ![KOffice Markdown 编辑器](docs/screenshots/koffice-markdown.png) | 900×800、中文浅色主题下的 Markdown 稳定首屏 | `target/verification/visual-parity/markdown-900x800-zh-CN-light-1x.actual.png`，由 `just gate-visual-parity` 生成 |

### 真实操作 GIF

这些 GIF 由 KOffice 对列出的 fixture 副本执行真实 `--script` 操作，并连续采集原生桌面画面生成。它们是可回放的短流程，不是动画化的示意图。

| GIF | 展示的操作 | 验证来源 |
| --- | --- | --- |
| ![KOffice Word 编辑回放](docs/screenshots/koffice-word-edit.gif) | 追加文字，再添加 DOCX 批注 | `scripts/test_word_desktop.py`、`scripts/test_word_desktop_namespaces.py`，fixture 为 `verification/fixtures/docx/doc_01.docx` |
| ![KOffice 表格编辑回放](docs/screenshots/koffice-spreadsheet-edit.gif) | 写入数字，再写入 `SUM` 公式 | `scripts/test_sheet_derived.py`、`scripts/gate_native_e2e.py`，fixture 为 `verification/fixtures/xlsx/sheet_01.xlsx` |
| ![KOffice Markdown 编辑回放](docs/screenshots/koffice-markdown-edit.gif) | 插入 Markdown 文本并回放第二次编辑 | `scripts/test_aster_markdown_interactions.py`，fixture 为 `verification/fixtures/md/note_01.md` |
| ![KOffice 演示编辑回放](docs/screenshots/koffice-presentation-edit.gif) | 连续新增两张演示页 | `scripts/gate_native_e2e.py`，fixture 为 `verification/fixtures/pptx/deck_01.pptx` |

PDF 标记继续使用真实静态截图和专门的 [PDF 验证说明](docs/pdf.md)。当前公开 CLI schema 没有暴露原生拖选标记动作，因此 README 不会把 PDF 静态截图冒充成脚本回放 GIF。

## 快速开始

需要 macOS arm64、K 0.9.2、Python 3.9 或更高版本、`just` 和 macOS 原生编译工具。K 编译器不在 `PATH` 时设置 `KOFFICE_K_COMPILER`。

```sh
export KOFFICE_K_COMPILER=/path/to/k
just build

# 在原生应用中打开文档
target/bin/koffice --open verification/fixtures/docx/doc_01.docx --gui

# 校验演示文稿并输出 JSON
target/bin/koffice validate verification/fixtures/pptx/deck_01.pptx --json

# 查看结构化命令架构
target/bin/koffice schema --json
```

构建嵌入式 SDK 并运行宿主示例：

```sh
just sdk-build
just demo-sdk
```

SDK 手册见 [sdk/README.md](sdk/README.md)，命令和 MCP 契约见 [docs/cli.md](docs/cli.md)。

## 如何复验

根据改动范围选择对应门禁。`just gates` 执行核心构建和发布检查。`just gate-native-e2e` 通过真实 macOS 窗口和输入事件进行验收。`just gate-collaboration`、`just gate-sdk`、`just gate-formal`、`just gate-perf` 和 `just gate-bombadil` 分别覆盖协作、SDK、形式化验证、性能和随机回放证据。

生成企业准备度报告：

```sh
python3 scripts/test_ga.py
python3 scripts/gate_ga.py --report-only
```

报告写入 `target/verification/`。完整命令矩阵见 [docs/ga-readiness.md](docs/ga-readiness.md)。

当前已记录的证据包括 199 个通过的 K 单元测试文件、747 个测试、119 项 Z3 证明义务，以及 42 个 TLA+ 模型中的 1,743,329 个不同状态，并覆盖原生桌面、SDK、协作和格式回放门禁。这些数字对应已检查的代码快照，不代表企业 GA 已获批准。

## 文档入口

- [Aster 替代进度](docs/aster-replacement.md)
- [GA 准备度与证据](docs/ga-readiness.md)
- [SDK 接入手册](sdk/README.md)
- [协作说明](docs/collaboration.md)
- [Bombadil 端到端测试](docs/bombadil.md)
- [桌面预览](docs/desktop-preview.md)
- [部署预览](deploy/preview.md)

## 贡献方式

产品逻辑保持纯 K，实现变更时保留 DDD 边界，在 `k.kcl` 中声明依赖，并为行为变化补充可复现证据。提交前请遵循 [AGENTS.md](../AGENTS.md) 并运行受影响的门禁。

## 许可证

KOffice 使用 [MIT 许可证](LICENSE) 发布。
