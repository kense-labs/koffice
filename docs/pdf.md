# 导出和检查 PDF

KOffice 可以把 DOCX、XLSX、PPTX 的文字按阅读顺序导出为可搜索的 PDF 1.4。它使用本地 K 代码和随程序分发的字体，无需浏览器。Aster Office 原生 CLI 没有同名导出命令。

## 命令行

在空目录中运行以下示例。先将构建目录加入 PATH，入口见 [CLI 指南](cli.md)。

```sh
koffice schema export-pdf --json
koffice create report.docx --json
koffice add report.docx /body --type paragraph --text '季度收入 500' --json
koffice export-pdf report.docx -o report.pdf --json
koffice validate report.pdf --json
koffice find report.pdf '/page[1]' --find '季度收入 500' --json
```

请为输出选择新文件名。导出器拒绝将源文档本身作为目标，但会替换其他已存在的目标文件。用脚本调用时，先检查退出码和 `ok`，再核对回执。

| 导出字段 | 如何核验 |
| --- | --- |
| `data.outputPath`、`data.bytes` | 核对实际保存位置和文件字节数 |
| `data.contentSha256` | 与对同一 PDF 运行 `validate` 的 `data.contentSha256` 比较 |
| `data.pageCount` | 与 `validate` 返回的 `data.pages` 比较 |
| `data.missingGlyphCount` | 缺失的不同字形数。大于零时检查显示效果，缺字框仍保留原字符的 Unicode 映射 |

## 如何保留内容

- Word 保留正文段落和表格行的顺序，支持显式分页符和段前分页。表格单元格以 ` | ` 分隔。
- Excel 按工作表起页，保留工作表名、单元格地址和内容。已计算的公式显示缓存结果，无缓存时显示带 `=` 的表达式。若需要最新数值，先执行 `koffice recalculate book.xlsx -o calculated.xlsx --json`，再导出副本。
- PowerPoint 按幻灯片起页，使用横向纸张，依次输出标题、形状文字和表格行。长内容会继续排到后续页面。
- 宽行按字素边界折行。非 ASCII 字符使用内置字体的字形子集和 Unicode 映射。部署时保留配套的 `assets/fonts` 目录。空文档可以产生一张空白页。

交付前应在目标阅读器中检查关键文字、分页和表格。导出器不会复刻原件的精确版式、字体样式、图表、图片、动画或复杂文字排版。当前导出上限为 16 MiB 正文、200000 个排版块、16384 页、16384 种非 ASCII 字符及 128 MiB 输出。

## 检查已有 PDF

`koffice validate report.pdf --json` 读取 PDF，检查解析结果并报告页数、摘要和 `data.textChars`。后者统计提取到的文本缓冲区的字节数，包含运行片段间的分隔空格。校验通过不能说明文件内容完整、所有字符可见或页数符合交付预期。

用 `koffice find report.pdf --find '收入 [0-9]+' --regex --limit 10 --json` 检查全部页面。`data.matches` 是完整命中数，`data.truncated` 表示是否只返回部分结果。逐条核对 `data.result.matches` 的 `text` 与 `part`。路径 `/page[1]` 和 `pageIndex: 0` 都表示首页。`offset` 从 0 开始，和 `length` 一样以该页提取文本的 UTF-8 字节计，不能用作 PDF 文件偏移或页面坐标。跨页的文字不会匹配，图片里的文字需先做 OCR。

[MCP](mcp.md) 的 `office_validate` 接受 `{"file":"report.pdf"}`，返回 PDF 的页数和文件摘要。PDF 不支持通过 `office_open` 打开 OOXML 编辑会话。K 代码可通过 `koffice_pdf` 的 `pdf::open_bytes` 和 `pdf::search_text` 打开并搜索支持的文本流。该读取器支持有限的 PDF 结构和绘图操作，不提供 OCR，也不保证能解码外部文件使用的所有字体和编码。PDF 输入上限为 128 MiB。

可用 `python3 -B scripts/test_aster_pdf.py --cli target/bin/koffice-cli --aster /path/to/aster-office` 检查 Aster 创建的源文件、KOffice 输出的内容、页数、交叉引用和 Unicode 映射。

## 桌面编辑与保护

- 在本地 PDF 的工具条上点击 **T**，再点击页面放置自由文本批注。输入会替换占位文字。放置前可按 **Esc** 或点击选择箭头取消。保存后可直接续写，重开后先点击原批注再输入。用左右方向键按字素移动，按住 Shift 选择文字。Home 和 End 跳至首尾，⌘A 全选。Backspace 删除前一个字素，Delete 删除后一个字素。撤销和重做会恢复文字选区，可以跨越保存点。每条批注最多保存 256 个 UTF-8 字节。
- 使用 **⌘F** 或 **Ctrl+F** 查找可提取的页面正文，按回车跳至匹配项。上下箭头可循环浏览，清空后仍可输入查询。搜索词最多 128 个 UTF-8 字节。搜索和翻页不会触发保存。
- 点击工具条上的四格图标整理页面。选择一页后可前移、后移、向右旋转 90°、插入空白页或删除。删除需要再次确认，按 **Esc** 可取消，最后一页不能删除。页面重排会保留原有方向和批注归属。操作完成后请保存文件。如果磁盘上的文件已更改，保存按钮会显示“保存失败”。工作区保留未保存的编辑和撤销历史，先核对磁盘版本再重试。
- 选择“在所选页后插入空白页”会在当前页之后加入一张竖向 A4 页（595.28 × 841.89 点），焦点移至新页。可以在新页上添加文字、撤销或重做。在最后一页操作会追加一页。页数达到 4096、含签名、页码标签、动态表单或无法识别的表单字段时，插入不可用。

在工作副本上也可执行 `koffice --open copy.pdf --script steps.json --json`。将 `[{"action":"insert_blank_page"},{"action":"save"}]` 写入 `steps.json`，检查 `data.pdfPage` 和 `data.pdfPages`，再用 `koffice validate copy.pdf --json` 核对保存后的页数。该动作作用于当前页，不接收页号参数。动作格式见[桌面脚本](cli.md#从同一入口操作桌面)。

### 在自由文本批注内替换选区

从仓库根目录对可编辑的 PDF 副本运行以下命令。此[示例脚本](evidence/office/2026-12-28-pdf-text/replace.json)在当前页默认位置输入“合同👩‍💻版”，从末尾左移一次，再用 Shift+左方向键选中整个 👩‍💻，替换成“审阅”并保存。

```sh
target/bin/koffice --open copy.pdf --script docs/evidence/office/2026-12-28-pdf-text/replace.json --json
```

保存后的文字为“合同审阅版”。`data.pdfEditing` 是正在编辑的批注 ID。此时 `pdfTextBytes` 为 15，`pdfAnchorByte` 和 `pdfCaretByte` 均为 12，插入点位于“版”之前。三项均按 UTF-8 字节计数，反向选择时锚点可以大于光标位置。重开后没有活动批注，`pdfEditing` 为 0，回执省略这三项。输入事件使用 `mods=4` 表示 Shift。批注仍受下文的增量保存和文档保护限制。

### 在指定页面添加标记

在本地 PDF 副本上选择高亮、下划线或删除线工具，再在单页内按下、拖动并松开。按 Esc 取消尚未完成的拖动。每次添加产生一条可撤销的记录。每个标记只对应一个矩形，跨行内容请分别标记。手写墨迹工具暂不可用。

通过现有桌面脚本入口可直接指定页面和位置。下面的例子给 `copy.pdf` 第一页加一条高亮并写回该副本。

```sh
printf '%s\n' '[{"action":"add_pdf_markup","index":0,"kind":"highlight","x":0.12,"y":0.10,"width":0.42,"height":0.03},{"action":"save"}]' > steps.json
koffice --open copy.pdf --script steps.json --json
koffice --open copy.pdf --json
koffice validate copy.pdf --json
```

- `index` 按当前页序从 0 开始。`kind` 可选 `highlight`、`underline` 和 `strikeout`。
- 坐标原点是未旋转页面的左上角。`x` 和 `width` 按页宽的比例填写，`y` 和 `height` 按页高的比例填写。宽、高均至少为 0.01，矩形必须完整落在页内。
- 只支持允许写入的本地 PDF。协作房间、只读文件视图、含表单字段的 PDF 和禁止新增标记的文件会拒绝该操作。标记不检查矩形内是否有文字。用 `data.pdfAnnotations` 与操作前的数量比较，保存失败时先读回再决定是否重试。

### 按索引操作页面

桌面脚本的页面下标从 0 开始，成功响应的 `data.pdfPage` 从 1 开始。每一步都使用该步执行前的当前页序。`pageIndexes` 和 `pageOrder` 必须由不重复的整数构成，最多 4096 项。选页不会写入撤销历史，重排、删除和旋转分别可用一次撤销恢复。

| 动作 | 参数与效果 |
| --- | --- |
| `select_pdf_page` | `index` 指定当前页 |
| `reorder_pdf_pages` | `pageOrder` 按目标顺序列出所有页面 |
| `delete_pdf_pages` | 删除 `pageIndexes` 中的页，至少留下 1 页 |
| `rotate_pdf_pages` | 将 `pageIndexes` 中的页顺时针旋转 `degrees` 度，可取 90、180 或 270 |
| `extract_pdf_pages` | 按 `pageIndexes` 给出的顺序生成 `-extracted.pdf`，保留当前文档 |

下面的例子要求副本至少有三页。它将第三页和第一页依次写入新文件，保留原件。

```sh
printf '%s\n' '[{"action":"extract_pdf_pages","pageIndexes":[2,0]}]' > pages.json
koffice --open copy.pdf --script pages.json --json
koffice validate copy-extracted.pdf --json
```

重排、删除和旋转后请执行 `save` 写回副本。含表单、书签或结构树的文档无法重排或删除页面，以免留下失效的页面引用。签名或页码标签等限制也会阻止旋转。脚本执行时若返回 `unsupported_pdf_page_edit`，请保留原页序。

### 提取、拆分和合并

`koffice --open 文件.pdf --script steps.json --json` 按当前标签页执行。文件名由源文件主名和下表中的后缀组成，输出放在源文件同一目录中。

| 动作 | 结果 |
| --- | --- |
| `extract_pdf_page` | 把当前页写入 `-extracted.pdf` |
| `split_pdf_after_page` | 从当前页之后拆分，得到 `-part-1.pdf` 和 `-part-2.pdf`。当前页为末页时拒绝 |
| `merge_pdf` | 从 `path` 指定的另一份 PDF 读取所有页，插在当前页后面，并选中插入的第一页 |

提取和拆分包括尚未保存的修改，生成独立 PDF，不改变源文件、选页或撤销历史。目标已存在时会停止。脚本、状态、截图、恢复副本和显式导出请使用不同的路径。读取 [PDF 输出回执](cli.md#检查-pdf-输出) 后可在本机逐个核对摘要。拆分先检查两个目标，写第二个文件失败时尝试移除仍与本次内容相同的第一个文件。`export_rollback_failed` 表示需要检查残留输出。

合并会修改当前文档，需另行执行 `save` 持久化。输入文件不能是已打开的标签。撤销和重做使用工作区内的快照，重新执行时无需再读取外部文件。合并后最多 4096 页，合并输入和同一工作区累计的合并快照分别受 128 MiB 限制。合并结果重新编号并写成独立文档，先前的增量修订与文档级元数据可能不保留。

提取、拆分和合并仅支持可独立复制的简单页面、内容流、字体和自由文本批注。含表单、书签、签名、未支持的外观或资源引用等结构可能返回 `unsupported_pdf_export` 或 `unsupported_pdf_merge`。请先在副本上核对文本、图像、批注和旋转方向。

### 保存与版本兼容

这些操作适用于本地文档。既有自由文本批注含独立外观流、富文本、锁定标记或共享对象时，编辑器拒绝直接改写。保存采用增量 PDF，早期版本内容仍可能保留在文件中。对于交叉引用流，保存时会通过 `/Prev` 连接前一版修订。旧版 KOffice 预览程序可能无法重开此类文件。删除页面或覆盖批注不能用于清除机密信息。

用 `python3 -B scripts/test_pdf_desktop.py --app target/bin/koffice` 和 `python3 -B scripts/test_pdf_insert.py --app target/bin/koffice` 可在临时目录运行无窗口桌面回归。脚本重新打开已保存的文档，并从最新交叉引用表核对物理页面、方向和批注。
