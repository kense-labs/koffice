# 工作表对象

先用 `query FILE sheet --json` 确认实际表名。在空目录创建示例工作簿。

```sh
koffice create orders.xlsx --json
koffice add orders.xlsx /Sheet1 --type table --name Orders --range A1:B8 --table-column '地区' --table-column '金额' --style medium:4 --json
koffice set orders.xlsx /Sheet1/B2 --number 125 --json
koffice add orders.xlsx / --type named-range --name Amounts --ref 'Sheet1!B2:B8' --json
koffice add orders.xlsx /Sheet1 --type conditional-format --range B2:B8 --rule-type cell-is --operator greater-than --formula1 100 --fill FFE5BA --json
koffice set orders.xlsx '/Sheet1/table[1]' --filter '{"column":1,"criteria":{"type":"greater-than","value":"100"}}' --json
koffice get orders.xlsx '/Sheet1/table[1]' --depth 3 --json
koffice query orders.xlsx conditionalFormatting --json
koffice query orders.xlsx 'namedrange[name=Amounts][scope=workbook]' --json
```

工作表级筛选使用 `/Sheet1/autofilter`，表格筛选通过对应的 `/Sheet1/table[N]` 修改。筛选列从范围左端按 0 编号，节点路径中的序号从 1 开始。更新时重复传入 `--filter` 给出新的完整条件集，用 `--clear-filters` 单独清除。

工作簿级的 A1 区域要写明表名。同名区域可能属于不同工作表，使用返回的完整路径。不要对路径内的百分号编码二次编码。
