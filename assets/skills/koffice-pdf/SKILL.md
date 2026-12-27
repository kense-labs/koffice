---
name: koffice-pdf
description: 使用 KOffice 把 Office 文档的文字导出为可搜索的 PDF，检查本地 PDF 的页数和关键文字，或在本地 PDF 中插入空白页。适用于文本交付和导出结果核验。
---

# KOffice PDF 导出

`export-pdf` 从 Office 文档提取文本并生成可搜索的 PDF。若任务需要保留源文档的版式、图表位置或分页，需另行核对渲染结果。

```sh
koffice create report.docx --json
koffice add report.docx /body --type paragraph --text 'Quarterly report' --json
koffice export-pdf report.docx --output report.pdf --json
koffice validate report.pdf --json
koffice find report.pdf '/page[1]' --find 'Quarterly report' --json
```

对已有文件使用新的输出路径，避免覆盖原件。先核对输入的 `view text`，再检查 PDF 验证结果、实际文件及关键文字。核对 `data.pageCount` 和 `data.missingGlyphCount`。出现缺字时检查 PDF 显示，能复制字符也可能看到缺字框。不要把空白页作为有正文的报告交付。

省略 `/page[1]` 可逐页查找。核对 `data.matches`、`data.truncated` 和 `data.result.matches` 内的 `part`、`text`。`offset` 和 `length` 是单页提取文本的 UTF-8 字节位置与长度。扫描图片无法直接搜索。

按 `koffice schema desktop --json` 的 `data.scriptSchema` 选择脚本动作。`select_pdf_page` 的 `index` 和 `pageIndexes`、`pageOrder` 中的页号从 0 开始。`extract_pdf_pages` 按给定顺序导出所选页，`split_pdf_after_page` 在当前页后拆分。读取 `data.lastPdfExports`，逐个核对实际文件的路径、长度和 SHA-256。`reorder_pdf_pages` 需要完整页序，`delete_pdf_pages` 至少保留一页，`rotate_pdf_pages` 的 `degrees` 可取 90、180、270。重排、删除、旋转和 `merge_pdf` 之后用 `save` 保存本地副本。

在本地 PDF 中插入空白页时，先准备独立副本。运行 `koffice schema --json` 确认 `data.desktop.scriptSchema` 提供 `insert_blank_page`。把 `[{"action":"insert_blank_page"},{"action":"save"}]` 写入 `steps.json`，运行 `koffice --open copy.pdf --script steps.json --json` 在当前页后插入竖向 A4 页并保存。检查 `data.pdfPage`、`data.pdfPages` 和重开后的页数。脚本动作会保存副本，遇到失败先读回，避免重复插页。
