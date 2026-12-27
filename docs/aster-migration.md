# Aster 最终文件离线迁移

`koffice-migrate` 接收宿主导出的最终文件目录。迁移只复制文档字节，文件内已有的内容随文件保留。Aster 工作区、账号、访问控制、对象 ID、历史版本、协作副本、光标、操作日志和外部审批记录均不迁移。应保留原系统以备查阅，另在新宿主中建立身份、权限、文档映射和协作房间。

## 试运行与切换

在已构建工具的机器上使用一个静止的只读来源目录。输出批次目录需位于来源树之外，父目录已存在且由迁移账户独占管理。报告包含相对路径和摘要，请存放在受控位置，且在来源及目标之外。命令示例使用 macOS shell。

```sh
migrate=target/bin/koffice-migrate
# 在解压后的 SDK 根目录可直接用 bin/koffice-migrate
if [ ! -x "$migrate" ]; then migrate=bin/koffice-migrate; fi
src=/work/exported
dst=/work/batch-001
"$migrate" scan "$src" > scan.json
"$migrate" dry-run "$src" "$dst" > review.json
```

先核对扫描和预检的退出状态、文件数、逐项阻断原因及批次摘要。只有预检成功才安排导入。

```sh
pin=$(python3 -c 'import json; print(json.load(open("review.json"))["batchSha256"])')
"$migrate" import "$src" "$dst" --expect "$pin" &&
  "$migrate" verify "$src" "$dst" > verified.json
```

确认两条命令都成功且摘要与预检一致后，由宿主决定何时指向 `$dst/ready/files`。切换前对合同、报表及复杂样本独立重开，核查正文、计算结果、版式和嵌入资源。若发现问题，保持原宿主指向旧文件。切换后若已发生编辑，回退前应先冻结新写入并单独保存和核对新增内容。

## 命令契约

| 命令 | 行为 |
| --- | --- |
| `scan SOURCE` | 按目录顺序读取普通文件，生成相对路径、类型、字节数、SHA-256、阻断原因。暂不解析文档内部结构 |
| `dry-run SOURCE TARGET` | 在内存中用只读 K SDK 打开、检查结构、导出、比对原始字节并重开。核对目标路径和已有批次，不创建输出。写入权限、空间、目标文件系统的名称冲突仍可能在实际导入时报错 |
| `import SOURCE TARGET [--expect SHA256]` | 重新预检。指定摘要时来源清单必须与预检相同。新建独占的 0700 批次目录，在 `.pending` 内写入 0600 文件和清单。重读目标并通过 SDK 检查，再次扫描来源，一致后在同一目录将 `.pending` 重命名为 `ready`。已有完整且一致的批次返回 `unchanged`，不会覆写 |
| `verify SOURCE TARGET` | 从磁盘重新读取两边，核对 SDK 可读性、相对路径、文件大小、内容摘要及 `ready/manifest.json`。任何差异或目标附加文件都会阻断 |

退出码 0 表示本次命令成功，1 表示阻断，2 表示命令行错误。标准输出为单个 JSON 对象。`source.items` 保存来源清单，`observed.items` 在有目标观测时列出目标清单及缺失、额外和损坏条目。成功批次的 `batchSha256` 为原始清单字节的 SHA-256。摘要可检测意外改变，不提供签发方身份验证。相同内容的不同文件保留各自的相对路径。

## 冻结与增量批次

每批均由宿主保管可信的清单摘要。将旧批次设为只读，停止源端写入，重新导出最后一次完整目录。保留上一步的 `pin` 和 `dst`。先生成对比报告。

```sh
next=/work/batch-002
"$migrate" compare "$src" "$dst" --base "$pin" > delta.json
```

`compare` 从旧批次重建清单，与存档清单和 `--base` 逐字节或摘要核对。报告的 `observed` 为旧清单，`source` 为冻结清单。`delta.items` 逐路径列出 `added`、`modified`、`removed`、`unchanged`，目录名以斜线结尾，重命名体现为删除和新增。确认报告成功，特别核对删除及数量变化后，再用冻结摘要提交。

```sh
final=$(python3 -c 'import json; d=json.load(open("delta.json")); assert d["ok"]; print(d["batchSha256"])')
"$migrate" increment "$src" "$dst" "$next" --base "$pin" --expect "$final" &&
  "$migrate" verify "$src" "$next" > final-check.json
```

`increment` 仅从源目录复制新增和变化文件，其余文件从已核对的旧批次复制，删除仅反映在新批次。两边均需完整读取及核对，新目录需要容纳整批文件。批次间没有硬链接。发布前再次核对来源和旧批次，拒绝复用已有目标。宿主须核验结果及摘要后才可切换读取目录。

## 中断恢复与回滚

失败时保留隔离目录，切勿使用其中的文件切换服务。若中断目录只含 `.pending/files` 和可选的正确清单，且所有暂存项均与冻结快照匹配，可将其作为只读来源恢复至另一个全新目录。

```sh
"$migrate" recover "$src" "$next" /work/recovered --expect "$final" &&
  "$migrate" verify "$src" /work/recovered
```

`recover` 复用已核对的暂存内容，缺少的条目从冻结源补齐。异常条目、暂存文件损坏、摘要过期或目标已存在均会阻断。无法恢复时保留异常目录，复核来源与旧批次后改用新目录重新执行 `increment`。

如已切换，先冻结全部新写入，核对当前批次及宿主外部草稿、对象存储和协作版本。以下示例假设当前批次为已成功发布的 `$next`，未产生新写入。

```sh
"$migrate" rollback "$dst" "$next" /work/rollback --base "$pin" --expect "$final" &&
  "$migrate" verify "$dst/ready/files" /work/rollback
```

`rollback` 仅在旧批次与当前批次都匹配可信摘要时创建旧内容的独立副本，成功返回 `rollback_ready`。工具不改写任何现存批次，也不切换宿主指针。若发生新增写入，先独立保存并核对差异，由宿主合并处理。工具无法检测存放在两批次目录之外的写入。

## 兼容与限制

- 支持 DOCX、XLSX、PPTX、PDF、Markdown（.md、.markdown），扩展名忽略 ASCII 大小写。HTML、HTM、TXT、XLS、CSV、TSV、ODS 以及其他扩展名统一报告 `unsupported_format`。先在来源系统另行导出受支持格式，再按新批次核对。
- 单文件上限 20 MiB，批次最多 4,096 个文件和目录条目，最深 32 层。空批次、链接、特殊文件、非法名称及 SDK 拒绝的文档均阻断。需按批次分开已知的 Office 文件与其他文件，隐藏文件同样受检查。
- 目标不允许覆盖已有文件或合并不完整的批次。中断后只有 `.pending` 的目录不得用于切换，应保留用于排查并改用新目录。来源目录及批次父目录须在整个运行期间禁止其他写入或路径替换。目录重命名保证一次公开整批结果，尚无断电、网络文件系统和对抗外部并发改名的保证。
- 工具不复制原始文件 ACL、扩展属性或时间戳。只读重开与字节相同无法证明编辑、打印等全部能力兼容。

在仓库根目录运行 `python3 -B scripts/test_aster_migration.py --binary target/bin/koffice-migrate` 可在临时目录复核独立二进制。测试独立读取 OOXML 部件、Markdown 原文和 PDF 样本内容，覆盖损坏文件、过期摘要、路径别名、重复导入、丢件、清单篡改、增删改、隔离恢复及回滚时拒绝新写入。在 POSIX 系统还限制子进程文件大小，验证真实写入失败不会发布半批文件。
