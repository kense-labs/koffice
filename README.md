# KOffice

用 K 和 KGPUI 构建的嵌入式 Office 套件，提供 K 接口、C ABI、受限 MCP 服务、独立桌面应用和命令行工具。当前 macOS 版本能打开 DOCX、XLSX、PPTX、Markdown、PDF，也可在本地编辑 UTF-8 TXT、CSV、TSV 和[简单 HTML、HTM](docs/aster-replacement.md#本地文本文件)，支持[部分单表 XLS、ODS](docs/aster-replacement.md#本地旧版表格与-ods) 和 [18 个桌面模板](docs/aster-replacement.md#桌面模板)。**完整替代尚未通过验收**。功能验收以真实操作、文件内容、协作收敛和自动化接口为准。截图差异仅供诊断。

[Aster 替代进度与验收](docs/aster-replacement.md) · [原宿主 API 对照](docs/aster-api-map.md) · [最终文件迁移](docs/aster-migration.md) · [离线安装与修复](docs/compat-install.md)

[WPS 核心功能对照与交付顺序](docs/wps-coverage.md) · [协作试用、权限与版本恢复](docs/collaboration.md) · [Bombadil 功能端到端测试](docs/bombadil.md)

## macOS arm64 开发预览包

在已登录的图形会话执行 `just gates`，然后用 `just desktop-package` 和 `just sdk-package` 生成桌面包和 SDK。桌面包位于 `target/desktop/`，提供[五类示例及启动说明](docs/desktop-preview.md)。SDK 位于 `target/sdk/`。独立服务和存储适配器见[单机部署说明](deploy/preview.md)。以上预览未通过企业签发。

## 嵌入式 SDK 预览

[SDK 接入手册](sdk/README.md) · [C 头文件](sdk/include/koffice.h) · [AppKit 宿主](sdk/examples/macos.m) · [企业交付范围](docs/sdk-ga.md) · [GA 验收矩阵与凭据](docs/ga-readiness.md)

```sh
just sdk-build
just demo-sdk
```

在 macOS 示例窗口选择 DOCX 合同或 XLSX 报表，直接修改示例条款或报表数值，也可用本地输入模拟模型建议，预览后由指定人员批准或拒绝。结果可以保存为新副本，关闭后丢弃未保存的草稿。也可按 ⌘O [打开自己的文件](docs/embedded-files.md)，按唯一文字定位 DOCX 条款，按首表地址定位 XLSX 单元格。宿主管理事件循环、身份与模型凭证。另有一个只允许读取指定文件和创建建议的 MCP 进程。

```sh
target/sdk/koffice/bin/koffice-sdk-mcp --kind md --file verification/fixtures/md/note_01.md
```

## 运行

在仓库根目录执行。编译需要 K 0.9.2、Python 3.9 或更高版本、just 和 macOS 原生编译工具。通过 `KOFFICE_K_COMPILER` 指定编译器，或安装到 `target/tools/klang/k` 或 PATH。K 包从本仓库离线解析，产品运行不依赖 Aster。

```sh
just build
just demo-collaboration-tls
target/bin/koffice --open verification/fixtures/docx/doc_01.docx --gui
target/bin/koffice --open verification/fixtures/xlsx/sheet_01.xlsx \
  --headless-capture target/sheet.png --width 1280 --height 800 --dpr 2 \
  --theme light --locale zh-CN
target/bin/koffice validate verification/fixtures/pptx/deck_01.pptx --json
target/bin/koffice mcp
```

[AI 与脚本调用指南](docs/cli.md)包含命令发现、写入行为和公式读回示例。执行 `target/bin/koffice schema --json` 查看 61 个命令和 3 个命令组。

CLI 的 `create` 默认拒绝覆盖同名文件，显式传入 `--force` 才可替换已有普通文件。DOCX 的 `find` 支持按正文段落路径搜索，也可传入 `--regex`。桌面进程可以重复传入 `--open`。脚本参数 `--script` 接受操作数组，`--output-state` 输出活动标签状态。脚本中的保存会改写打开的文件。建议对副本试用，尤其是含有复杂样式、公式、表单或嵌入资源的文件。下例包含真实保存和重开。

```sh
cp verification/fixtures/md/note_01.md target/notes.md
printf '%s\n' '[{"action":"ime_commit","text":"第二段"},{"action":"save"}]' > target/edit.json
target/bin/koffice --open target/notes.md --script target/edit.json --output-state target/state.json
target/bin/koffice --open target/notes.md --headless-capture target/notes.png
```

## 如何复验

- 修改 K 包后运行 `just lock` 并审查 `k.lock`。日常运行 `just build` 会检查现有锁，记录输入文件、桌面程序、命令行工具、迁移工具和独立协作服务的摘要。改变产品源码或替换二进制后要重新构建。
- 形式化验证使用 Z3、Java、TLA+ Tools 1.7.4。可设置 `KOFFICE_Z3`、`KOFFICE_JAVA` 和 `KOFFICE_TLA_JAR`。工具位置及摘要检查见 [toolchain.py](scripts/toolchain.py)。验证契约与模型的锁位于 [verification](verification/)。
- 参考仓库默认为只读的 `../../aster`，可用 `KOFFICE_ASTER_BASELINE` 指向相同版本的其他副本。基线检查依赖已构建的 Office dist、Studio 测试目录及原版 CLI。可用 `KOFFICE_ASTER_OFFICE_BIN` 指定该 CLI。版本和场景清单见 [office.json](verification/baseline/office.json)。
- 在 `just build sdk-build` 后运行 `just gate-bombadil` 执行 62 种操作的两轮随机测试和完整回放。首次使用会下载并校验 Bombadil 0.9.0，离线可用 `KOFFICE_BOMBADIL` 指向相同的官方可执行文件。需要已登录的 macOS Apple Silicon 图形会话。
- `just gates` 从构建开始执行发布检查。单项报告保存在 `target/verification/<名称>/report.json`。全部通过后 `just sdk-package` 生成本地预览压缩包。桌面与 SDK 的联合签名包另需显式提供签名种子。
- 可选的画面对照需要 Pillow 和同平台参考归档。使用 `just visual-restore` 恢复本地归档，`just visual-smoke` 或 `just gate-visual-parity` 排查差异。截图或对照结果均不参与发布判断。见[采集和诊断说明](scripts/visual/README.md)。

| 命令 | 检查内容 |
| --- | --- |
| `just baseline-check` | 只读核对 Aster 修订、资源、字体、接口和 278 个场景标识。此步骤不执行这些场景 |
| `just gate-boundaries`、`just gate-pure-k` | 包分层、FFI 入口、原生桥和 macOS 二进制依赖 |
| `just gate-formal` | K 策略契约、Z3 交叉验证和独立重放、证明证书、TLC 有界状态检查、78 项故意移除保护条件的反例检查 |
| `just gate-sdk` | 在仓库外搬移、离线编译和运行 K、C、AppKit 宿主，覆盖旧头文件与宿主、新的合同和报表审批、MCP、TLS 房间、丢失回执与保存中断 |
| `just gate-bombadil-formats` | 交错维护五个格式各异的 C 会话，核对审批、提交、撤销、重做、重开、文件内容和跨会话隔离 |
| `just gate-bombadil-sdk` | 通过共享库持续操作两份独立文档，生成并回放一万步，验证版本、权限、历史、审批、内容和会话隔离 |
| `just gate-unit` | 同一源码快照的 K 原生测试，跳过、遗漏或筛除测试都会失败。可用 `KOFFICE_UNIT_WORKERS=5 just gate-unit` 限制并发数（1–8，默认上限 8）。每次启动清除旧单测报告，单项超时仍为 600 秒 |
| `just gate-ab-cli-mcp` | Aster 与 KOffice 按 ABBA 顺序对比选定操作，交叉读取 OOXML 变更和 Yjs 更新 |
| `just gate-e2e` | 文件验证及损坏样本、11 条桌面流程、WebSocket 同步、签名与加密回归、GPU 探测 |
| `just gate-native-e2e` | 生产版窗口启动和关闭、AppKit 事件、DOCX 批注与字符格式重开、XLSX 选区填充、房间恢复和双窗口 PPTX 备注自动同步 |
| `just gate-collaboration` | 五类文件双客户端、TLS 下载与回放、权限变更与撤销、DOCX 选区格式和审阅、表格区域和备注并发冲突、丢失确认后重试、版本恢复、服务重启与离线导出 |
| `just gate-server` | 独立 K 服务的启动、状态与操作恢复 |
| `just server-package` | 生成[单机服务试用包](deploy/preview.md)，从解压目录复测 TLS、审批、重启及独立的数据库和对象存储客户端 |
| `just gate-enterprise-postgres gate-postgres-adapter` | 用本地 PostgreSQL 16 容器验证[账本](deploy/postgres/README.md)和 [K 客户端](deploy/postgres/ADAPTER.md)，需要本地镜像和 SDK |
| `just gate-s3-adapter` | 联调 SDK、[K 对象客户端](deploy/s3/README.md)、MinIO 与 PostgreSQL，需要本地镜像 `bitnamilegacy/minio:2025.7.23` 和 `postgres:16-alpine` |
| `just enterprise-cli`、`just enterprise-markdown` | 在临时目录核查 CLI 和 MCP 行为，逐项诊断 [234 个 Markdown 场景](docs/markdown-coverage.md) |
| `just gate-bombadil-markdown` | 234 个 Markdown 场景的随机走查、回放和多余保存反例。使用正式桌面程序的脚本输入 |
| `just gate-room-drafts`、`just gate-bombadil-drafts` | 合同和报表断线暂存、重连合并、冲突副本、撤权和重启去重 |
| `just gate-aster-pilot` | 原版生成 DOCX 和 XLSX，迁入独立 K 服务，K 与 C 客户端并发编辑、重新审批、重启恢复及原版重开 |
| `just gate-compat`、`just gate-aster-migration` | 离线组件生命周期及五类最终文件迁移，使用隔离目录 |
| `just aster-journeys`、`just gate-aster-functional` | [44 项补充走查](docs/aster-journeys.md)与本机 357 项功能验收，缺少原始观测时阻断 |
| `just aster-readiness`、`just gate-aster` | 分组检查原版清单、局部行为和企业凭据。严格命令遇到未完成项会失败 |
| `just ga-readiness`、`just gate-ga` | 前者生成企业验收缺口看板。后者核验三端和企业证据，缺少凭据会阻断 GA。开发预览单独打包 |
| `just gate-perf` | 公式计算、分页、Markdown、虚拟视口和帧抓取预算 |
| `just gate-bombadil` | 随机操作五类编辑器、多标签、原生窗口、TLS 房间、CLI、MCP、SDK 和 AI 提案，验证变更和重开、失败反例、轨迹完整性及回放一致性 |

## 当前边界

- [工作区](packages/koffice_surface/workspace.k)按标签保留原始文件、历史和保存点。多文件窗口底部显示当前文件及未保存标记，脚本可从 [`data.tabs`](docs/cli.md#从同一入口操作桌面) 核对路径和稳定索引。检测到磁盘变更会拒绝覆盖。显式保存中断时可使用[恢复副本](docs/sdk-ga.md#保存中断恢复)。不遵循同一写入协议的外部程序仍可在校验后替换文件。DOCX 已接入段内字素选区、四种字符格式、校对语言、段落标题、自动换行、跨样式替换与批注，复杂域和修订等结构仍有编辑限制。XLSX 支持多表切换、跨表公式、TSV 区域粘贴、公式填充与按表写回。PPTX 导入支持形状定位和演讲者备注，单个形状最多显示 256 字节文字，备注编辑上限为 512 字节。复杂格式、大区域操作与演示对象操作仍有缺口。
- 桌面协作支持本机房间和显式启用的 TLS 房间。房间内有查看、评论、编辑和所有者四种角色。支持下载原件、同步编辑、动态授权与撤销、查看历史和所有者确认恢复。TLS 已在同机独立进程间验证，仍需跨设备实测。离线自动合并与云端存储尚未实现。
- [字形渲染](packages/koffice_raster/)支持打包的 TrueType 和 CFF 字体。仍需完善字形塑造、字距、提示及合成。PDF 已有纯 K 解析、部分图元绘制、旋转和批注保存。复杂页树、跨段交叉引用、加密文件及完整表单编辑仍未完成。
- 现有像素矩阵只覆盖各编辑器打开固定文件后的稳定首屏。全量交互、协作状态、异常恢复和命令返回结构仍需按清单扩展。23 个 MCP 工具中，原版安装兼容工具可能下载程序，仅在 KOffice 侧调用。KOffice 在本地安装或修复同版本 CLI 副本。形式化结果限于列出的策略契约与有限模型。
- [KGPUI](packages/kgpui/kgpui.build) 的 macOS 后端使用系统窗口、事件和 GPU 接口。Windows 和 Linux 仍为占位后端，不能通过真实窗口检查。三端均须独立完成原生交互与功能验收。

Aster 的 11 组 TLA+ 模型及参考画面只用于对照。原项目许可见 [ASTER-LICENSE](verification/tla/ASTER-LICENSE)。四份字体的许可随字体保存在 [assets/fonts](assets/fonts/)。
