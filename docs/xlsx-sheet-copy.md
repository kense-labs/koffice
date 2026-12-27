# 工作表复制

`copy` 与 `copy-sheet` 使用同一份工作表复制逻辑。以下两个示例都将副本放在第一张表，并保留输入文件。

```sh
target/bin/koffice copy source.xlsx /Sheet1 --name '预算 2' --index 0 --output copy.xlsx --json
target/bin/koffice copy-sheet source.xlsx /Sheet1 '预算 2' --position 1 --output other.xlsx --json
```

`--index` 从 0 起算，`--position` 从 1 起算。省略位置时副本紧随原表。表名为 1 至 31 个 Unicode 字符，不能包含控制字符、`[]:*?/\` 或首尾单引号。重复名称会被拒绝。

## 对象和引用

- 副本使用独立的表格、普通批注和 VML 注释图形、绘图及内嵌图片部件。多处引用同一图片时，副本只保存一份新图片。工作簿级样式和共享字符串仍由整个工作簿共用。
- 外部超链接保留地址，副本使用自己的关系文件。内部超链接的 `location` 原样保留。复制不访问网络目标。
- 表格分配新的 ID 和名称。例如 `Sales` 通常变为 `Sales_Copy`。如果名称已占用，复制流程会另选带编号的名称。使用 `query copy.xlsx table --json` 获取实际名称。
- 局部名称在两张表各保留一份，工作簿全局名称保持原作用域。原表的活动页和隐藏状态得到保留，隐藏工作表的副本也保持隐藏。
- 副本公式中的显式本表引用和结构化表格引用指向新对象。公式字符串常量、外部工作簿引用及其他工作表上的公式保持原样。例如复制到 `预算 2` 后，`Sheet1!C3+1` 变成 `'预算 2'!C3+1`。字符串传给 `INDIRECT` 等函数时仍按原字符串解释。

## 拒绝条件

复制先在内存中的临时包进行。不能安全完成时返回错误，不保存部分结果。

| 错误码 | 原因 |
| --- | --- |
| `use.office.spreadsheet_copy_pivot_unsupported` | 数据透视表需要额外处理缓存和身份信息。 |
| `use.office.spreadsheet_copy_relationship_unsupported` | 存在未支持的关联部件或不允许的外部目标，例如 OLE 对象和外链图片。 |
| `use.office.spreadsheet_copy_failed` | 关系标识、目标部件或对象结构不完整，或无法分配有效的新身份。 |
| `use.office.spreadsheet_reference_rewrite_failed` | 遇到不支持的公式结构，例如三维引用 `Sheet1:Sheet3!A1`。 |

[双端回归脚本](../scripts/test_aster_sheet_copy.py) 用临时工作簿核对两端的复制、重开、查询及复制后编辑和删除。它需要本地的 Aster Office 可执行文件。

```sh
python3 -B scripts/test_aster_sheet_copy.py --cli target/bin/koffice-cli --aster ../../aster/target/debug/aster-office
```
