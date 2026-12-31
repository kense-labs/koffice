# Aster Office 替代进度与验收

[2027-01-01 第九轮复验](aster-recheck-2027-01-01-round9.md)覆盖全部 357 项。当前 macOS 构建在最新源码（含 19 格式纯 K 内核、ODT/ODP/RTF 桌面打开与 PDF 导出、SDK 扩展及 CycloneDX 1.5 合规 SBOM）上保持 **355/357 项**（操作流程 278/278、211 文件 775 项编译单测全过、桌面/SDK/集成包全部复核），仅余 2 项纯外部硬依赖阻塞（2,000 份客户授权现场语料、正式发行可信签名）。参阅[宿主切换手册](aster-cutover-runbook.md)、[演示设计与放映](slide-design-and-playback.md)及[文字审阅和表格分组汇总](review-and-summary.md)。

**当前可在 macOS arm64 试用合同和报表的迁移、协作及审批。完整替代和企业 GA 仍被阻断。** 本文记录 `0.1.0-preview.6` 的交付边界。对照对象为只读 Aster `a24ecc6ea`，Office 0.312.0，CLI 0.45.0。产品独立运行，浏览器组件的调用者依据[接口对照表](aster-api-map.md)迁移到 K API 或 C ABI。交付范围不含原宿主适配层。

[2026-12-28 桌面与门禁复验](evidence/office/2026-12-28-sheet-print/README.md)区分了当前构建的脚本、离屏绘制和原生窗口结果。

## 先复验两条试点流程

在已准备好 K 编译器、原版参考 CLI 和桌面依赖的 macOS 主机上执行。

```sh
just build sdk-build baseline-check
just gate-aster-pilot
just gate-room-drafts
just gate-aster-migration
just gate-compat
```

[试点程序](../scripts/test_aster_pilot.py)在临时目录运行冻结的 Aster CLI，创建带有中文条款的合同和含单价、合计的报表。将 SDK 整体复制到仓库外，离线编译 K 示例，用随包的迁移工具预检并按批次摘要导入，启动独立 K 协作服务。原系统的历史、审批及权限留在原系统只读归档。新房间从版本 0 开始。

1. C ABI 宿主发起包含两项操作的提案，核对无审批、错误审批人、错误摘要和私自修改均被拒绝。指定人员的身份由测试宿主模拟。
2. K 客户端先修改合同甲方或报表单价。尝试提交旧审批时，服务拒绝过期版本，日志保持不变。
3. 以版本 1 重新预览并审批，同批两项操作只增加一个版本。检查双方导出字节、版本 2 的日志、提案摘要和重复提交拒绝。
4. 终止服务后重新启动，另以只读身份重开。独立读取 OOXML 包，确认无关部件未变。用 Aster 重开导出副本，核对合同期限已改为 45 日，单价 125.5、两件合计 251。再次校验迁移源目录和批次内容。

结果见 `target/verification/aster-pilot/report.json`。此测试使用合成文件、回环 TLS、模拟审批身份和单机服务。客户脱敏文件、真实 OA、OIDC、私有云和离线内网仍需独立验收。在 AppKit 中试用自己的文件可参阅[外部文件编辑](embedded-files.md)。生产迁移前需阅读[迁移与回退说明](aster-migration.md)。

## 断线期间的人工修改

在宿主保存 `room_prepare` 返回的记录，使用原始文件和相同身份重连后逐条调用 `room_resume`。DOCX 唯一文本替换可以跟随同段前方的字节偏移，XLSX 的独立单元格可合并。同一范围出现重叠、历史恢复、审批批次或待提交公式的版本过期时，宿主保留记录，用 `room_draft_copy` 和 `room_export` 分别取回原基线上的本地修改及最新远端版本。最终选择由人提交。AI 提案到期或版本过期后需重新审批。

[真实重连测试](../scripts/test_room_drafts.py)在 TLS 服务停止后生成草稿，验证身份隔离、撤权、重启后重试以及冲突副本。原始文件和未涉及的 OOXML 部件逐字节核对。当前依赖可信宿主管理账号、队列与冲突处理界面。多节点恢复和跨设备收敛仍待验收。

## 分项判定

```sh
just gates
just enterprise-markdown
just aster-journeys
just aster-readiness
just gate-aster-functional
just gate-aster
```

第一条命令需要已登录的图形会话。`aster-readiness` 和 `gate-aster` 都重新核对 Aster 基线和当前构建，执行文件、迁移、CLI 与安装探针，读取并校验其他测试报告，逐项核验企业凭据。诊断看板位于 `target/verification/aster/report.json`，固定为 `diagnostic_only=true`、`ok=false`。正式检查写入同目录的 `all.json`，每个分项也可单独运行，输出对应分组的 JSON。诊断命令成功只说明生成了报告。

| 分项 | 分配的需求 | 已验证范围与剩余工作 |
| --- | ---: | --- |
| `just gate-aster-editors` | 291 | 包含原版 278 个场景及 13 项编辑和平台要求。[Markdown 的 234 项](markdown-coverage.md)已有脚本走查与回放。[其他 44 项](aster-journeys.md)的 213 条断言中，已在 43 个场景中检查 181 条。仍需逐项原生验证及完整 WPS 编辑能力 |
| `just gate-aster-files` | 2 | 另按原版 13 个扩展名与 18 个模板 ID 实测。13 个扩展名各通过一个打开、编辑、保存和独立进程重开样本。18 个模板通过创建、编辑、保存和重开。XLS、ODS 仅覆盖下述单表子集。仍缺三端正式凭据 |
| `just gate-aster-cli` | 30 | 29 条原生命令与自动化兼容要求。另见下方的独立选项样本及静态清单 |
| `just gate-aster-mcp` | 23 | 全部工具均有选定调用，`office_install_compat` 执行[离线安装和修复](compat-install.md)。仍需逐工具校验完整参数、错误和副作用 |
| `just gate-aster-collab` | 1 | 五格式双写入者、撤权、历史恢复、上述双客户端试点。支持合同和报表有限离线补交。多设备网络和跨平台收敛待验 |
| `just gate-aster-sdk` | 10 | 60 个 C 导出、仓库外 K/C/AppKit 宿主、受限 MCP、长会话和五格式交错回放。仍需三端兼容性、安装升级及完整原生验证 |
| `just gate-aster-enterprise` | 8 | 使用独立企业凭据核验部署、持久化、容量、恢复、客户试点及支持。单机部署包和适配器联调只用于预览 |

分组按需求 ID 互斥展开。每个平台需 357 份签发凭据，另有 8 份企业凭据。局部探针、文件样本和 Bombadil 步数不能抵扣凭据。正式检查在缺少功能、证据过期或缺少签发时阻断。总检查还要通过本地预览发布条件和[企业 GA 判定](ga-readiness.md)。`just sdk-package` 只交付开发预览。

### 独立功能检查

`just gate-aster-functional` 在本机核对 357 项。输入绑定本机二进制、SDK 构建与源码，独立于企业签发。结果在 `target/verification/aster/functional.json`，`missing` 列出未观察到的要求。只有全部通过才返回 0，即使通过也不授权发行。重新构建或更换源码后需重新执行。

形式化报告和离线修复样本由脚本直接检查。其他已登记的功能测试从 `target/verification/aster/evidence/<scope>/` 读取原始轨迹和观测，结构沿用[企业验收矩阵](ga-readiness.md)，标识使用本机报告中的 `source`、`candidate.id` 和 `candidate.builds[scope].artifact`。不能用已生成的诊断看板代替轨迹。GA 必须重新核验正式候选的三端和企业签发索引。

## 桌面模板

先执行 `target/bin/koffice --create-template blank-document 新文档.docx`，再执行 `target/bin/koffice --open 新文档.docx --gui`。创建命令仅接受不存在的目标路径，模板 ID 与扩展名必须匹配。已有文件不会作为模板输入。

| ID | 目标文件 | 初始内容 |
| --- | --- | --- |
| `blank-document` | DOCX | A4，一段空正文 |
| `blank-markdown` | MD、MARKDOWN | 零字节 |
| `blank-spreadsheet` | XLSX | 工作表1，空白区域 A1:Z60 |
| `blank-presentation` | PPTX | 一张白色标题幻灯片，标题和副标题占位符 |

这里核对生成文件和桌面重开。占位符位置、字号与颜色按文件中的 OOXML 验证，尚未验收原生交互和排版一致性。

### 示例模板

用 `target/bin/koffice --home` 查看 ID。以下 14 个模板从 Aster a24ecc6ea 的 Office 0.312.0 导出为静态文件，随桌面程序编译，运行时无需 Aster。许可见 [MIT 原文](../assets/templates/LICENSE)。例如执行 `target/bin/koffice --create-template quarterly-plan 季度计划.xlsx`。

| 格式 | 模板 ID |
| --- | --- |
| DOCX | `project-brief`、`document-comparison`、`table-of-contents`、`document-index`、`text-effects`、`run-borders`、`run-shading`、`proofing-languages` |
| XLSX | `quarterly-plan`、`data-validation`、`conditional-format`、`structured-references` |
| PPTX | `strategy-deck`、`animated-deck` |

执行 `python3 -B scripts/test_aster_templates.py` 可另用只读基线、Bun 和 Aster 已安装的 Studio、Office 依赖现场导出，按 ZIP 成员逐项对比。忽略导出时间及每次生成的段落和文本 ID。该检查还会用 SheetJS 生成 XLS 与 ODS，再由 KOffice 编辑、保存，最后由 SheetJS 读回。

文件验收对 DOCX 追加段落、XLSX 修改 A4、PPTX 追加文本框，检查无关部件与原有结构是否保留。不涵盖更新目录域、执行全部公式、应用校验规则和播放动画等操作。

## 本地旧版表格与 ODS

仅支持桌面本地单工作表中已有单元格的编辑。支持保存、撤销、重做和重开。协作房间、迁移工具与 SDK 的格式范围保持不变。复杂文件请保留原件。

- XLS 支持部分 BIFF8 文件。限单 FAT、单目录扇区、连续工作簿流的 v3 复合文档。NUMBER 支持有限浮点数，LABEL 只能按原编码等长替换基本多文种平面内的文字。含公式、共享字符串引用或不支持的记录时拒绝打开。
- ODS 支持常用命名空间前缀、显式行列和简单字符串或浮点单元格。压缩包与正文 XML 各限 8 MiB。写回时保留其他成员内容和单元格样式名。重复行、重复单元格、公式、富文本和受保护工作表等不支持的结构会被拒绝。输入暂不支持首尾空白、连续空格或换行。

## 本地文本文件

用 `target/bin/koffice --open 文件路径 --gui` 打开。以下能力限于桌面本地标签，迁移工具、SDK、协作房间和 CLI 原有格式范围保持不变。输入和编辑结果限 UTF-8、8 MiB、十万段落或字段，保留 UTF-8 BOM。超限、非法编码或不支持的结构会被拒绝。

- TXT 支持单行段内选区替换和追加段落，保留已有 LF 或 CRLF。
- HTML 和 HTM 支持带 html、body 和可选 head 的简单文档，正文使用小写 p 或 h1 到 h6，段内只含文本和 XML 实体。修改时转义新文本，保留段外字节。含嵌套样式、脚本或复杂布局时拒绝打开。编辑器不运行页面脚本。
- CSV 和 TSV 支持单元格编辑、空白区域扩展、引号、双写引号和带引号的跨行字段。单字段解码后限 2048 字节。所有值按文本打开，保留前导零，公式不会执行。导出给其他表格应用时，接收端可能自行解释公式。暂不支持区域填充和公式操作。

`python3 -B scripts/test_text_files.py` 复验跨标签编辑、撤销重做、保存后撤销、非法输入保护和重开。`just gate-aster-files` 另核对每个扩展名样本、模板与正式凭据。

## CLI 复验

[AI 与脚本调用指南](cli.md)介绍共享的 K + kcli 入口、机器可读命令和写入行为。

```sh
python3 -B scripts/aster_cli_contract.py --summary
just enterprise-cli
```

[静态索引](../scripts/aster_cli_contract.py)读取原版解析器、50 份 Rust 测试文件和 106 个测试函数，解析 4 张动态参数表。索引包含 54 个命令入口和 400 组命令与选项。[逐命令测试](../tests/test_cli_argument_parity.py)还核对 67 个别名、选项所在命令、是否带值及帮助入口。

53 个命令入口有部分独立样本，400 组命令与选项均已登记。余下的 `mcp` 入口不带此类选项，23 个工具通过独立的协议对照检查。原先缺少登记的 [81 组双端用例](aster-cli-options.md)包含参数拒绝、文件读回、监听重载和协作会话。主测试脚本在每端调用 425 次并核对 1,061 条断言，另有六组专项测试。登记样本只说明对应参数有可执行检查，选项组合、完整响应及跨平台行为仍需验收。协作监听依赖[冻结参考程序的构建方式](evidence/office/2026-12-27-aster-baseline/OUTCOME.md#协作监听的构建差异)。

可直接使用 `koffice skills get koffice-native --full` 读取[离线指南](cli.md#离线读取操作指南)。新增操作包括[按范围查找与替换](cli.md#按范围查找与替换)、[链接、批注和预览](cli.md#链接批注和预览)、[工作表对象](cli.md#工作表名称表格和条件格式)、[演示文稿表格](cli.md#演示文稿中的表格)及[变更回放](cli.md#导出和回放可验证的变更)。[协作说明](collaboration.md#cli-与-mcp-的-yjs-副本)列出状态向量、流式会话和单写者约束。

[XML 部件检查与导出](cli.md#查看或导出-xml-部件)支持读取解码后的 XML 文本、按原字节导出至新文件，并分别返回部件与源文件的 SHA-256。

[XLSX 范围、边框与合并](cli.md#xlsx-范围边框与合并)覆盖批量值和格式写入、合并冲突与精确取消合并。[XLSX 数据验证](cli.md#xlsx-数据验证)支持新增、查询、更新和删除七类规则。[验证记录](evidence/office/2026-12-26-xlsx-ranges/OUTCOME.md)区分双端样本、随机序列和当前构建的验证结果。

[XLSX 数字格式与填充色](cli.md#设置-xlsx-数字格式与填充色)支持内置格式、别名、自定义格式和纯色填充。[验证记录](evidence/office/2026-12-26-xlsx-cell-formats/OUTCOME.md)覆盖格式复用、清除填充、保留公式和共享样式。

[XLSX 单元格对齐](cli.md#设置-xlsx-单元格对齐)支持水平和垂直对齐、换行、旋转、缩进、缩小适配和阅读方向。[验证记录](evidence/office/2026-12-26-xlsx-alignment/OUTCOME.md)说明共享样式、公式缓存与文件内样式编号的核对方法。

[DOCX 文本片段格式](cli.md#编辑-docx-文本片段)支持粗体、斜体、下划线、两种删除线，以及[字体、字号、颜色、高亮、语言、上下标和大小写样式](evidence/office/2026-12-26-docx-fonts/OUTCOME.md)。可在一次 `set` 中同时修改文字与格式。[验证记录](evidence/office/2026-12-26-docx-run-format/OUTCOME.md)覆盖直接属性、文档内的原有格式和混排后的读回。

[DOCX 移动与复制](cli.md#调整-docx-正文顺序)支持正文段落、表格和同段文本片段。可用 `--before`、`--after` 或 `--index` 定位，`--to` 指定支持的父节点。[验证记录](evidence/office/2026-12-26-docx-arrange/OUTCOME.md)包含混排、格式保留和失败时的文件检查。

`sort --header true` 保留首行，省略或传 `false` 会参与全表排序。可按顺序指定多个键，例如 `sort book.xlsx /Sheet1/A1:B4 --key A --key B:desc --header true --case-sensitive false`。范围外的列留在原位，同值保序，空值排在最后。可用 `get book.xlsx /Sheet1/sort` 读取状态，用 `remove book.xlsx /Sheet1/sort` 清除状态，已排序的数据保持原顺序。

[排序验证记录](evidence/office/2026-12-26-spreadsheet-sort/OUTCOME.md)覆盖普通 XLSX 工作表。最多 64 个键，选区和表内已有单元格数各限 100,000，文本读取限 256 字节。默认仅对 ASCII 字母忽略大小写。工作簿含公式、表格部件或目标表含合并单元格、链接、绘图等复杂结构时会拒绝排序。

### 向已有工作表导入 CSV 和 TSV

`import book.xlsx /Sheet1 data.csv --start-cell B2 --header --output copy.xlsx` 从 B2 开始逐行写入，保留未提供的单元格。例如 `新值,` 会更新 B2 并清空 C2，只有 `新值` 则保留 C2。空输入不改变工作表。支持文件、标准输入、UTF-8 BOM、引号内换行及双引号转义。桌面直接编辑 CSV、TSV 使用独立的本地文件入口。

`--header` 为无值开关，会设置筛选范围并冻结到表头所在行。可用 `get copy.xlsx /Sheet1/freeze` 和 `get copy.xlsx /Sheet1/autofilter` 检查普通冻结窗格和无筛选条件的范围。导入会标记工作簿，在下次打开时重新计算。

[导入验证记录](evidence/office/2026-12-26-spreadsheet-import/OUTCOME.md)覆盖普通数字、布尔值和 YYYY-MM-DD 日期，包括 1900 和 1904 日期系统。输入最多 8 MiB，行数乘最大列数不超过 100,000，每个字段最多 32,767 个 UTF-16 代码单元。以等号开头的字段会[校验并写为公式](evidence/office/2026-12-26-kcli-formulas/OUTCOME.md)，可用 `recalculate` 生成缓存。[金额与日期时间](xlsx-delimited.md)支持部分美元金额、会计负数和 ISO 日期时间。其他货币、复杂格式和完整公式语法尚未对齐。包含计算链、覆盖共享公式、替换复杂筛选条件或无法保留目标日期样式时会拒绝写入。

## 后续交付顺序

- **前 90 天**继续完善合同和报表的原生选区、多人操作、审批差异与撤权，增加真实脱敏样本和 OA 集成验收。并行补齐原版 278 项的原生行为、文件保真、模板和自动化对照。
- **随后季度**按[WPS 功能清单](wps-coverage.md)扩展演示、PDF、Markdown、老格式编辑和保真保护。对不可保真的修改阻止覆盖并说明影响。完成 Windows x64、Linux x64 的 KGPUI 后端与原生宿主。
- **企业交付**将独立服务与 PostgreSQL、S3 兼容存储和 OIDC 接成同一部署，验证私有云、离线内网、跨版本混用、恢复和容量。人工编辑按权限提交，AI 写入经指定人员审批，受控发布整版复核，多级流程由宿主 OA 管理。按 1.x 兼容及首个 LTS 24 个月的目标安排支持，授权条款单独审查。
