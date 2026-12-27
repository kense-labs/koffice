# KOffice 与 Aster Office 的 81 项 CLI 选项对读

从 [KOffice CLI 使用指南](cli.md) 开始调用。下面的表格适合查参数、编写自动化脚本和复核兼容性。命令列省略了可执行文件名。多词命令要分开传参，例如 `koffice collab help --json`。同一行并列的选项可以对应不同用例，互斥选项要分别调用。

`scripts/aster_cli_contract.py` 静态提取参考命令及其选项。每条命令的 `optionsWithoutIndependentOracle` 是它的 `options` 减去已登记的 `independentSamples`。本次清单共 54 条命令、400 个命令与选项组合，原先缺少登记的 81 项现已全部接入双端检查。相同选项出现在两条命令中计两项。静态清单只记录测试来源，运行结果以当次执行为准。

- 非协作部分有 13 条命令、20 项。
- 协作部分有 12 条命令、61 项。既有双端脚本覆盖 49 项，其中包括 Unix 会话脚本实际传入的名称、轮询、超时和 JSON 四项。`collab_options` 补充 6 项，`collab_watch` 对读其余 6 项。
- 这里的覆盖表示用例实际给两端 CLI 传入了对应参数，并检查了响应或落盘结果。它包括预期失败用例。身份参数通常成组传递，不能据此推断所有参数组合、权限或格式都已验证。MCP 调用和仅运行 KOffice 的测试不单独计入双端 CLI 覆盖。本文不改变验收规则，也不代表整套门禁通过。

## 如何复现

在 KOffice 仓库根目录使用已构建的 `target/bin/koffice`。准备匹配基线的 Aster 源码和 `aster-office` 程序。需要指定位置时，分别设置 `KOFFICE_ASTER_BASELINE` 和 `KOFFICE_ASTER_OFFICE_BIN`。核对 `collab watch` 前请确认[参考程序的构建方式](evidence/office/2026-12-27-aster-baseline/OUTCOME.md#协作监听的构建差异)。技能用例需要两端各自安装的技能文件。预览监听需要本机回环端口。会话流测试使用 POSIX 管道。

表中脚本名是 `scripts/test_aster_名称.py` 的简称。例如只复核检查点和离开回执时，执行 `python3 -B scripts/test_aster_collab_checkpoint.py --cli target/bin/koffice`。也可以在 POSIX 环境中逐个运行下列脚本，保留程序摘要、退出码和脚本计数。

```sh
set -e
python3 -B scripts/aster_cli_contract.py --summary
for name in discovery skill_assets filter_sort word_parts replay preview_contract \
            replica clients collab_state collab_sync collab_contract collab_checkpoint \
            collab_options session session_origin collab_watch
do
  python3 -B "scripts/test_aster_${name}.py" --cli target/bin/koffice
done
```

## 非协作命令

### 发现命令与技能（9 项）

| 命令 | 选项 | 对读脚本 | 调用与核对 |
|---|---|---|---|
| `help` | `--json` | `discovery` | Aster 提供命令组，KOffice 返回 kcli 命令目录。按名称查找描述，避免按数组下标映射两端。 |
| `native help` | `--json` | `discovery` | 核对参考端的 29 个命令名、可用格式、文本替换模式、运行依赖和批处理原子性。 |
| `version` | `--json` | `discovery` | 各端版本非空，分别与本端的 `-V` 和 `--version` 对照。 |
| `skills help` | `--json` | `discovery` | 比对技能子命令，核对默认技能与本端列表首项。 |
| `skills list` | `--json` | `discovery`、`skill_assets` | Aster 的 `data` 是数组，KOffice 使用 `data.skills`。取列表中的实际名称。 |
| `skills path` | `--json` | `skill_assets` | 不传名称取得根目录，传名称取得技能目录。核对其中的 `SKILL.md` 与列表路径。 |
| `skills manifest` | `--json` | `skill_assets` | 用安装文件重算正文与参考文件的字节数、SHA-256 和参考文件顺序。 |
| `skills get` | `--json` | `skill_assets` | 默认 `full=false`，正文与本端 UTF-8 文件一致。有效但未知的名称返回 `use.office.skill_not_found`。 |
| `skills get` | `--full` | `skill_assets` | 展开按清单排序的参考文件。两端的技能内容和 Markdown 分隔标题随发行包变化。 |

### 文档写入和回放（6 项）

| 命令 | 选项 | 对读脚本 | 调用与核对 |
|---|---|---|---|
| `add` | `--clear-filters` | `filter_sort` | 在创建表格或自动筛选时，两端都拒绝并返回 `use.cli.invalid_usage`，原文件和目标未改变。清除已有筛选要对相应节点使用 `set`。 |
| `add-part` | `--type` | `word_parts` | 在多节 DOCX 的根路径 `/` 用 `HEADER`、`FOOTER` 新增页眉、页脚，核对关系、内容类型和重新打开后的路径。不要从部件文件名推断节点序号。 |
| `add-part` | `--output` | `word_parts` | 独立输出副本，覆盖含空格和中文的文件名，核对原件、既有分节和无关部件。 |
| `add-part` | `--json` | `word_parts` | 核对 `createdPart`、`outputPath`、`inPlace`，用实际输出重算 `revision` 的长度和摘要。 |
| `dump` | `--output` | `replay` | 从根路径 `/` 导出，在相同的起始模板上用另一端 `batch` 回放，逐个比较包内部件。 |
| `dump` | `--json` | `replay` | 回执中的 `bytes` 等于导出文件长度。另行解析并比较导出 JSON，核对输入未变。 |

回放检查针对脚本内可导出的 DOCX、XLSX、PPTX 场景。两端默认 Word 模板的初始空段落不同。逐部件相等不能推出 ZIP 容器字节相等。

### 文档预览（4 个监听选项和 1 个截图选项）

| 命令 | 选项 | 对读脚本 | 调用与核对 |
|---|---|---|---|
| `view` | `--timeout-ms` | `preview_contract` | 用于 `png`、`screenshot`，取值 1–120000 毫秒。核对越界、错误格式和已有输出。文本视图拒绝该选项。 |
| `watch` | `--json` | `preview_contract` | 从启动回执取得地址，实际请求预览并检查文件变化后的状态和内容摘要。 |
| `watch` | `--port` | `preview_contract` | 传 0 由系统分配回环端口。两端都拒绝 `-0` 和 65536。 |
| `watch` | `--poll-ms` | `preview_contract` | 默认 250 毫秒，实际以 50 毫秒轮询。拒绝 49 和 10001。 |
| `watch` | `--timeout-ms` | `preview_contract` | 检查 25 毫秒有限运行及 12000 毫秒监听，拒绝 0 和 86400001。 |

成功生成 PNG 和 1 毫秒实际超时仅在 KOffice 原生渲染路径验证。对照脚本没有启动 Aster 浏览器，也没有比较截图像素。详见[桌面预览说明](desktop-preview.md)。

## 协作命令

以下用例操作本地副本。读取、保存和重试的详细说明见[协作指南](collaboration.md)。表中标为“补充”的 6 项包括 4 个状态向量条件和 2 个会话元数据选项。名称、轮询、超时和 JSON 在原有会话测试中已传入，新增脚本也验证了实际超时和接收方看到的在线状态。

### 初始化、读取和查找（7 项）

| 命令 | 选项 | 对读脚本 | 调用与核对 |
|---|---|---|---|
| `collab help` | `--json` | `discovery` | 对照 `formats`、`modes`、`encoding`、`syncProtocol`。 |
| `collab create` | `--operation-id` | `collab_state` | 为创建分配操作编号，检查新副本的身份和向量。创建空副本后，部分结构化操作仍需要初始化数据。 |
| `collab join` | `--operation-id` | `replica`、`collab_state` | 用真实 Yjs 快照加入，重新读取清单、内容和状态向量。 |
| `collab read` | `--json` | `replica`、`collab_sync` | Markdown 默认正文在 KOffice 的 `data.content`，在 Aster 的 `data.content.source`。KOffice 读取表格结构时加 `--projection`。 |
| `collab find` | `--find` | `replica` | 查找含重复中文和 emoji 的 Markdown，按 UTF-16 单元解释 `indexUtf16`。 |
| `collab find` | `--limit` | `replica` | 分别传 1、2、3，核对返回条数、总数和 `truncated`。 |
| `collab find` | `--json` | `replica` | 比较整个 `data`，包括 `result.matches` 中的偏移与顺序。 |

### 写入、同步和版本条件（26 项）

先从目标副本取得状态向量。内联条件传 Base64，文件条件传解码后的 Yjs v1 原始字节。两种条件互斥。遇到过期向量要重读副本并检查内容，KOffice 报 `office.collaboration.state_vector_drift`，Aster 报 `office.collaboration.stale_state`。只有被拒绝且未落盘的尝试才可在修正条件后沿用该编号。重试已经成功的操作要保持原请求和前置条件。

| 命令 | 选项 | 对读脚本 | 调用与核对 |
|---|---|---|---|
| `collab mutate` | `--actor-id` `--artifact-id` `--kind` `--mode` | `collab_contract`、`replica` | 传递主体、文档、类型和权限，检查授权、拒绝时副本未变以及写后读回。 |
| `collab mutate` | `--operation-id` `--json` | `collab_contract` | 同一操作经 CLI 和 MCP 重试，核对去重、序号和原增量摘要。 |
| `collab mutate` | `--mutation` | `collab_contract` | 传入单个 JSON 参数。核对单元格写入、无变化写入和操作冲突。 |
| `collab mutate` | `--mutation-input` | `replica` | 从 UTF-8 JSON 文件读取 Markdown 替换请求，另一端接收更新后核对内容。两种变更输入只选一种。 |
| `collab mutate` | `--if-state-vector` | `collab_contract` | 核对正常条件写入、旧向量拒绝与已提交操作的重试。 |
| `collab mutate` | `--if-state-vector-input` | `replica` | 用过期二进制条件验证拒绝，再用当前向量完成替换。 |
| `collab apply` | `--actor-id` `--artifact-id` `--kind` `--mode` | `collab_sync`、`clients` | 以本地副本身份接收对端增量，核对权限和范围。接收同步的权限与主动编辑的权限分开验证。 |
| `collab apply` | `--input` | `replica` | 应用 Yjs 更新原始字节，包括只有删除集合的更新。向量相同也可能有正文变化。 |
| `collab apply` | `--operation-id` `--json` | `collab_sync` | 检查去重、实际变更、增量及向量摘要。 |
| `collab apply` | `--if-state-vector` | `replica`、`collab_sync` | 分别核对过期拒绝、当前向量写入和相同请求重试。 |
| `collab apply` | `--if-state-vector-input` | `collab_options` | 补充。先拒绝旧向量，再用当前向量和原操作编号接收更新。 |
| `collab handle-message` | `--actor-id` `--artifact-id` `--kind` `--mode` | `collab_sync` | 写入型 SyncStep2、Update 使用完整身份。只读的 SyncStep1 握手不传写入身份。 |
| `collab handle-message` | `--operation-id` | `collab_sync` | 校验 `apply` 子回执，再经 MCP 重试，核对实际只应用一次。 |
| `collab handle-message` | `--if-state-vector` `--if-state-vector-input` | `collab_options` | 补充。用两条独立的 Update 帧分别测内联和文件条件，比较失败前后存储字节以及成功后的正文。 |

### 检查点和离开（16 项）

`collab_checkpoint` 用同一副本执行检查点、编辑、离开和后续检查点，再从 CLI 和 MCP 重试早先的操作。重试的 `sequence` 指向原操作，状态向量和摘要反映当前副本。测试核对重试前后内容，并检查 KOffice 副本文件未被替换、修改时间未变。KOffice 创建检查点和离开会推进本地序号，Aster 的这两步沿用更新序号。

| 命令 | 选项 | 对读脚本 | 调用与核对 |
|---|---|---|---|
| `collab checkpoint` | `--actor-id` `--artifact-id` `--kind` `--mode` | `replica`、`collab_sync` | 使用本地副本身份，检查完整请求和身份不符的拒绝。 |
| `collab checkpoint` | `--operation-id` `--json` | `collab_checkpoint` | 核对操作编号、去重、原序号及最新向量。KOffice 的 `action` 是 `checkpoint`，Aster 是 `checkpointed`。 |
| `collab checkpoint` | `--if-state-vector` | `collab_contract` | 经 MCP 提交检查点，再从 CLI 带相同内联向量重试。 |
| `collab checkpoint` | `--if-state-vector-input` | `replica` | 旧条件不写盘，当前条件成功后重新检查副本。 |
| `collab leave` | `--actor-id` `--artifact-id` `--kind` `--mode` | `replica`、`collab_sync` | 检查指定主体和副本身份，离开后仍能读取已保存内容。 |
| `collab leave` | `--operation-id` `--json` | `replica`、`collab_checkpoint` | 离开后 KOffice 的 `live` 为 false，`action` 是 `leave`，Aster 是 `left`。 |
| `collab leave` | `--if-state-vector` | `replica` | 直接比较旧条件拒绝与当前条件成功后的状态。 |
| `collab leave` | `--if-state-vector-input` | `collab_options` | 补充。传入二进制向量，核对过期拒绝、成功离开和读回。 |

KOffice 的这两种回执保留 `live`、`replayed`，同时提供 `operationId`、`duplicate`、`stateVector`、`stateVectorBase64` 和 `stateVectorSha256`。摘要按解码后的向量计算。不要依赖 Aster 特有的 `compactedUpdates`。

### 会话（6 项）

| 命令 | 选项 | 对读脚本 | 调用与核对 |
|---|---|---|---|
| `collab session` | `--actor-name` | `session`、`collab_options` | 开启在线状态，核对实际接收方看到的名称和断开后的移除。 |
| `collab session` | `--actor-color` `--actor-avatar-url` | `collab_options` | 补充。随名称传入，两端分别接收对方的在线状态帧。只传颜色或头像会被拒绝。 |
| `collab session` | `--poll-ms` | `session`、`collab_options` | 显式传 50 毫秒，验证启动记录和真实会话。拒绝 49。 |
| `collab session` | `--timeout-ms` | `session`、`collab_options` | 保持输入打开，200 毫秒后读取 `complete` 的 `timeout` 原因。收到结束记录后关闭输入再等待进程退出。 |
| `collab session` | `--json` | `session`、`session_origin` | 流式模式每行解析一个对象，区分握手、收件回执、转发和结束。检查原始更新字节和独立监听进程收到的身份。 |

仅传 `collab session <副本> --json` 时，KOffice 保留单次快照，Aster 默认流式。需要双向通信时显式加 `--poll-ms 50`。KOffice 会话写入要求 `edit` 权限，`view`、`comment`、`suggest` 不接受写入。Aster 在这三种权限下仍可接收对端同步。不要通过更换来源身份提升本地权限。

`session_origin` 单独对照入站和转发。参考端的 `update` 可带 `origin`，外层操作人仍是本地副本主体。重用编号却更改来源应拒绝。不同编号重复相同更新应无新事件。这里的来源检查独立于参数是否被 CLI 接受。`sync-step-2` 带来源会被拒绝。需要比较来源保真时，请核对这份脚本的实际运行结果。

### 监听协作增量（6 项）

| 命令 | 选项 | 对读脚本 | 调用与核对 |
|---|---|---|---|
| `collab watch` | `--after-sequence` | `collab_watch` | 从指定副本上次完成的 `cursorSequence` 续读。流式监听省略游标时从当前序号开始。 |
| `collab watch` | `--include-updates` | `collab_watch` | 请求 `updateBase64`，检查字节、长度和摘要，再把解码后的更新交给另一端。省略时检查元数据。 |
| `collab watch` | `--json` | `collab_watch` | 流式模式按行读取 `ready`、事件和 `complete`。遇到 `reset` 要按完整快照处理。 |
| `collab watch` | `--max-events` | `collab_watch` | 先取 1 条，再从返回的游标取 3 条。即使 `currentSequence` 领先，也不要跳到该值续读。 |
| `collab watch` | `--poll-ms` | `collab_watch` | 显式传 50 毫秒，核对 `ready.pollMs`，并确认监听不改变存储。 |
| `collab watch` | `--timeout-ms` | `collab_watch` | 传 250 毫秒验证空闲超时，区分达到事件数上限和超时。 |

在 KOffice 中单独使用 `collab watch <副本> --json` 返回一次摘要。连续监听时显式传入轮询、超时、事件数上限或更新开关。KOffice 首次初始化会占用本地序号，从 0 开始读取时可能先收到 `history-compacted` 的 `reset`。游标早于可重放历史时同样可能重置。要取得重置快照请加 `--include-updates`。不要把一个副本的序号带到另一副本，也不要把重置误算成多次编辑。

监听对读完成 212 项检查和 8 次跨端回放，每个方向各回放 4 次。用例覆盖游标续读、纯删除、检查点后重置及实际内容摘要。它不验证远程服务或网络断线恢复。

## 核对表格与静态差集

下面的命令只检查本文列项。它重新计算每条命令的差集，逐对查找漏项、多项和重复项。如果清单更新，先查看差异再修订说明。

```sh
python3 -B - <<'PY'
from collections import Counter
import json
from pathlib import Path
import subprocess
import sys

report = json.loads(subprocess.check_output([sys.executable, "-B", "scripts/aster_cli_contract.py"]))
expected = Counter()
for command, row in report["commands"].items():
    missing = set(row["options"]) - set(row["independentSamples"])
    if sorted(missing) != row["optionsWithoutIndependentOracle"]:
        raise SystemExit(command)
    expected.update((command, option) for option in missing)
actual = Counter()
for line in Path("docs/aster-cli-options.md").read_text(encoding="utf-8").splitlines():
    if line.startswith("| `"):
        command, flags = line.split("|")[1:3]
        actual.update((command.strip(" `"), flag.strip("`")) for flag in flags.split())
if actual != expected:
    raise SystemExit({"missing": expected - actual, "extra": actual - expected})
for collab in (False, True):
    group = [(cmd, opt) for cmd, opt in actual if cmd.startswith("collab ") == collab]
    print("collab" if collab else "other", len({cmd for cmd, _ in group}), len(group))
PY
```

当前结果为 `other 13 20` 和 `collab 12 61`。该检查只核对列项，实际行为请运行上面的双端脚本。
