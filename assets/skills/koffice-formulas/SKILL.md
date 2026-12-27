---
name: koffice-formulas
description: 用 KOffice 写入 XLSX 公式、刷新计算缓存并核对值类型。适用于导入计算数据、修改公式引用或诊断结果未刷新。
---

# KOffice 工作簿计算

用 `get` 检查 `data.node.format.formula` 和 `formulaCached`。写入公式会清空旧缓存。更新引用单元格后，对交付副本执行 `recalculate`，重开文件并用独立预期核对结果。

```sh
koffice create costs.xlsx --json
koffice set costs.xlsx /Sheet1/A1 --number 12.5 --json
koffice set costs.xlsx /Sheet1/B1 --number 4 --json
koffice set costs.xlsx /Sheet1/C1 --formula 'A1*B1' --json
koffice recalculate costs.xlsx --output total.xlsx --json
koffice get total.xlsx /Sheet1/C1 --json
```

该例应读回 `50`，并保留公式。检查 `recalculate` 的 `data.result.calculationOrder` 与 `cells`。数组结果要同时核对 `spillRange` 和 `value.rows`，修改公式时定位到起始单元格。若语法校验通过但重算报错，记录失败的公式与错误码，保留源文件。结构化引用或外部工作簿引用需单独核实计算支持。

CSV 和 TSV 中以等号开头的字段可能被解析为公式。需要保留字面值时，用 `set --text` 写入。条件格式中的表达式用 `--formula`，不要带前导等号。
