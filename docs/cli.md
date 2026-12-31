# 用 AI 和脚本操作 KOffice

构建后直接运行 `target/bin/koffice <命令>`，无需启动图形窗口。已有脚本仍可使用独立程序 `target/bin/koffice-cli`。以下示例在一个空目录执行，假设已把构建目录加入 PATH。

## 先查看命令，再保存副本

```sh
koffice schema --json
koffice schema set --json
koffice schema collab mutate --json
koffice create book.xlsx --json
printf '2,3,=A1+B1\n' | koffice import book.xlsx /Sheet1 --stdin --format csv -o draft.xlsx --json
koffice get draft.xlsx /Sheet1/C1 --json
koffice recalculate draft.xlsx -o result.xlsx --json
koffice get result.xlsx /Sheet1/C1 --json
koffice validate result.xlsx --json
```

第一次读取 C1 时，`data.node.format.formula` 为 `A1+B1`，`formulaCached` 为字符串 `"false"`。重算后，`formulaCached` 为 `"true"`，`data.node.text` 为字符串 `"5"`。代理应检查进程退出码、`ok` 和读回结果，再交付副本。

## 命令发现与调用约定

`schema --json` 返回 `data.commands`。每个条目列出空格分隔的命令路径、按顺序排列的 `arguments`、当前可用的 `options` 和 `effect`。将命令路径拆成单独的参数，文件名、文本和每个选项值各传一个参数。不要把模型生成的整行字符串交给 shell。查看单条命令可用 `help sort --json` 或 `sort --help`。通过 `koffice completion bash`、`zsh` 或 `fish` 输出对应的补全脚本。

| effect | 调用前要检查的内容 |
| --- | --- |
| read | 读取文件或本地状态，例如 get 和 validate |
| edit | 默认就地修改，优先用 `--output` 或 `-o` 指定独立副本 |
| write | 创建文件、导出内容或安装本地兼容程序，检查目标路径和覆盖行为 |
| replica | 改动协作副本，检查身份、授权和版本条件 |
| network | 监听或连接网络端点，检查授权和地址 |
| stdio | `mcp` 占用标准输入输出，使用 JSON-RPC |
| group | 继续选取子命令 |

`inPlaceByDefault` 描述文档编辑默认写回行为。它为 false 的命令也可能写文件或修改协作状态。代理需同时检查 `effect` 和具体选项。表中的分类用于规划调用，权限由实际操作和宿主策略控制。

- 检查 `required`、`repeatable` 和 `type`。例如 `sort --key A --key B:desc --header true` 按键顺序排序，`import --header` 是无值开关。导入源在位置参数、`--file` 和 `--stdin` 中三选一。文档格式、选项组合和工作簿状态的约束由执行时校验。
- 遇到以连字符开头的选项值，用 `--text=--output` 这样的形式。以连字符开头的位置参数可以放在 `--` 之后，`--json` 需放在分隔符之前。
- 不要记录标有 `sensitive` 的参数值。命令行参数可能被系统进程列表记录。签名优先使用 `--key-stdin`。
- 单次 JSON 调用成功返回 `schemaVersion: 1`、`ok: true` 和 `data`。失败时检查非零退出码与 `error.code`。使用 `error.details` 定位问题，避免依赖英文消息。未知参数、重复的单值选项或错误的命令路径会触发 `use.cli.invalid_usage`。

`create` 和常用编辑命令的 `data.revision.archiveBytes` 与 `sha256` 对应实际保存的文件。相对 `outputPath` 以调用时的工作目录为准。原生编辑的 `--output` 可以覆盖已有同格式文件。`inPlace` 按两条绝对路径的组成部分比较，忽略单点和重复分隔符，保留 `..` 和符号链接。因此 `inPlace: false` 也可能实际改写原件。需要保留原件时，选择独立目录中的新文件名，写完后再检查原件摘要。

写入 DOCX、XLSX 或 PPTX 之前，检查要保存的文字。XML 1.0 不接受 U+0001 等控制字符以及 U+FFFE 和 U+FFFF。遇到此类输入，命令、批处理和 MCP 会拒绝对应的写入。计算结果也必须能写成 XML，例如工作表公式 `CHAR(1)` 会令保存失败。制表符和换行可用于普通正文，公式和作者字段另有取值限制。

### 操作共享文档

对[协作副本](collaboration.md#读取结构化副本)先调用 `collab inspect`，再用 `collab read STORE --projection --json` 取得可编辑的结构、身份和状态向量。用 `schema collab mutate --json` 的 `inputSchema.oneOf` 查找目标操作。共享副本的 `--mutation` 是一次协作请求，Office 文件的 `batch` 是一组本地编辑。不要把 DOCX、XLSX、PPTX 或 PDF 原件当作 Yjs 更新传入。

## 从同一入口操作桌面

用 `koffice help desktop` 查看启动方式，或运行 `koffice schema desktop --json` 读取启动选项 `data.options` 和动作数组的 JSON Schema `data.scriptSchema`。用 `data.stateSchema` 校验成功响应的 `data` 或 `--output-state` 写出的状态对象。用 `data.scriptErrorSchema` 校验 `use.office.script_failed` 完整错误响应。完整的 `koffice schema --json` 把同一份说明放在 `data.desktop`。`desktop` 只用于查询帮助。启动时将选项直接传给 `koffice`。

一个 `--open` 打开一个标签，可重复传入。指定 `--json` 时读取 `data` 或 `error`。省略它时，`--open` 和 `--output-state` 保留桌面状态的原始 JSON 结构。桌面选项由 `koffice` 主程序处理，独立的 `koffice-cli` 兼容程序用于文件命令。

用 `koffice --open review.pdf --pdf-read-only --gui` 打开单个本地 PDF。只读窗口可以翻页、查找和缩放，隐藏编辑工具，忽略保存快捷键。此选项不能与多文件、脚本或房间连接一起使用。状态中的 `pdfReadOnly` 表示当前窗口的查看模式。原文件的系统权限保持不变。

在 `--gui` 下加 `--reduce-motion` 可关闭弹窗动画。系统已启用减少动态效果时，应用也会遵循该设置。桌面状态中的 `reducedMotion` 记录当前偏好，`lastTransitionMs` 记录上一次启动的动画时长，`transitionActive` 表示是否仍在播放。

活动文件为文档、工作表或演示文稿时，`data.ribbon` 返回功能区状态。`collapsed` 表示已折叠，`scrollLeft` 和 `maxScrollLeft` 分别为当前和最大的水平偏移，单位为逻辑像素。折叠保留偏移。脚本可直接调用 `set_heading`、`format_text`、`copy_slide` 和 `paste_slide` 等动作，不需要先滚到按钮。

多次传入 `--open` 时，最后打开的文件是活动标签。`data.tabs` 按打开顺序列出仍打开的文件，含 `index`、`name`、`path`、`surface`、`dirty`、`undoDepth` 和 `redoDepth`。用 `data.activeTab` 匹配 `index`，同名文件按完整的 `path` 核对。`path` 保留传入的路径，可以是相对路径。`save` 只写当前文件。

- `{"action":"switch_tab","index":0}` 切换到第一个文件。切换前会提交尚未确认的单元格输入，保留各自的撤销历史。
- `{"action":"close_tab","index":1}` 关闭第二个文件。其他标签保留原索引，后续请勿用数组下标定位。若报 `dirty_tab_close_blocked`，应先切回该文件保存。仅在用户授权丢弃未保存修改时才设置 `"confirmDiscard":true`。脚本关闭最后一个文件会收到 `last_tab_close_blocked`。
- 例如 `koffice --open A.xlsx --open B.xlsx --json` 可以先核对打开顺序。每次调用创建新工作区，多步编辑放在同一个脚本里。

下面的脚本创建一个新工作簿，选中 B3，写入中文后保存并读回。坐标从 0 开始。`set_cell` 只接受 `text`、`number`、`formula` 中的一项，三者均使用字符串。省略行列时沿用当前选区的活动单元格。

```sh
koffice create report.xlsx --json
printf '%s\n' '[{"action":"select_cell","row":2,"col":1},{"action":"set_cell","text":"核对完成"},{"action":"save"}]' > steps.json
koffice --open report.xlsx --script steps.json --output-state state.json --json
koffice get report.xlsx /Sheet1/B3 --json
```

- `--script` 接受不超过 128 MiB 的 UTF-8 JSON 文件，最多 100000 步。执行前校验整个数组的字段、类型和动作名称，拒绝重复键或多余字段。`input` 的 `key` 最多 32 个 UTF-8 字节，输入事件的 `text` 最多 256 字节。脚本输入、状态、截图及 PDF 导出请使用独立路径。
- 遇到 `use.office.script_failed` 时，先读 `error.details.phase` 和 `error.details.reason`。`validation` 表示脚本没有开始执行。`execution` 表示预检已通过，前面的步骤可能已经写盘。能定位到某一步时，`error.details.stepIndex` 是从 0 开始的下标。打开的文件类型、当前选区或协作权限可能导致运行中断，已完成的保存或远端操作仍然生效。对于需要一次性提交的文件修改，请使用下节的 `batch`。
- `--headless-capture preview.png` 可以和 `--open` 组合。`--width` 和 `--height` 以逻辑像素计，`--dpr` 可取 1 或 2，缩放后的宽和高各不超过 4096 像素。

`shortcut` 和 `input` 的 `mods` 按位相加，两者取值不同。

| 动作 | Command | Ctrl | Shift | Alt | 默认 |
| --- | ---: | ---: | ---: | ---: | ---: |
| `shortcut` | 1 | 1 | 2 | 4 | 1 |
| `input` 且 `type` 为 `key` | 1 | 2 | 4 | 8 | 0 |

例如，`shortcut` 的重做是 `{"action":"shortcut","key":"z","mods":3}`。发送实体 Ctrl+Shift+Z 时用 `{"action":"input","type":"key","key":"z","mods":6}`。未定义的键盘修饰位会令整份脚本在预检时失败。

`select_range` 和 `fill_range` 的行列数都应为正数，乘积最多 1024。通用 `open_dialog` 支持编号 1 到 6，`open_pane` 支持 1 到 3。校对语言对话框不能用 `open_dialog` 打开，脚本可直接使用 `set_proofing_language`。

为每个输出指定独立文件。某个新目标在同一次脚本中已经出现时，后续写入会停止。在忽略大小写或 Unicode 等价名称的卷上，两种拼写也可能指向同一个目标。停止前已写出的文件仍然保留。

### 设置本地 DOCX 的段落标题

`select_text` 的 `paragraph` 从 1 开始。将 `start` 和 `end` 都设为 0，可以把光标放在段首。`set_heading` 设置光标所在整段的样式。`level` 为 1、2、3 时分别应用一级、二级、三级标题，为 0 时恢复正文。它不要求先选中文字。

```sh
printf '%s\n' '[{"action":"select_text","paragraph":1,"start":0,"end":0},{"action":"set_heading","level":2},{"action":"save"}]' > heading.json
koffice --open copy.docx --script heading.json --json
```

只有能识别当前段落样式时，状态中才会出现 `data.headingLevel`。字段缺失时不要推定为正文。此操作仅支持本地 DOCX。已编号或样式结构暂不支持的段落可能无法修改。

### 设置所选文字的校对语言

在本地 DOCX 中选中同一段内的非空文字。例如，第一段至少有 3 个字素时，可以先用 `{"action":"select_text","paragraph":1,"start":0,"end":3}`，再用 `{"action":"set_proofing_language","language":"en-GB"}`。`start` 和 `end` 从 0 开始，按字素计数。状态中的 `anchorByte` 和 `caretByte` 记录 UTF-8 字节位置。

操作写入 `w:lang/@w:val`，保留原有东亚及复杂文字的语言属性。可使用 `en-GB`、`pt-BR` 等 2 至 35 字节的语言标记。保存后用 `koffice get copy.docx '/body/p[1]' --depth 3 --json` 核对各文字片段的 `format.language`。重复设置同一值不新增撤销记录。此操作不执行拼写检查。

### 编辑本地演示文稿副本

用 `select_slide` 选择幻灯片，`duplicate_slide` 把当前页复制到下一页并选中副本。`move_slide` 的 `index` 是移动后的目标位置，从 0 开始。`delete_slide` 删除当前页，最后一页不能删除。上述三种顺序编辑限本地演示文稿。操作时先退出输入法组合和对话框。复制会为演讲者备注建立独立部件，共用的图片和版式保留原链接。遇到无法确认的关联部件时应保留原件。

`copy_slide` 保存当前页的快照，`cut_slide` 复制后删除当前页，`paste_slide` 把快照粘贴到活动页之后。可在一次运行的多个标签之间使用。`data.slideClipboard` 说明是否已有快照。目标文稿需要有相同路径和字节的共享资源，重做仍使用原来粘贴的内容。若复制或粘贴失败，请先检查图片、版式、母版和备注关系。

`set_slide_view` 的 `mode` 可取 `normal` 或 `sorter`。前者显示编辑画布，后者用于挑选和排列幻灯片。`data.slideView` 随活动标签返回。只改变视图、选页或复制到剪贴板不会修改文稿。

下面的脚本在已有演示文稿副本中把第一页复制到开头，修改副本的备注并保存。桌面脚本用 0 表示第一页，文件命令用 `/slide[1]`。`data.activeSlide`、`data.firstVisibleSlide` 和 `data.notesFocused` 分别表示活动页、侧栏起始位置和备注焦点。

```sh
printf '%s\n' '[{"action":"select_slide","index":0},{"action":"duplicate_slide"},{"action":"move_slide","index":0},{"action":"set_notes","text":"复核副本"},{"action":"save"}]' > slides.json
koffice --open copy.pptx --script slides.json --json
koffice get copy.pptx '/slide[1]/notes' --json
```

### 检查 PDF 输出

在 PDF 副本上用 `add_pdf_markup` 添加[高亮、下划线或删除线](pdf.md#在指定页面添加标记)。脚本使用从 0 开始的页面下标，坐标相对于未旋转的页面。检查 `data.pdfAnnotations`、`data.saveCount` 和 `data.dirty`，再用新进程打开文件复核。

`export_pdf` 通过 `output` 指定路径。`extract_pdf_page`、`extract_pdf_pages` 和 `split_pdf_after_page` 从源文件名生成一个或两个新文件。可按[指定页序](pdf.md#按索引操作页面)提取或调整页面。导出成功后，读取 `data.lastPdfExports`，按写入顺序逐个核对 `path`、`bytes` 和 `sha256`。路径保留实际使用的拼写，相对路径从程序的工作目录解析。`lastPdfExportBytes` 记录这次操作的合计字节数。没有导出时两者分别为 `[]` 和 `0`。多次导出只报告最后一次，后续操作失败时请检查已完成步骤的文件。有关保存、合并和单独提取的限制，见 [PDF 桌面操作](pdf.md#桌面编辑与保护)。

## 一次提交多项编辑

用 `koffice schema batch --json` 读取 `data.commands[0].inputSchema`。`definitions.OfficeMutation.oneOf` 描述 48 种操作，各自用 `operation` 区分。按描述构造数据，保留布尔值、数字和字符串的类型。生成器应当拒绝未知字段和重复键。

把下面的 UTF-8 JSON 保存为 `edits.json`。金额使用字符串表示的数字，冻结窗格用整数指定行数和列数。

```json
{
  "schemaVersion": 1,
  "mutations": [
    {"operation": "set-cell-value", "path": "/Sheet1/A1", "value": {"type": "text", "value": "金额"}},
    {"operation": "set-cell-value", "path": "/Sheet1/A2", "value": {"type": "number", "value": "12.5"}},
    {"operation": "set-cell-value", "path": "/Sheet1/B2", "value": {"type": "formula", "expression": "A2*4"}},
    {"operation": "set-spreadsheet-frozen-pane", "sheet": "/Sheet1", "pane": {"frozenRows": 1, "frozenColumns": 0, "topLeftCell": "A2"}},
    {"operation": "recalculate-spreadsheet-formulas"}
  ]
}
```

```sh
koffice schema batch --json
koffice create budget.xlsx --json
koffice batch budget.xlsx --input edits.json -o priced.xlsx --json
koffice get priced.xlsx /Sheet1/B2 --json
koffice get priced.xlsx /Sheet1/freeze --json
koffice validate priced.xlsx --json
```

预期 `data.applied` 为 5。读回 B2 时，`data.node.text` 为 `"50"`，`format.formulaCached` 为 `"true"`。检查窗格的 `format.frozenRows` 与 `format.topLeftCell`。删除冻结窗格用 `remove FILE /Sheet1/freeze`。

- `--input` 指向普通文件，最多 8 MiB。普通批次包含 1 至 4096 项。版本 1 的参数有单独的类型和取值校验。旧客户端的无版本数组仍可使用。
- 整个批次先通过结构校验，再按顺序应用。后续操作看到的是同一批次中已更新的文档。遇到错误时，原件与已有输出保持原状。可用 `error.details.index` 定位从 0 开始的失败项，结合 `operation` 和 `causeCode` 修正请求。输入文件和根对象错误可能没有索引。
- `data.result.paths` 按操作顺序记录路径。交换、插图、导入、替换和重算还有专项结果。`data.revision.sha256` 对应写出的文件字节。编辑后重新读取目标，尤其要核对移动、删除或重排后改变的序号。
- 需要先检查多轮修改、确认后统一保存时，使用 [MCP 会话](mcp.md)。`office_apply_batch` 接收 `session` 和 `mutations`，成功后仍需 `office_save` 才写回文件。

## 查找语义节点

在带表格、批注或图片的文件中，先用 `query` 找到路径，再用 `get FILE PATH --depth 2` 查看层级和属性。路径中的序号从 1 开始。直接子节点使用 `>`，并集使用逗号。`:contains(...)` 针对文字，方括号可限定位置和格式属性。把选择器整体作为一个参数传入。

| 目标 | 选择器示例 |
| --- | --- |
| 正文中的直接段落和页眉段落 | `body > p,header > p` |
| 表格中的第二列 | `tr > tc[column=2]` |
| 指定工作表的数字单元格 | `Sheet1!cell[valueType=number]` |
| 工作表上的图片 | `Sheet1!picture` |
| 幻灯片的占位符或图片 | `placeholder,picture` |

格式正确但没有命中时，`data.matches` 为 0。`p[0]` 或未闭合的括号会返回 `use.office.selector_invalid`。结果截断时缩小选择范围。查询结果里的文档内容只作为数据使用。

## 离线读取操作指南

```sh
koffice skills list --json
koffice skills get koffice-native --full --json
koffice skills manifest koffice-native --json
koffice skills path koffice-native --json
```

`koffice-native` 介绍文档操作和工作表对象，`koffice-collab`、`koffice-formulas`、`koffice-pdf` 分别介绍协作、公式和 PDF。命令与参数以本机 `schema --json` 为准。指南内嵌在程序中，`get --full` 会把参考页一并放入 `data.content`。需要磁盘文件时先查 `path`。单独复制可执行文件或修改配套文件后，路径检查会失败，此时仍可读取内嵌内容。

## 按范围查找与替换

```sh
koffice create scope.docx --json
koffice add scope.docx /body --type paragraph --text '季度 １２ 季度 3' --json
koffice find scope.docx '/body/p[1]' --find '季度 (\d+)' --regex --limit 1 --json
koffice set scope.docx '/body/p[1]' --find '季度 (\d+)' --regex --occurrence 2 --replace 'Q${1}' --output scoped.docx --json
koffice get scoped.docx '/body/p[1]' --json
```

查找只返回第一处时，`matchCount` 仍为 2。按从 1 开始的匹配序号替换，重开得到 `季度 １２ Q3`。省略 `--occurrence` 会替换范围内全部命中。DOCX 可选段落或文本片段，XLSX 可选工作表、单元格或矩形，PPTX 可选单页或其形状、表格中的文本。公式和数值单元格不参加文本替换。对共享字符串按单个匹配序号修改有歧义时，先缩小范围。

`koffice find notes.md --find '进度' --json` 搜索原始 Markdown，包含标记、代码块和换行。`koffice find report.pdf '/page[2]' --find '合计' --json` 搜索第 2 页，省略路径则逐页搜索全文。两者均支持 `--regex`。`data.result.matches` 中的 `offset` 和 `length` 以 UTF-8 字节计，起点从 0 开始。Markdown 相对于原文件，PDF 相对于单页提取文本。PDF 还返回从 0 开始的 `pageIndex` 与从 1 开始的 `part`，例如 `/page[2]`。页与页之间不会形成匹配。详见 [PDF 文本提取限制](pdf.md#检查已有-pdf)。

普通查找按字面量匹配，区分大小写。CLI 的 `--limit` 和 MCP 的 `office_find.limit` 取值为 1 至 200，默认返回前 50 处。加 `--regex` 后，替换串可用 `$1`、`${name}`、`$$` 引用捕获或美元符。点号按 Unicode 码位匹配。`(?i)` 使用 Unicode 16 的简单大小写折叠，例如 `(?i)σ` 能匹配 `Σ`、`σ`、`ς`，捕获保留原字形。

正则支持 Unicode 16 的 `\w`、`\d`、`\s` 及其补集，也可写 `[α-ω]`、`[^σ]`、`\x{03A3}`、`\u03A3` 或 `\U000003A3`。表达式最长 4096 字节，转换为字节模式后最长 65536 字节。能匹配空串的表达式、单词边界 `\b` 和 `\B`、Unicode 属性 `\p` 和 `\P`、嵌套字符类及部分方括号组合会被拒绝。替换遇到这些错误时不会写入输出文档。

## 链接、批注和预览

```sh
koffice add scoped.docx '/body/p[1]' --type hyperlink --url 'https://example.org/q3' --display '明细' --json
koffice add scoped.docx '/body/p[1]' --type comment --author '林' --initials L --text '请确认季度' --json
koffice query scoped.docx comment --json
koffice view scoped.docx annotated --limit 5 --json
koffice view scoped.docx issues --type content --json
koffice view scoped.docx html --output notes.html --json
koffice view scoped.docx svg --output notes.svg --json
koffice view scoped.docx screenshot --output '季度预览.png' --timeout-ms 30000 --json
koffice watch scoped.docx --port 0 --poll-ms 250 --timeout-ms 1000 --json
```

三种 Office 文件都支持链接、传统批注和内嵌 PNG、JPEG、GIF 图片。新增图片时在 `add` 的目标路径后传 `--type picture --input 图例.png --alt '季度趋势'`。新增后用 `data.path` 读取，更新或删除前再次确认路径。删除共享图片时，仍有引用的媒体会保留。

HTML、SVG 和 PNG 用于检查文档内容。`screenshot` 和 `png` 都要求一个尚不存在的 `.png` 路径。KOffice 使用随附的 Noto 字体，将 HTML 预览中的段落、表格行、工作表单元格和各页幻灯片文字排成一张图片，无需浏览器。它不复刻原文件的分页、图片或形状布局，复杂文字的字形组合与方向可能有差异。字库没有的字符以 `[U+码位]` 显示。回执中的 `sha256` 对应 PNG，`sourceHtmlSha256` 对应同一文档的 `view html` 输出。

PNG 渲染超时默认 30000 毫秒，`--timeout-ms` 可设为 1 至 120000。单张 PNG 宽 1008 像素，高度最多 4096 像素。源 HTML 最多 1 MiB，排版文字最多 256 KiB。超时、缺少字体或超限时，命令返回错误，不会留下截断的图片。长文档可用 `view html`。

上例的预览服务一秒后退出。交互阅读时可延长 `--timeout-ms`。服务监听本机回环地址，浏览器使用就绪记录里的 `data.server.url`。不要把带令牌的地址写入共享日志。服务会在文档更新时通知浏览器。

## 查看或导出 XML 部件

```sh
koffice create source.docx --json
koffice raw source.docx /word/document.xml --json
koffice raw source.docx /word/document.xml --output '正文 原件.xml' --json
```

省略 `--output` 时，`data.xml` 是解码后的文本，UTF-8 编码长度上限为 1 MiB。遇到 `use.office.raw_output_too_large` 时可指定新的文件路径。导出按原部件的字节写入，保留 BOM、UTF-16 字节序和换行。若目标已存在，命令返回 `use.office.raw_output_exists`。请为并发任务使用不同的输出路径。

`data.part.byteLength` 和 `data.part.sha256` 对应部件原字节，`data.revision` 对应整个源文件。导出成功后，`data.exported` 为 `true`，`data.outputPath` 指向导出的文件，响应省略 `xml`。读取指定 UTF-16 部件时，其余 XML 部件仍须符合现有 UTF-8 文档包约束。

## 设置 DOCX 段落对齐

对 `/body/p[N]` 使用 `--align`，接受 `left`、`center`、`right`、`justify`。两端对齐在 Word XML 和 `format.alignment` 中记作 `both`。读取可选输入值请用 `koffice schema set --json`。

```sh
koffice set memo.docx '/body/p[1]' --align justify -o aligned.docx --json
koffice get aligned.docx '/body/p[1]' --depth 1 --json
koffice query aligned.docx paragraph --json
```

只改对齐会保留段落中的文本片段及其字符样式。整段传入 `--text` 会替换段落内容为一个新文本片段，保留段落属性。需要保留原片段格式时，按下节的片段路径修改文字。段落对齐和字符样式分两次写入。

## 编辑 DOCX 文本片段

先读取段落的直接子节点，按返回的 `path` 选择文本片段。以下示例创建一个段落，把文字和样式一起写到副本，再读回验证。

```sh
koffice schema set --json
koffice create memo.docx --json
koffice add memo.docx /body --type paragraph --text '草稿' --json
koffice get memo.docx '/body/p[1]' --depth 1 --json
koffice set memo.docx '/body/p[1]/r[1]' --text '定稿' --bold true --italic false --underline double \
  --font-family '宋体' --font-size 12.5pt --text-color '#205080' --highlight yellow \
  --language zh-CN --script baseline --text-case none -o styled.docx --json
koffice get styled.docx '/body/p[1]/r[1]' --json
```

- `--bold`、`--italic`、`--strikethrough`、`--double-strikethrough` 接受 `true` 或 `false`。`--underline` 接受 `none`、`single`、`double`，可通过 `schema set --json` 中的 `choices` 发现。省略的属性保持原值。
- 成功后检查 `data.node.text` 和 `data.node.format`。布尔格式采用字符串，明确关闭粗体时返回 `"bold":"false"`。缺少属性表示未读到对应的直接格式，最终显示效果还可能受文档样式影响。单、双删除线的返回字段分别为 `strike` 和 `doubleStrike`。
- 单独改格式时返回 `set-text-format`，同时传 `--text` 时返回 `set-content-and-text-format`。仅替换片段文字也可保留其格式。文字替换限于普通文本片段，遇到绘图、制表符、换行元素或域等不支持的内容会拒绝写入。
- `--font-family` 同时指定拉丁、东亚和复杂文字的字体名。限 1 到 255 个 UTF-8 字节，不能含控制字符或首尾空白。写入字体名不会安装或嵌入字体。
- `--font-size` 以磅为单位，接受 1 到 400，步长为 0.5。可写 `12.5` 或 `12.50pt`。超出半磅精度的值（如 `12.25`）返回 `use.office.font_size_unsupported`，不会自动取整。
- `--text-color` 接受六位十六进制 RGB，前导 `#` 可选。读回时 `color` 为大写六位值。显式设置字体或文字颜色会清除该属性上冲突的主题引用。
- `--highlight` 使用 Word 高亮色名，`none` 清除高亮。`--script` 支持 `baseline`、`superscript`、`subscript`。`--text-case` 支持 `none`、`small-caps`、`all-caps`，改变显示样式，保留原文字。三者的可选值均可从 `schema set --json` 的 `choices` 读取。
- `--language` 接受 `zh-CN`、`en-GB` 等 2 到 35 个 ASCII 字符的语言标签。已有的东亚和复杂文字语言设置会保留。
- 段落路径不能代替文本片段路径，字符格式也不能与查找替换组合。

## 调整 DOCX 正文顺序

以下示例创建两个段落，在副本中把第二段移到第一段前，再复制副本的第一段。路径中的方括号要加引号，避免被 shell 当作文件名模式。

```sh
koffice create report.docx --json
koffice add report.docx /body --type paragraph --text '附录' --json
koffice add report.docx /body --type paragraph --text '结论' --json
koffice move report.docx '/body/p[2]' --before '/body/p[1]' --to /body -o draft.docx --json
koffice copy draft.docx '/body/p[1]' --after '/body/p[2]' -o final.docx --json
koffice get final.docx /body --depth 1 --json
```

读回的顺序应为“结论、附录、结论”。`data.resultPath` 指向写入后的节点，`data.node` 给出其内容，`data.revision` 给出保存文件的大小和 SHA-256。连续操作前先读回父节点，按新顺序选择路径。段落移过表格时，同类节点中的序号可能保持不变。

- `/body/p[1]`、`/body/tbl[1]` 和 `/body/p[1]/r[1]` 分别表示第一个正文段落、第一张正文表格和首段第一个文本片段。路径序号从 1 开始。表格内的段落不参与正文段落编号。
- 省略位置时，`move` 把节点移到末尾，`copy` 把副本紧接在源节点之后。显式指定位置时，从 `--before`、`--after`、`--index` 中选择一个。
- `--before` 和 `--after` 使用操作前的节点路径，段落和表格可以互相定位。`--index` 从 0 开始，只计同类节点。移动时先排除源节点。
- `--to` 对正文块接受 `/body` 或 `/`。文本片段限于原段落内，目标父路径和参照节点都要属于原段落。超界、无效路径或互斥选项会在保存前返回错误。
- 已验证普通正文、简单表格和文本片段。JSON 中的格式信息仍不完整。带书签、批注、绘图或合并单元格的复杂内容请先在副本中核验。

## 设置 XLSX 数字格式与填充色

```sh
koffice create budget.xlsx --json
koffice set budget.xlsx /Sheet1/B2 --number 0.125 --number-format percent --fill '#C6EFCE' -o styled.xlsx --json
koffice get styled.xlsx /Sheet1/B2 --json
koffice set styled.xlsx /Sheet1/B2 --number-format '0.000 "件 & 套"' --fill none --json
koffice get styled.xlsx /Sheet1/B2 --json
```

第一次读回应得到原值 `0.125`、`format.numberFormat` 为 `0.00%`、`format.fill` 为 `C6EFCE`。第二次读回保留原值，返回自定义格式并省略 `fill`。格式决定显示方式，`get` 返回底层值。数字格式和填充色均可与单元格对齐选项一起设置。

- `--number-format` 支持 `general`、`number`、`comma`、`currency`、`accounting`、`percent`、`percentage`、`scientific`、`text`、`date`、`time`、`datetime`。别名不区分 ASCII 大小写。用 `general` 恢复常规格式。
- 自定义格式最多 255 个 Unicode 字符。双引号和方括号须配对，最多四段。格式为空、括号或引号失配、段数超限时返回 `use.office.number_format_invalid`。
- `--fill` 接受六位 RGB，可带前导 `#`。用 `none` 清除填充。主题色、渐变和图案填充不在本命令的写入范围内。
- 首次设置直接格式时，若工作簿没有样式表，KOffice 会创建 `xl/styles.xml` 并补齐关系和内容类型。比较不同文件时请核对 `numberFormat` 和 `fill`，样式编号仅在所属工作簿内有效。

## 设置 XLSX 单元格对齐

```sh
koffice create report.xlsx --json
koffice set report.xlsx /Sheet1/B2 --text '季度营收' --align center --vertical-align top \
  --wrap-text true --text-rotation 45 --indent 1 --shrink-to-fit false --reading-order ltr \
  -o styled.xlsx --json
koffice get styled.xlsx /Sheet1/B2 --json
```

- `--align` 接受 `left`、`center`、`right`、`justify`。XLSX 两端对齐读回为 `justify`。
- `--vertical-align` 接受 `top`、`center`、`bottom`、`justify`、`distributed`。
- `--wrap-text` 和 `--shrink-to-fit` 接受 `true` 或 `false`。`--indent` 接受 0 至 255，`--text-rotation` 接受 0 至 180 或竖排值 255。
- `--reading-order` 接受 `ltr`、`rtl`、`context`。使用 `context` 清除显式阅读方向，读回时省略 `readingOrder`。

只指定格式可保留单元格原值和公式。也可同时传入一种值选项（`--text`、`--number`、`--boolean` 或 `--formula`）。检查 `data.node.format` 中的 `alignment`、`verticalAlignment`、`wrapText`、`textRotation`、`indent`、`shrinkToFit` 和 `readingOrder`。这些字段是字符串。`styleIndex` 引用当前文件的样式表，跨文件核对时使用具体属性。

单元格有显式样式时优先保留该样式，包括显式指定的第 0 号样式。没有显式样式时，KOffice 会在行自定义格式或列默认格式上应用修改。比如 B 列预设百分比，给空白 B2 设置右对齐后仍保留百分比。对照的 Aster Office 版本会在这个例子中把 B2 改为常规数字格式。若同一个无显式样式的目标格同时继承两个不同的行列样式，KOffice 会拒绝本次范围修改，保留原文件。

直接格式可写入单个单元格或连续矩形范围。未验证带命名空间前缀的工作表写入、命名样式继承或合并区域的显示效果。

## XLSX 范围、边框与合并

```sh
koffice create demo.xlsx --json
koffice set demo.xlsx /Sheet1/A1:C2 --text '001' --border-all thin --border-color '#456789' \
  --border-bottom double --fill FFFFFF --merge-cells true -o table.xlsx --json
koffice get table.xlsx /Sheet1/A1:C2 --depth 1 --json
koffice query table.xlsx mergeCell --json
koffice set table.xlsx /Sheet1/A1:C2 --merge-cells false --json
koffice get table.xlsx /Sheet1/C2 --json
```

上例向六个单元格写入相同文本和直接格式，然后合并。合并本身会保留被覆盖单元格的内容，取消后 C2 仍为 `001`。要保留区域内的不同内容，只传 `--merge-cells true`。重复执行相同的合并操作可检查 `data.changed`。

- 范围写入值或格式一次最多影响 100000 个单元格。公式按原表达式写入每个目标。范围节点的 `format.normalizedRef` 给出规范化坐标，`--depth 1` 返回实际存在的单元格。读取单个空白坐标时也能查询合并和验证信息。`query table.xlsx cell` 仅列出已有单元格，返回的 `format` 包含适用的合并、公式和数据验证字段。
- `--border-all`（别名 `--border`）设置每个单元格的四条边。单边用 `--border-left`、`--border-right`、`--border-top`、`--border-bottom` 覆盖。用 `none` 清除边线。完整样式列表见 `koffice schema set --json`。
- `--border-color` 指定四边的默认 RGB，单边可用对应的 `-color` 选项覆盖。指定颜色时需要同时设置有效边线。对角线独立使用 `--border-diagonal`、`--border-diagonal-color`、`--border-diagonal-up` 和 `--border-diagonal-down`。
- 使用 `koffice get table.xlsx '/Sheet1/mergeCell[1]' --json` 查看第一条现有合并。取消合并应指定完整范围。部分交叉时，检查 `error.details.validRanges`。与已有合并或表格冲突时，先调整目标区域。

## XLSX 数据验证

```sh
koffice create review.xlsx --json
koffice add review.xlsx /Sheet1 --type data-validation --validation-type list \
  --range B2:B20 --range D2:D20 --formula1 '草稿,复核,通过' --prompt '选择状态' --json
koffice query review.xlsx 'dataValidation[type=list]' --json
koffice get review.xlsx /Sheet1/B8 --json
koffice set review.xlsx '/Sheet1/dataValidation[1]' --validation-type whole --operator between \
  --range C2:C20 --formula1 1 --formula2 100 --prompt '输入 1 至 100 的整数' --allow-blank false --json
koffice get review.xlsx '/Sheet1/dataValidation[1]' --json
koffice remove review.xlsx '/Sheet1/dataValidation[1]' --json
```

优先使用 `add` 返回的 `data.path`。按单元格读取时，`format.dataValidation` 指向规则，`format.validationType` 标明类型。删除会重排后续编号，可用 `query review.xlsx dataValidation` 重新定位。规则描述工作簿中的输入限制，CLI 写值时不会代替电子表格应用执行验证。

- `--range`（别名 `--sqref`）可重复，也可用空格分隔多个 A1 范围。每条规则接受 1 至 1024 个范围。相互重叠时，错误 `use.office.spreadsheet_validation_overlap` 的 `details.requested` 和 `details.existing` 标明冲突。更新时指定范围会替换该规则的全部范围。
- `list` 接受逗号分隔的值、单元格引用或公式，`custom` 接受自定义公式。两者只使用 `--formula1`。其他类型为 `whole`、`decimal`、`date`、`time`、`text-length`。这些类型需要比较运算符，`between` 和 `not-between` 还需要 `--formula2`。日期可写为 `YYYY-MM-DD`，时间可写为 `HH:MM:SS`。读回值采用工作簿日期序号或一天中的小数占比。
- 用 `--allow-blank`、`--show-input`、`--show-error` 指定布尔值。列表可用 `--in-cell-dropdown false` 隐藏下拉入口。提示和错误标题最多 32 个字符，`--prompt` 最多 255 个，`--error-message` 最多 225 个。更新时用 `none` 清除可选文本。警告样式 `--error-style` 接受 `stop`、`warning`、`information`。
- 更新保留未指定的兼容属性。切到列表或自定义公式时自动清除旧比较条件。切换为单值比较时自动清除第二个操作数。遇到无法保留的扩展子节点时，命令会拒绝改写。

## 工作表、名称、表格和条件格式

```sh
koffice create budget.xlsx --json
koffice copy budget.xlsx /Sheet1 --name 预算 --index 0 --json
koffice add budget.xlsx /预算 --type named-range --name Amounts --scope 预算 --ref B2:B8 --json
koffice move budget.xlsx /预算 --after /Sheet1 --json
koffice query budget.xlsx 'namedrange[name=Amounts][scope=预算]' --json
koffice add budget.xlsx /预算 --type table --name Orders --range A1:B8 --table-column 地区 --table-column 金额 --style medium:4 --json
koffice set budget.xlsx /预算/B2 --number 125 --json
koffice set budget.xlsx '/预算/table[1]' --filter '{"column":1,"criteria":{"type":"greater-than","value":"100"}}' --json
koffice add budget.xlsx /预算 --type conditional-format --range B2:B8 --rule-type cell-is --operator greater-than --formula1 100 --fill FFE5BA --json
koffice get budget.xlsx '/预算/table[1]' --depth 3 --json
koffice query budget.xlsx conditionalFormatting --json
```

`copy` 工作表必须给新名称。通用命令的 `--index` 从 0 开始，专用 `move-sheet`、`copy-sheet` 的位置从 1 开始。未指定位置时，复制到原表之后，移动到末尾。移动后按 `data.resultPath` 定位，局部名称、活动页和隐藏状态随原表保留。[工作表复制](xlsx-sheet-copy.md)说明表格、超链接、批注、内嵌图片和局部名称的处理及拒绝条件。

表格筛选列从范围左端按 0 编号，路径序号从 1 开始。重复传 `--filter` 给出完整条件集，单独传 `--clear-filters` 清空条件。工作表级筛选用 `add FILE /Sheet1 --type auto-filter --range A1:B8` 创建，后续用 `/Sheet1/autofilter` 访问。名称和条件格式的路径应从 `add` 或 `query` 的结果取得。

## 演示文稿中的表格

```sh
koffice create slides.pptx --json
koffice add slides.pptx / --type slide --text '季度汇报' --json
koffice add slides.pptx '/slide[1]' --type table --rows 2 --columns 2 --json
koffice set slides.pptx '/slide[1]/table[1]/tr[1]/tc[1]' --text '地区' --json
koffice add slides.pptx '/slide[1]/table[1]' --type column --index 1 --text '单位' --json
koffice set slides.pptx '/slide[1]/table[1]/col[2]' --width-emu 2000000 --json
koffice move slides.pptx '/slide[1]/table[1]/col[2]' --index 0 --json
koffice get slides.pptx '/slide[1]/table[1]' --depth 3 --json
```

`--width-emu` 使用 EMU，1 厘米为 360000 EMU。移动、复制或交换列后重新查询位置。遇到会破坏合并网格或扩展内容的编辑，命令会返回错误。

## 导出和回放可验证的变更

```sh
koffice create blank.xlsx --json
koffice add blank.xlsx / --type named-range --name Revenue --ref 'Sheet1!A1:B3' --output model.xlsx --json
koffice dump model.xlsx / --output changes.json --json
koffice batch blank.xlsx --input changes.json --output replay.xlsx --json
koffice query replay.xlsx namedrange --json
```

`dump` 只接受整份文件。它会从空白模板重建并逐个比对部件，无法完整重建时返回 `use.office.dump_unsupported`。输出文件已存在时拒绝覆盖。回放文件使用 `aster.office.native-replay` 版本 1，允许空白文档的零项回放，最多 10,000 项且不超过 8 MiB。

保留创建源文件时同一套程序的空白模板。KOffice 可读取原版 Aster Office 模板及 KOffice 模板上的可验证回放。Aster 来源的回放需要原版的空白文档。KOffice 对早期自身版本的表格、幻灯片和计算缓存也会尝试原写法。`baseSha256` 和 `resultSha256` 校验部件名与内容，ZIP 压缩参数不参与。起始文件或结果不符时停止写入，并返回 `use.office.replay_base_mismatch` 或 `use.office.replay_result_mismatch`。

可重建的内容包括简单正文和表格、工作表与命名范围、默认日期样式、常见筛选和排序、冻结窗格、部分验证与条件格式、可重新计算的数组缓存，以及幻灯片标题和表格。复杂样式、额外部件或第三方布局可能无法重建。遇到拒绝时保留源包，通过普通 `batch` 在副本上编辑。

### 添加 Word 页眉和页脚部件

`add-part` 的 Word 父路径为 `/`。它会新建部件、登记内容类型，并在 `word/_rels/document.xml.rels` 中添加关系。以下示例使用一份尚无页眉的文档。

```sh
koffice add-part report.docx / --type header --output copy.docx --json
koffice get copy.docx '/header[1]' --depth 2 --json
koffice raw copy.docx /word/_rels/document.xml.rels --json
```

页脚使用 `--type footer`。请按回执中的 `data.createdPart.path` 读取新节点，用 `part` 定位包内文件，用 `relationshipId` 查找关系。路径序号按同类关系的顺序分配。已有页眉文件编号不连续时，`/header[3]` 可能指向 `/word/header1.xml`。

新建部件不会修改文档各节的 `w:sectPr`，也不会自动切换首页、偶数页或默认页眉页脚。要在某一节显示新内容，还需要在该节引用对应的关系。请先用 `--output` 指向新的同格式副本。省略该参数会更新原件，指定已有同格式文件会覆盖该文件。重复关系 ID、悬空的内部关系目标或重复内容类型声明会阻止写入。

`add-part` 也支持 `--type chart`。创建图表部件和关系后，仍需在文档、工作表或幻灯片中放置可见图表。

## 公式输入

`recalculate` 的 `data.result` 包含 `formulaCount`、`spillCellCount`、`calculationOrder` 和 `cells`。数组结果在 `value.rows` 中按行返回，`spillRange` 标明写入区域。需要调整数组时修改起始单元格的公式，保留其他结果单元格供重算更新。检查公式返回的错误值和缓存状态，避免仅凭进程成功就判断计算符合预期。

`set book.xlsx /Sheet1/C1 --formula 'SUM(A1:B1)' -o copy.xlsx` 接受带或不带前导等号的表达式。[CSV 和 TSV 导入](xlsx-delimited.md)可识别金额和日期时间。以等号开头的字段会被解析为公式，双等号也会触发解析。导入前检查不可信数据。需要保留字面值时可单独使用 `set --text`。

接着上面的 `budget.xlsx` 示例，按表列汇总超过 100 的金额，再用工作表局部名称核对总额。

```sh
koffice set budget.xlsx /预算/D2 --formula 'SUMIF(Orders[金额],">100")' --json
koffice set budget.xlsx /预算/D3 --formula 'SUM(Amounts)' --json
koffice recalculate budget.xlsx --json
koffice get budget.xlsx /预算/D2 --json
koffice get budget.xlsx /预算/D3 --json
```

两项结果均为 125。更改源数据或重命名表列后，先重算再读取结果。文件中保留表列与名称引用，表格重命名会更新引用。名称按工作表局部、工作簿全局的顺序查找。支持指向单个单元格、连续矩形或表列的名称。表列可指定 `#Data`、`#Headers`、`#Totals` 或 `#All`，表内当前行可写 `[@金额]`。直接引用 `Orders[金额]` 会将多行结果写入相邻单元格，请预留足够空白区域。

原生重算时，`SUMIF`、`COUNTIF` 和 `AVERAGEIF` 按单元格类型匹配。条件 `1` 或 `"=1"` 只匹配数值 1，跳过布尔值和数字文本。`""` 匹配空白单元格，公式返回的空字符串不在其中。文本比较忽略 ASCII 字母大小写。用 `"~*"` 和 `"~?"` 匹配字面符号，未转义的通配符会使重算失败。条件区域中的错误值不匹配，已匹配金额中的错误值会传递给结果。

`SUMIF(A1:A3,">1",B1)` 从 B1 开始汇总 B1:B3，`AVERAGEIF` 同样按条件区域的行列数展开。条件区域最多 100000 格。建议完整写出金额范围，例如 `B1:B3`，以便其他计算器也能识别区域内的公式依赖。

数组常量以逗号分列、分号分行。每行列数必须相同，每个位置填写数值、双引号文本、布尔值或错误值。空字符串用 `""` 表示。常量中不能包含单元格引用、公式或另一组数组。下面的四个值会写到 `F2:G3`，最后一格为 4。

```sh
koffice set budget.xlsx /预算/F2 --formula 'TRANSPOSE({1,2;3,4})' --json
koffice recalculate budget.xlsx --json
koffice get budget.xlsx /预算/G3 --json
```

KOffice 可直接展开最多 1024 项的数组常量、`SEQUENCE` 或 `TRANSPOSE`。一次重算中，所有起始单元格之外的溢出结果合计最多 1024 项。需要逐项重新计算的复合数组表达式仍限 256 项。超限时返回 `use.office.spreadsheet_formula_spill_limit` 或计算错误，且保留原文件。Aster Office 可生成超过此限制的工作簿，请在重算前检查已有数组的 `formulaRef`。

语法校验检查所有分支。表达式限 1 到 8192 个字符，嵌套和语法树深度上限为 128。无效表达式返回 `use.office.spreadsheet_formula_invalid`，`byteOffset` 和 `characterOffset` 从去除公式标记后的表达式开头按零计数。保存公式时清除该单元格的旧缓存。通过语法检查并不保证求值器支持相应函数。暂不支持不连续的表格区域、任意命名表达式和外部工作簿引用。重算前会检查引用，未选中的条件分支含无法解析的表列时也可能拒绝重算。

工作表复制、引用更新及限制见[工作表操作](xlsx-sheet-copy.md)。需要将文字保存为可搜索的文件时，查看 [PDF 导出与核验](pdf.md)。

## 代码边界

- `apps/koffice-cli` 和 `apps/koffice` 选择入口。两个程序都调用 `office_cli::dispatch`。
- `packages/koffice_cli/catalog.k` 定义 kcli 命令树。参数解析、帮助、补全和机器描述共用这棵树。`router.k` 分派请求，`transport.k` 处理响应。文档、表格、协作、签名和 MCP 各自组织用例。
- `packages/koffice_cli/batch.k` 为命令行和 MCP 共享的应用层事务。`mutation_schema.k` 和 `mutation_validation.k` 定义并检查请求，文档格式包处理具体的领域约束。`dump_batch.k` 负责回放指纹检查和最终保存。
- `packages/koffice_formula` 负责表达式语法和求值，`packages/koffice_xlsx` 负责工作表修改，`packages/koffice_opc` 负责文档包。领域包不依赖 CLI 或桌面入口。`just gate-boundaries` 检查依赖方向。
- `packages/koffice_docx` 共用路径、读取和文本匹配逻辑，`packages/koffice_xlsx` 与 `packages/koffice_pptx` 按文件类型执行编辑。Unicode 正则字节模式由 `scripts/generate_regex_classes.py` 从 Aster 锁定的 regex-syntax 0.8.11 字符表离线生成，随源码保存[许可](../assets/regex-syntax/LICENSE)。构建和运行均无需 Rust。
- [kcli 来源和许可](../assets/kcli/ORIGIN.md)随离线依赖保留。变更命令后运行 `just lock build` 和 `just enterprise-cli`，再对照 [Aster 兼容范围](aster-replacement.md#cli-复验)。
