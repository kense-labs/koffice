# KOffice 直接命令、文档编辑与协作互通

2026-12-27 于 macOS 27.2 arm64、K v0.9.2（runtime 2cc3ef25422c）本地执行。KOffice 基于当前工作区 6fcbfc5 及其未提交变更。所有双端测试都用合成文件和隔离副本。[调用示例](../../../cli.md)和[兼容范围](../../../aster-replacement.md#cli-复验)说明面向使用者的接口。

## 变更与复现

- `koffice <命令>` 和既有独立程序共用 K + kcli 的命令树、帮助、参数校验和分派。没有增加 `koffice cli` 层。命令层解析参数并组装回执，文档领域处理路径、编辑及检查，OPC 层管理包和关系。四份指南和一份参考页在构建时嵌入，`skills path` 只返回与嵌入版本一致的配套资料。
- DOCX 的 `get`、`query`、`find` 和替换共用段落内的文本片段顺序。原先遇到修订标记可能替换下一个片段。XLSX 曾漏计在行上声明前缀的共享字符串引用，修改 A1 会改到 B1。回归覆盖局部命名空间、同名扩展和未选中内容。三种格式的文字替换共享 Unicode 匹配、捕获和计数。
- `set --find '\w+' --regex --occurrence 1 --replace EDIT` 在“中文 1”上曾改到数字。现按 Unicode 16 选择“中文”。`python3 -B scripts/generate_regex_classes.py <regex-syntax-0.8.11 源目录>` 从本机 Aster 锁定的三份字符表生成 K 字节模式，核对输入 SHA-256，对每个 Unicode 标量检查正集和补集。K 编译和运行不需要该源码。验证了全角数字、不间断空格、跨字节捕获、点号范围及无效表达式拒绝。
- 工作表移动保持局部名称和标签索引，复制保留可见性并按元素边界更新内容类型与关系。无序号移动到末尾时原先可能误报未变，现按实际顺序返回 `changed`。无变化时保留压缩字节。工作表级筛选和表格筛选分开处理。
- 演示文稿按真实关系定位幻灯片。表格增加行列、调整列宽、交换、复制和移动后重读网格。跨行合并溢出及会误改扩展节点的写入在提交前失败。种子 530006 暴露了 6465078 EMU 到厘米的四位小数舍入差异，修复后重跑同一批种子。
- Yjs 快照中的高编号客户端可能引用尚未载入的低编号客户端锚点。旧更新重投后曾丢失已替换的文字。现在按依赖整合项目，再应用删除集合。复测覆盖旧更新重投、只有删除集合的更新、再写入、检查点和重开。

## 构建标识

| 文件 | SHA-256 |
| --- | --- |
| `k.lock` | `a79d3766414427646fb1fff0d510870dec6a30561d5e365eef2ddde5518c28c7` |
| `target/bin/koffice` | `b6173f2a1b1e94297d116579c04d49a981aa7d1c0920e480a05dfa3366d48b05` |
| `target/bin/koffice-cli` | `93c48674acafbb275d01313b92a754454076b809d201b002c6a8f8684ee0ade6` |
| `../../aster/target/debug/aster-office` | `e666bc5e1f4045d901135a3703300d1ace1b35d33827d7951ad6eab7425f5c1e` |

原版程序来自已有的本地调试构建。首次验收时 Aster HEAD 为 7967a12b2，长测期间外部更新至 575fcd6bf。两个时点的检查结果一致，参考程序摘要未变。运行 `git -C ../../aster diff --exit-code a24ecc6ea HEAD -- crates/office packages/office` 返回 0，`git -C ../../aster status --porcelain -- crates/office packages/office` 无输出。此检查只覆盖两个源码目录，无法证明调试二进制的构建来源。

## 正式构建的检查

| 命令 | 实测结果 |
| --- | --- |
| `just lock`、`just build`、`just sdk-build`、`just gate-contract` | 离线锁通过。四个程序、SDK preview.6 和 60 个 C 函数构建成功 |
| `just gate-boundaries`、`just gate-pure-k` | 依赖方向检查 256 个 K 文件，纯 K 检查 265 个源码文件和 4 个程序，均通过 |
| `just gate-unit` | 最终锁上 437 项 K 编译测试全部通过，0 失败，报告中的锁摘要与当前文件相同 |
| `just gate-aster-contract` | 6 组共 33 项测试通过 |
| `just enterprise-cli` | 命令发现 14 项、两个入口各 4 项参数核对、文本范围 4 项、预览服务 3 项、工作表 29 项通过。另完成原版双端脚本、CLI、MCP 和安装验证 |
| `python3 -B scripts/aster_cli_contract.py --summary` | 54 个命令、400 组命令选项，全局缺失 0。按原登记范围 33 个命令的 319 组选项具备部分独立样本，81 组仍缺独立预期 |
| `KOFFICE_CLI=target/bin/koffice python3 -B tests/test_cli_argument_parity.py` | 67 个别名、62 个开关及 338 个带值选项通过。主程序曾在 `--version` 和 `-V` 上多返回应用信息，统一处理后复测通过 |
| `python3 -B scripts/test_aster_cli_native.py --cli target/bin/koffice --aster ../../aster/target/debug/aster-office` | 两端各 424 次调用和 1059 条断言通过，再比较标准化结果。独立入口在 `enterprise-cli` 复测相同数量。`tests/test_aster_cli_values.py` 另有 31 次调用、85 条断言 |
| `python3 -B scripts/test_aster_annotations.py --cli target/bin/koffice` | 6 组交叉读写，248 次调用、304 条断言，含 38 次预期拒绝 |
| `python3 -B scripts/test_aster_shapes.py --cli target/bin/koffice` | 83 次调用、123 条断言，含 26 次预期拒绝 |
| `python3 -B scripts/test_aster_replica.py --cli target/bin/koffice` | KOffice 52 次、Aster 54 次调用，158 条断言，13 次过期向量拒绝后文件未变 |
| `python3 -B scripts/test_aster_session.py --cli target/bin/koffice` | 两个 POSIX 进程，18 次命令、26 条记录、2 次更新和 79 条断言通过 |
| `just gate-collaboration`、`just gate-ab-cli-mcp` | 31 项进程测试、五种格式房间、TLS、选定 ABBA 交叉读写、23 个 MCP 工具和 Yjs v1 互通通过 |
| `just gate-e2e`、`just gate-compat` | 7 项文本检查、102 份样例、11 条桌面脚本流程、实时 WebSocket 同步和安装兼容检查通过 |
| `just gate-aster-migration`、`just gate-aster-pilot` | 五种格式 6 个合成文件通过迁移检查，DOCX 和 XLSX 通过 K/C 协作、重新批准、重启和原版重开 |
| `just gate-bombadil-sdk`、`just gate-bombadil-formats` | 两个 SDK 会话生成和回放各 10000 步。另对五种格式交错执行 10000 步并回放，3 项相关测试通过 |
| `just gate-room-drafts`、`just gate-bombadil-drafts` | 离线草稿、冲突副本、重启重试及 64 步 C/TLS 操作和 64 步回放通过 |
| `just gate-perf` | 10 万个单元格和 1 万条公式用时 126 ms，1280 × 800 抗锯齿帧用时 236 ms，门槛通过 |
| `just bombadil-headless` | 57 种操作，114 步生成与 114 步回放，5 项测试通过。此项仅供诊断 |
| `just gate-bombadil-markdown` | 234 条 Markdown 桌面脚本流程、回放和反例通过，相关 4 项测试通过 |

在临时目录用 `target/bin/koffice` 执行本轮 [CLI 文档](../../../cli.md)新增的 41 条 shell 示例。逐条核对退出码和 JSON 成功标记，并核对替换文本、筛选结果、表格列顺序、回放计数与文件输出。另执行 `assets/skills` 内 26 条命令，四个指南目录分别通过 skill-creator 的 `quick_validate.py`。以上两组由本次工作区的临时驱动执行。可持续复验的命令收录在 `just enterprise-cli` 和 `just gate-collaboration` 中。

通过 `scripts/desktop_package.py` 的 `inputs()` 确认 33 个输入文件存在，核对 SDK 中 5 个指南与参考文件及字符表许可。只将两个程序和指南复制到含空格和中文的临时目录，在另一个工作目录分别执行 `skills path`、`list`、`get`、`manifest` 共 20 次，核对路径、正文和摘要。没有构建或验证正式发行档案。

## 交叉读写长测

为避免重建替换运行中的程序，长测使用按字节复制的本地程序。每次对比均使用上述原版程序。下列正式构建的命令可直接使用同一摘要的 `target/bin/koffice` 重现。按时长的运行在到达指定时长后结束当前轮，机器负载会影响完成的轮数。

| 命令 | 正式构建的结果 |
| --- | --- |
| `python3 -B scripts/test_aster_conditional.py --cli target/bin/koffice --seed 20261227 --seconds 9600` | 9600.22 秒，2964 轮，各 23712 次添加、修改和删除，共 71136 次。每步由另一端读取并核对 XML 和差异样式 |
| `python3 -B scripts/test_aster_tables.py --cli target/bin/koffice --seed 20261227 --count 500` | 2475.77 秒，500 轮，1000 次添加、3000 次修改、1000 次删除。核对元数据、列、筛选、选择器、工作表和关系 |
| `python3 -B scripts/test_aster_slide_tables.py --cli target/bin/koffice --seed 20261227 --count 500` | 678.04 秒，500 轮，各 1500 次添加、修改和删除，各 500 次移动、交换和复制。核对网格、读回和无关部件 |
| `python3 -B scripts/test_aster_validation.py --cli target/bin/koffice --seed 20261227 --cycles 100` | 100 轮，共 2100 次观察 |
| `python3 -B scripts/test_aster_cell_styles.py --cli target/bin/koffice --seed 20261227 --steps 64 --ranges --seconds 900` | 902.68 秒，34 轮，单格 1462、范围 476、合并 136、预期拒绝 102 |

下表仅列开发中的三个快照。每个 SHA-256 仅归属其所在行。脚本相同，分别指定 `--cli` 为对应快照。

| 脚本及参数 | 快照 SHA-256 | 结果 |
| --- | --- | --- |
| `test_aster_conditional.py --seed 430000 --seconds 18000` | `cff0bcc1dd271439a3dc5aa2fc5f85519add36eb02f80c3fba653ad913f72008` | 18000.97 秒，6431 轮，各 51448 次增改删，共 154344 次 |
| `test_aster_tables.py --seed 510000 --count 500` | `acfba80a7d8a1ea7815e2083507f8ab1d48ab38f46631978e201e884b77b69ca` | 2106.16 秒，500 轮，5000 次变更 |
| `test_aster_slide_tables.py --seed 530000 --count 500` | `18ee7910c0e69f0ec6866160ca09d1f504d92939daf3d8aa21bc1dca01905097` | 修正舍入后 809.18 秒，500 轮，6000 次变更 |

五小时开发快照的 Python 日志含完整的最终轮统计，独立复核了全部记录和两端二进制摘要。其外层 zsh 在命令返回后试图给只读变量 `status` 赋值，退出 1，未保留 Python 退出码。该行只报告可从日志确认的观察数。正式构建的五组脚本均返回 0。

## 未通过和仅供诊断的检查

- `just baseline-check` 发现 Aster HEAD 偏离冻结版本 a24ecc6ea。`python3 -B scripts/aster_functional.py` 和 `python3 -B scripts/gate_aster.py --report-only` 都在版本检查处退出 2。未生成本轮功能验收通过结论。
- `just gate-formal` 在核对 TLA+ 清单时退出 1。`verification/tla/ControlledDraftLease.tla` 和 `.cfg` 存在于工作区，未列入 `verification/models.lock`。已登记文件没有缺失，现有散列一致。没有改动此锁或冻结基线。
- `just gate-sdk` 在冻结的 `preview2-host --smoke` 超过 60 秒。用当前 SDK 的隔离副本再次复现，第 3 秒、第 33 秒合计 347 次主线程采样停在 AppKit 事件循环。未确定未唤醒的具体原因。`just gate-native-e2e` 使用本检出新建的 `target/bin/koffice` 和单独构建的 AppKit 测试程序，未取得可见的焦点窗口。需在可聚焦的已登录 macOS 会话串行复验。未用无窗口结果替代原生门槛。
- `just gate-visual-parity` 读取已有的审核参考帧。5 种编辑器各 56 帧，共 280 帧全部比较，0 帧完全相同，0 缺图，0 比较错误，共计 13370894 个像素不同。区域差异较大的是文档和工作表功能区、演示文稿画布、Markdown 编辑区和 PDF 工具栏。区域可能重叠，不能把区域计数相加。
- `just enterprise-markdown` 诊断了 234 个场景，`just aster-journeys` 诊断了另 44 个场景。后者 213 条断言中有 50 条投影比较，0 处不符，163 条未测。两份诊断报告的完整场景数均为 0。
- `git diff --check` 只报告由 `just lock` 生成的 `k.lock` 里 25 行行末制表符。保留编译器生成的格式。`git diff --check -- . ':!k.lock'` 通过。

## Explicitly not claimed

- 没有证明 KOffice 已完整替代 Aster Office，或已有发行、企业验收和装机升级资格。未签名、未公证、未发布，也没有测试 Windows 或 Linux 原生行为。
- 参数表完整不代表所有参数组合、默认值、错误码和响应字段相同。原静态目录未登记的独立脚本不会提升覆盖率。HTML、SVG、批注、图片和表格的抽样结果不能证明版面一致。浏览器截图未启用。
- 复制带独立关系或局部名称的工作表、破坏合并网格的表格编辑、无法从空白模板完整重建的 `dump` 会被拒绝。不同程序的空白文件未承诺可互换。复杂正则、所有命名空间扩展、全部公式与格式没有完整等价证明。
- 协作验证限本地单写者和所测协议。实时 `collab session` 使用 POSIX JSONL。缺失或循环锚点会被拒绝。过期向量在 KOffice 返回 `state_vector_drift`，原版返回 `stale_state`。Markdown 正文在 KOffice 是字符串，原版封装在对象中。检查点与退出的序列计数有差异。未证明分布式恢复、在线身份管理或任意乱序更新收敛。
