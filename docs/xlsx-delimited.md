# CSV 与 TSV 的数值导入

用 `import` 导入 UTF-8 表格后，执行 `recalculate` 再读取公式结果。下面的例子在空目录中运行。

```sh
koffice create book.xlsx --json
printf '%s\n' '金额' '$500' '"1,250.25"' '(123.45)' '=SUM(A2:A4)' |
  koffice import book.xlsx /Sheet1 --stdin --format csv --output draft.xlsx --json
koffice recalculate draft.xlsx --output result.xlsx --json
koffice get result.xlsx /Sheet1/A5 --json
```

读取结果中，`data.node.text` 为 `"1626.8"`，`data.node.format.valueType` 为 `"Number"`。导入时可通过 `--start-cell B2` 改变起点。使用文件输入时把路径放在工作表路径之后，省略 `--stdin`。

## 哪些字段会转换

| 输入 | 导入行为 |
| --- | --- |
| `0012.50E+2` | 数字，XML 保留原数字写法。电子表格可按数值格式显示 |
| `$500`、`1,250.25`、`(123.45)` | 数字，分别存为 `500`、`1250.25` 和 `-123.45` |
| `2024-02-29T12:00:00Z` | 含时间的 Excel 日期值，1900 日期系统下为 `45351.5` |
| `TRUE`、`false` | 布尔值，忽略 ASCII 字母大小写 |
| `€20`、`$ 3`、`5%`、`2023-02-29`、`NaN` | 保留为原始文本 |
| `=SUM(A2:A4)` | 公式，语法错误会导致导入失败 |

日期支持 `YYYY-MM-DD`，可用 `T` 或空格接上 `HH:mm:ss`，可追加三位毫秒以及末尾的 `Z`。时间保存在序列值的小数部分，显示样式默认只显示日期。工作簿使用 1904 日期系统时会调整序列值。

CSV 中含逗号的字段要用双引号包住。引号只控制字段边界，字段仍参与类型识别。兼容 Aster 时，金额识别会移除逗号，不验证千位分组，因此 `"1,2,3"` 也会变成数字 `123`。编号、原始货币写法和以等号开头的字面文本若必须原样保存，请使用 `set --text` 或批量操作 `set-cell-value` 的 `type: "text"`。数值规范化后超过 128 字节会产生 `use.office.spreadsheet_number_invalid`，原工作簿不会被部分改写。

## MCP 与核验

在已有 XLSX 编辑会话中对 `office_apply_batch` 传入以下参数，`session` 替换为当前会话标识。检查 `result.spreadsheetCalculations` 后用 `office_save` 保存。

```json
{
  "session": "report",
  "mutations": [
    {
      "operation": "import-spreadsheet-delimited",
      "sheet": "/Sheet1",
      "import": {
        "format": "tsv",
        "content": "金额\n$500\n1,250.25\n(123.45)\n=SUM(A2:A4)\n",
        "startCell": "A1",
        "header": false
      }
    },
    {"operation": "recalculate-spreadsheet-formulas"}
  ]
}
```

双端回归命令为 `python3 -B scripts/test_aster_delimited.py --cli path/to/koffice-cli --aster path/to/aster-office`，覆盖独立程序重开、XML 中的单元格类型及缓存值、两种日期系统和失败回滚。
