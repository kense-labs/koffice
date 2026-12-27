# 协作表格的读取和编辑

使用 `koffice collab` 直接处理已初始化的 Yjs v1 表格副本。先取得完整更新文件、对应的文档标识和本次编辑使用的身份。示例使用文档 `fixture-spreadsheet`，工作表 `sheet-data`，假设该表的 C2 为空。普通 XLSX 文件请用 `koffice get`、`set` 和 `recalculate`。

```sh
koffice collab join local.json --input shared.bin \
  --artifact-id fixture-spreadsheet --kind spreadsheet --mode edit \
  --actor-id editor --actor-kind agent --client-id 43 --operation-id join-1 --json
koffice collab read local.json --projection --json
koffice collab find local.json --find 金额 --limit 10 --json
```

从 `data.content.sheets` 取得 `sheetId` 和 `cells`。工作表按共享顺序列出，缺少顺序记录的表按标识排序。每项单元格包含 `row`、`column` 和 `cell`。行列从 0 开始，C2 对应 `row=1`、`column=2`。空白位置不会占用一项记录。

查找按表、行、列排序，每格只计首次命中。优先查找显示字符串 `m`，缺失或类型不同则查找字符串 `v`。`data.result.matches` 中的 `indexUtf16` 是首次命中的 UTF-16 偏移，`occurrence` 从 1 开始。显式指定 `--limit` 为 1 到 200，检查 `truncated`，总数 `matchCount` 最多计 4096 项。

## 写入与并发冲突

读取目标单元格后，提供完整的旧值和新值。若要确保期间整个副本没有变化，可以附上读取时的状态向量 `--if-state-vector`。每次新操作使用不同的 `--operation-id`。

```sh
koffice collab mutate local.json --artifact-id fixture-spreadsheet \
  --kind spreadsheet --mode edit --actor-id editor --operation-id set-1 \
  --mutation '{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":1,"column":2,"expectedCell":null,"nextCell":{"v":12.5,"m":"12.50","ct":{"t":"n","fa":"0.00"},"f":"=25/2"}}' --json
koffice collab read local.json --projection --json
koffice collab diff local.json --output updated.bin --json
```

- `spreadsheet-set-cell` 将 `expectedCell: null` 视为要求空白。修改已有记录时，用当前 `cell` 作为 `expectedCell`。若只修改部分字段，保留在 `nextCell` 中未改变的旧字段可以避免误删。并发修改涉及不同字段时会合并，同一字段发生冲突时返回 `office.collaboration.mutation_match_conflict`。重读后再决定如何合并。
- `spreadsheet-delete-cell` 要求 `expectedCell` 与当前整格一致，省略 `nextCell`。目标已被删除时操作没有额外效果。
- `spreadsheet-batch-cells` 在同一 `sheetId` 下提交 `changes` 数组。每项包含坐标、`expectedCell` 和 `nextCell`，删除时把 `nextCell` 设为 `null`。一次接受 1 到 4096 个不同坐标。任一项冲突会取消整批。
- 协作副本不会计算公式。写入 `f` 时必须同时提供缓存值 `v` 和显示值 `m`。调用方应检查两者与公式的一致性。

## 同一位置的并发写入

`expectedCell` 核对写入时本地副本的内容。两台离线设备仍可能基于同一个旧值提交不同修改。交换更新后重新读取单元格，并核对 `documentStateSha256`。共享映射按 Yjs 的合并顺序保留生效值，其他值进入删除集合。最后到达的消息不一定获选。

如果一方删除单元格，另一方同时改写原值，可能留下没有对应单元格记录的字段。KOffice 和参考 Aster 在这种情况下都会返回 `office.collaboration.content_invalid`。保留两边的副本与更新，在可正常读取的副本中核对要保留的内容。不要将读取失败当成空白工作表继续写入。

`python3 -B scripts/test_aster_collab_concurrent.py` 检查同格、异格、原值覆盖、相同内容和删除竞争，交换两种消息顺序，并将合并结果交给另一端重开。

## 局部修改文字

如果单元格的 `v` 和 `m` 都是相同的文本，或只有一个字段且为文本，使用 `spreadsheet-splice` 可以保留其他字段。下面的变更将 I4 从「🌍金额」改为「🌍总额」。

```json
{
  "type": "spreadsheet-splice",
  "sheetId": "sheet-data",
  "row": 3,
  "column": 8,
  "indexUtf16": 2,
  "deleteUtf16": 2,
  "expectedSlice": "金额",
  "insert": "总额"
}
```

这里的表情符号占两个 UTF-16 代码单元。删除长度必须等于 `expectedSlice` 的 UTF-16 长度，区间不能拆开代理对。若原文已经改变，返回 `office.collaboration.mutation_match_conflict`。数字、公式和显示文本与原值不同的单元格请用 `spreadsheet-set-cell`。首次编辑会建立 Y.Text 节点，后续投影、查找、整格替换和删除都会同步处理该节点。

## 创建、修改和删除结构化表

在已有工作表内，使用 `spreadsheet-create-table` 创建一个无样式、无筛选条件的结构化表。以下示例另用一个未设置公式的副本，在 `sheet-data` 的 C2:D5 建表。将变更对象保存为 `table.json`，传给 `collab mutate` 的 `--mutation-input` 参数。

```json
{
  "type": "spreadsheet-create-table",
  "sheetId": "sheet-data",
  "table": {
    "id": "table-sales",
    "name": "Sales",
    "range": {"row": [1, 4], "column": [2, 3]},
    "columns": [{"name": "金额"}, {"name": "Qty"}],
    "filters": [],
    "headerRow": true,
    "totalsRow": false,
    "style": {"family": "none"},
    "showFirstColumn": false,
    "showLastColumn": false,
    "showRowStripes": false,
    "showColumnStripes": false
  }
}
```

范围从 0 开始，包含两个端点。列数须等于宽度，除标题行和汇总行外至少保留一行。支持可选的 `displayName` 和正整数 `ooxmlId`。表名可使用 ASCII 字母、常用汉字、下划线和反斜杠，后续还可含数字和点，不能与单元格引用混淆。列名支持可打印 ASCII 和常用汉字，忽略 ASCII 大小写后必须唯一。表名与列名最多 255 个字符。

保留完整的 `table` 对象供后续冲突检查。`read --projection` 只列出单元格，表记录保存在共享更新中。使用 `spreadsheet-update-table` 时传入 `sheetId`、`tableId`、`expectedTable` 和 `nextTable`。删除时使用 `spreadsheet-delete-table`，省略 `nextTable`。旧记录与当前状态不一致会拒绝操作。删除后仍保留初次创建的记录指纹，复用同一 ID 时需提供原始表定义。

当前每个工作表最多支持一个活动表。表变更不支持带命名区域的副本。若有公式、图表或公式元数据，修改和删除会被拒绝，以免遗漏引用改写。已有样式表的删除也会被拒绝，避免丢失本应保留在单元格上的颜色、字体和边框。

## 插删行列与排序

分别使用 `spreadsheet-insert-rows`、`spreadsheet-delete-rows`、`spreadsheet-insert-columns`、`spreadsheet-delete-columns`。四种变更都需要 `sheetId`、从 0 开始的 `at` 和 1 到 1024 的 `count`。例如 `{"type":"spreadsheet-insert-rows","sheetId":"sheet-data","at":1,"count":2}` 在第二行前插入两行。原第二行及以下内容向下移动。删除会清除指定区间内的内容并移动后续单元格。

使用 `spreadsheet-sort-rows` 时，调用方决定顺序。下面的变更交换 C2:D3 中的两行。C2 有一个值，D3 有一条文本，另两个位置为空。

```json
{
  "type": "spreadsheet-sort-rows",
  "sheetId": "sheet-data",
  "row": 1,
  "column": 2,
  "rowCount": 2,
  "columnCount": 2,
  "sourceRows": [1, 0],
  "expectedCells": [{"v": 3}, null, null, {"v": "甲"}]
}
```

`sourceRows` 依次列出各目标行要取的原行偏移。每个偏移须恰好出现一次。`expectedCells` 按原始行顺序从左至右列出每个位置的完整内容，空位写 `null`。任一内容发生变化会拒绝排序。排序矩形最多 1024 行、256 列，合计最多 4096 个位置。矩形外的单元格不移动。矩形内的公式和已有缓存随单元格移动，公式文本保持原样。

插删和排序会同步移动共享文本，并更新稠密表的行宽记录。若工作表有非空的配置、结构化表、数据透视表、图表或公式元数据，当前版本会拒绝操作。插删还会检查其他工作表，若存在上述记录、公式或命名区域，也会拒绝，以免在移动后留下过期引用。

## MCP 客户端

用 `office_collaboration_create` 传入 `initialUpdateBase64` 加入已初始化表格，随后调用 `office_collaboration_read`，参数为 `{"store":"local.json","projection":true}`。在结构化结果的 `content.sheets` 中定位单元格，也可以使用 `office_collaboration_find` 的 `find`、`limit` 参数。向 `office_collaboration_mutate` 提交 `mutation` 对象时，传入当前身份、操作 ID 和 `ifStateVectorBase64`。状态向量来自此副本的 `stateVectorBase64`。

增量同步时，向发送方的 `office_collaboration_diff` 提供接收方的 `stateVectorBase64`，把返回的 `updateBase64` 交给接收方的 `office_collaboration_apply`。删除可能只改变删除集合而保持状态向量不变，仍需应用更新并重读。每个副本的 `sequence` 只表示本地进度。

## 兼容边界

既有工作表可以编辑稀疏和稠密单元格。稠密表扩展时按行记录长度，长度记录与该客户端的其他 Yjs 结构合计限 100000 项，全表稠密位置合计最多 1000000 个。单元格和整批更新还受副本大小及计算预算约束。当前不支持通过这些操作新增工作表。遇到不完整的共享节点或不能无损表示的字段，会拒绝相关操作。

执行 `python3 -B scripts/test_aster_collab_sheet.py --cli path/to/koffice-cli --aster path/to/aster-office`，可用独立临时副本验证实际写入、双向增量同步、冲突保护和重开。
