# KOffice 桌面开发预览

适用于 Apple Silicon Mac，使用 K 与 KGPUI。解压后进入 `koffice` 目录，在终端执行以下命令。字体和示例文件随包提供，运行时无需开发仓库、Aster 或 K 编译器。

```sh
mkdir -p work
cp examples/* work/
bin/koffice --open work/doc_01.docx --open work/sheet_01.xlsx --gui
```

打开多个文件后，点击窗口底部的文件名切换。顶边彩线标出当前文件，圆点表示该文件尚未保存。窗口较窄时，可点文件栏两端的箭头，也可按 Control+Tab 或 Control+Shift+Tab 前后切换。工作表标签在文件栏上方，只在当前工作簿内切换。

可用 `bin/koffice --home` 查看模板，例如执行 `bin/koffice --create-template project-brief work/项目方案.docx`，再用 `--open` 打开。目标路径必须尚不存在。14 个示例模板来自 Aster Office，许可见包内 `templates.LICENSE.txt`。

在终端运行 `bin/koffice schema --json` 查看命令，`bin/koffice skills list --json` 查看随包指南。通过 `bin/koffice skills get koffice-native --full` 可离线阅读文档和工作表编辑示例。指南文件位于 `bin/skills/`。移动程序时保留整个目录，便于代理使用 `skills path` 检查文件。

桌面打开单节 DOCX 时，会按正文末尾的纸张宽高、页边距和装订线重新换行与分页。可用横版 Letter 或窄纸文档测试缩放后点击文字、编辑、保存并重新打开。文字编辑会保留原有页面设置。

当前支持整数 twip 的 `w:pgSz` 与 `w:pgMar`。页边距需同时包含四边、页眉距离、页脚距离和装订线，缺项时使用上下 25 毫米、左右 23 毫米的默认值。多节文档暂按统一 A4 页面显示。镜像边距、顶部装订线、严格格式中带单位的尺寸及页眉页脚内容排版尚未支持。

正文的绘制、鼠标定位和光标移动共用段落间距。常规纸张的默认正文采用 1.5 倍行距和 6 磅段后间距。自定义纸张保留固定行框。直接写在段落上的段前、段后和行距设置优先。完整的样式继承和多节混排仍需在目标阅读器中核对。

文档、工作表或演示文稿的功能区放不下全部工具时，可点击两侧箭头横向滚动。每个文件保留自己的滚动位置，滚动不写入撤销记录。文档的缩放按钮位于窗口右下角。

在本地 DOCX 的一段文字中点击，再用功能区的正文、标题 1、标题 2、标题 3 按钮设置整段样式。可用 ⌘ 或 Ctrl 配合 Alt 和 1 至 3 应用标题，Ctrl+Shift+N 恢复正文。保存后重开，确认标题样式和段内文字都保留。

窄窗中点击标签行右侧的箭头，可翻到“视图”或“审阅”。点击“视图”可缩小、恢复到 100% 或放大。“布局”支持适应宽度、整页与标尺。“引用”可在标题之间跳转。状态栏空间不足时用星号标记未保存的修改。

在本地 DOCX 的同一段内选中文字，再点“开始”中的字体框，或按 ⌘+Shift+F、Ctrl+Shift+F。输入“中文字体”或 `hans` 可以找到 Noto Sans S Chinese。用方向键选择，按 Enter 应用，也可以点击列表中的字体。Escape 取消，按 Enter 可重新打开。更改可撤销、重做和保存。

列表包括随包的 Noto Sans、Noto Sans S Chinese、Noto Sans Hebrew、Noto Naskh Arabic 和 Noto Emoji。应用时会一起设置选区内的四种 DOCX 字体属性。缺少某个字符时使用其他随包字体。暂不枚举系统字体，也不修改协作会话或未选中文字时的输入字体。

在本地 DOCX 的同一段内选中一段文字，点击状态栏的“校对语言”。可以从列表中选取或输入 `pt-BR` 之类的标记，再点“应用”。选择“跟随样式”再点“应用”，可清除选区内直接指定的拉丁文字语言。只点“跟随样式”会修改草稿，按 Escape 可以取消。Tab 键依次切换到“跟随样式”“应用”“取消”，Shift+Tab 反向切换。一次撤销会恢复原值，东亚和复杂文字的独立设置保持不变。可通过[脚本](cli.md#设置所选文字的校对语言)处理同样的选区。

打开 `work/sheet_01.xlsx` 并选中带数字格式的单元格。网格按单元格的格式显示常用小数、千分位、百分比、美元、科学计数法、日期和时间。公式栏及编辑操作使用原值或公式。日期支持 1900 和 1904 两种系统。复杂自定义格式、分数格式和越界日期回退为原值。部分字体和数字格式按钮目前仅供预览。

在本地 XLSX 工作簿中，点击公式栏内的文字定位光标，或选中单元格后按 Enter 从末尾编辑。按 ⌘A 或 Ctrl+A 全选格内文字。按住 Shift 再按方向键、Home 或 End 可扩展选区。输入文字会替换选区，Delete 或 Backspace 清除选区。按 Enter 提交并下移，Tab 提交并右移，Escape 放弃本次编辑。单次输入上限为 256 个 UTF-8 字节，包含保留的原文字。编辑期间的草稿不会逐键进入撤销历史。

在本地 XLSX 工作簿里，选中单格，或按住 Shift 点击另一格选中矩形区域。点击“对齐”组的左对齐、水平居中、右对齐、顶端对齐、垂直居中或底端对齐按钮。每次修改整个选区可用一次撤销恢复，保存后重新打开可看到对齐效果。该操作暂不支持在线协作、受保护工作表或 CSV、TSV、XLS 和 ODS 文件。

点击“对齐”组底部的下拉箭头，或在结束格内编辑后按 ⌘1 或 Ctrl+1，打开“设置单元格格式”。点击一个对齐方式立即应用。键盘操作时，Tab 和 Shift+Tab 可在六个对齐按钮和关闭按钮间循环，上下键切换水平与垂直两行，按 Enter 应用。按 Escape 可关闭对话框。通过下拉箭头打开时，关闭后焦点回到该入口，再按 Enter 可重新打开。此对话框目前只提供对齐方式。

自动化示例用[五步脚本](evidence/office/2026-12-28-motion/center.json)将示例工作簿的 A1 到 C2 水平居中。脚本在副本上操作。输出状态应为 `dialog=0`、`undoDepth=1`、`saveCount=1` 和 `dirty=false`。从仓库根目录运行以下命令。

```sh
workbook_dir=$(mktemp -d)
cp verification/fixtures/xlsx/sheet_01.xlsx "$workbook_dir/sheet.xlsx"
target/bin/koffice --open "$workbook_dir/sheet.xlsx" \
  --script docs/evidence/office/2026-12-28-motion/center.json \
  --output-state "$workbook_dir/state.json"
cat "$workbook_dir/state.json"
```

`work/list.xls` 和 `work/list.ods` 可试用单表文字和数值编辑。XLS 仅支持部分 BIFF8 文件，文字需等长替换。ODS 仅支持简单单元格。两者均不支持公式编辑。

在本地演示文稿中，点击侧栏缩略图切换页面，拖动到插入线后松开即可排序，按 Esc 可取消拖动。方向键切页，⌘D 复制当前页，Delete 或退格键删除当前页，至少保留一页。选中页和侧栏位置分别保存在各个标签中。

点击状态栏的四格按钮进入幻灯片浏览视图。小窗口左上角的当前页按钮也能打开这个视图。可点选页面或用方向键移动，再按 Enter 回到普通视图。切换标签会保留各自的视图。要在文稿间复制页面，请将两份文稿打开在同一窗口中。在缩略图上用 ⌘C 复制、⌘X 剪切、⌘V 粘贴。剪贴板仅在这个工作区内可用，要求关联的版式、母版和媒体在目标文稿中已经存在且内容相同。

点击幻灯片下方的备注面板即可追加备注，按 Esc 退出编辑。在备注里按退格键只删除最后一个字素。窗口高度不足或处于幻灯片浏览视图时，备注面板会隐藏。

本地 XLSX 的自动重算可解析支持的命名区域和表格引用。手动计算工作簿保留已有缓存值。显式数组公式和已有溢出区域不会在打字时扩展。核对结果时，请同时检查公式文本和保存后重开的值。

在窄窗中，Word 状态栏会在选中文字后显示校对语言入口。点击弹窗右上角的“关闭”可放弃草稿。焦点返回入口后，按 Enter 可重新打开。

在 Markdown 源码中选中文字，按 ⌘K 打开链接弹窗。按 Tab 在文字和网址之间切换。长网址会随光标水平滚动，用 Shift 加左右方向键选择要替换的部分。每个输入框最多容纳 256 个 UTF-8 字节，超限时保留原内容。按 Enter 确认，或按 Escape 放弃草稿。

下面的[脚本](evidence/office/2026-12-28-prompts/link.json)使用 1280 像素宽的工具栏坐标，从链接按钮打开弹窗。它先取消一次，再按 Enter 重新打开，修正相对路径中的一个字母，确认后撤销、重做并保存。在仓库根目录运行，使用临时副本。

```sh
d=$(mktemp -d)
printf '合同📋审阅' > "$d/input.md"
target/bin/koffice --open "$d/input.md" --width 1280 --height 900 \
  --script docs/evidence/office/2026-12-28-prompts/link.json --output-state "$d/state.json"
cat "$d/input.md"
```

结果应为 `[合同📋审阅](docs/plan.md)`。自动化调用方可以检查状态中的 `eventsProcessed` 为 17、`saveCount` 为 1、`dirty` 为 false。选区从 `mdAnchor=1` 到 `mdHead=7`，其中 📋 占两个 UTF-16 代码单元。

在长 Markdown 文档中，将鼠标移到源码栏或预览栏，再用滚轮浏览。两个区域和各个文件分别记住滚动位置。在源码中设置选区或编辑时，光标会回到可见区域。脚本中的 `select_markdown` 以 UTF-16 计数，选区端点不能放在 CRLF 两个字符之间。

在本地 PDF 上可拖动添加高亮、下划线或删除线。要修改已保存的文字批注，重开后用选择工具点原批注再输入。参见 [PDF 编辑和脚本示例](pdf.md#在指定页面添加标记)。

另可分别用 `--open` 打开 `work/deck_01.pptx`、`work/page_01.pdf` 或 `work/note_01.md`。保存会修改当前副本，请保留原件。部分 Office 结构、旧格式、原生选区和完整打印仍在开发中。此包用于本机联调，未进行企业发行签名或公证。

同目录提供 `bin/koffice-cli`、`bin/koffice-server` 和 `bin/koffice-migrate`。从原系统导出最终文件到只读目录，按租户或项目单独迁移。参阅随包的 `migration.md`。单机协作服务需单独配置权限和传输，部署联调请使用配套的服务预览包。

## 在终端查看文档

以下操作无需启动桌面窗口。PNG 预览使用随包字体，适合核对段落、表格行、单元格和各页幻灯片的文字。它会重新排版，无法用来检查原文件的分页、图片及形状位置。

```sh
bin/koffice view work/doc_01.docx png --output 'work/内容预览.png' --timeout-ms 30000 --json
bin/koffice watch work/deck_01.pptx --port 0 --poll-ms 250 --timeout-ms 60000 --json
```

`view png` 与 `view screenshot` 使用相同的渲染器。请指定尚不存在的 `.png` 文件。渲染预算为 1 到 120000 毫秒，默认 30000 毫秒。超时会返回 `use.browser.timeout`，不会写入图片。如果内容超过单张图片的容量，可用 `bin/koffice view work/doc_01.docx html --output work/preview.html`。

`watch` 只在本机监听。用浏览器打开启动回执中的 `data.server.url` 即可查看实时预览。这里的 `--timeout-ms` 表示服务运行时间，范围是 1 到 86400000 毫秒。省略时可按 Ctrl+C 停止。刷新间隔 `--poll-ms` 为 50 到 10000 毫秒，默认 250 毫秒。刷新失败时保留上一次有效预览，并在页面显示错误。修复文件后会自动恢复。

两条命令都会检查扩展名和包类型。遇到 `use.office.package_kind_mismatch` 时，请确认文档实际格式和 `.docx`、`.xlsx` 或 `.pptx` 扩展名相符。遇到 `use.office.xml_invalid` 时，先检查源文件是否已完整保存。
