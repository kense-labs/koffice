# Bombadil 功能端到端测试

## 运行

在已登录图形会话的 Apple Silicon Mac 上，从仓库根目录运行。测试打开真实窗口，会短暂切换窗口焦点。它只向自己的窗口投递事件，测试文档、身份和房间日志都放在隔离目录中。

```sh
just build sdk-build
just gate-bombadil
just gate-bombadil-sdk
just gate-bombadil-formats
just gate-bombadil-markdown
just gate-bombadil-drafts
```

项目使用 [Bombadil 0.9.0](https://github.com/antithesishq/bombadil/releases/tag/v0.9.0) 的[外部驱动协议 v0](https://github.com/antithesishq/bombadil/blob/v0.9.0/lib/bombadil-rpc/PROTOCOL.md)。上游将此接口标记为实验性。首次运行用 curl 下载固定版本到 `target/tools`，校验 SHA-256 和版本号。也可以用 `just bombadil-install` 提前准备，或将 `KOFFICE_BOMBADIL` 指向同一官方程序的本地路径。TypeScript 规范由 Bombadil 加载，不需要单独启动浏览器、Web 服务或 npm。

`just gates` 包含这项测试以及固定样本、原生窗口、五格式协作、CLI 和 MCP 对照、单元测试、形式化验证和性能检查。像素对照是单独的诊断命令。

## 断线重连与冲突副本

`just gate-bombadil-drafts` 通过[外部驱动](../scripts/room_drafts_walk.py)连接 SDK C ABI 和本地 TLS 服务。默认生成 64 步再逐步回放，DOCX、XLSX 各四轮。每轮覆盖断线准备、同伴写入、合并、重叠冲突、损坏记录、撤权、后续写入和重试。独立读取 OOXML 内容，核对版本、日志变化及两份副本，并通过[状态约束](../verification/bombadil/drafts.ts)检测故意多出的日志记录。发布检查重读 `target/verification/bombadil-drafts/` 中的三份原始轨迹。

该检查验证本机服务和 SDK 的互操作。五格式三端真窗口长测、并发吞吐和多节点恢复各自独立验收。

## Aster Markdown 矩阵

`just gate-bombadil-markdown` 使用[独立规范](../verification/bombadil/markdown.ts)对 234 个已冻结的 ID 随机排序。[驱动](../scripts/gate_bombadil_markdown.py)以新进程打开临时文件，执行键盘、工具栏和对话框操作。故意多记一次保存须触发 `markdownSemantics`。随后执行完整走查，在另一临时目录重放，校验无重复、无遗漏，逐步操作和状态摘要一致。每轮 234 个案例共派发 2,763 个输入事件。详见[覆盖范围和原生验收缺口](markdown-coverage.md)。

## 验证范围

[操作清单](../verification/bombadil/actions.json)共 62 种。每轮由 [TypeScript 规范](../verification/bombadil/koffice.ts) 从本轮尚未执行的操作中选择下一项，生成输入并交给 [Python 驱动](../scripts/bombadil_driver.py)。第一轮输入为 0 至 4，第二轮为 5 至 9。这些值会影响文字内容、单元格位置、公式、历史版本、用户角色或测试文件。两轮共享编辑器副本和协作历史。

| 范围 | 每轮操作数 | 独立检查 |
| --- | ---: | --- |
| [五类编辑器](../scripts/bombadil_editors.py) | 16 | 在相同文件上累积编辑。保存后撤销应恢复原始字节。重做和重新打开后核对 DOCX 字符格式与批注、XLSX 公式和缓存、PPTX 页面与备注、Markdown 内容、PDF 活动对象与批注 |
| 同格式双标签 | 5 | 交错修改两份文件、撤销后新建分支、分别保存。重开核对内容、撤销栈和文件隔离 |
| [文件保护与导出](../scripts/bombadil_files.py) | 6 | 部分编辑后触发错误，验证退出码、错误原因、后续保存未执行、原件未变。另将未保存的 Markdown 和 DOCX 草稿导出为 PDF，核对文本、交叉引用及重开结果 |
| [AppKit 窗口](../scripts/bombadil_native.py) | 5 | 在五类真实编辑窗口内投递按键和适用的鼠标事件，执行撤销、重做和保存。检查落盘内容及正式版重开结果 |
| [TLS 房间](../scripts/bombadil_rooms.py) | 9 | 写入、批注、回复、解决、恢复、幂等重试、撤权、拒绝越权、断线重连。核对提交确认、日志、独立查看者和离线重开结果 |
| [CLI 与 MCP](../scripts/bombadil_protocol.py) | 9 | 创建与替换、损坏文件拒绝、协作更新、批处理失败回滚、只读会话、模板、表格和演示。按操作检查源文件摘要及错误码 |
| [SDK 嵌入](../scripts/bombadil_sdk.py) | 5 | 用 C 宿主加载已构建的动态库，逐格式挂载、分发命令、检查 RGBA 帧和落盘结果，验证旧会话输入不能写入新会话 |
| [合同与报表审批](../scripts/bombadil_review.py) | 2 | 用指定审批人完成唯一条款替换及数值与公式批处理，阻止匿名调用、错误身份和错误摘要，独立解析导出部件并核对回放时的预览内容摘要 |
| [AI 提案](../scripts/native/sdk_consumer.c) | 5 | 先拒绝未批准写入，再模拟用户拒绝、批准后撤权与重新授权。最后批准新提案，逐字节核对预览和导出，撤销重做并重新打开 |

桌面脚本由正式版 `koffice` 执行，CLI 和 MCP 使用正式版 `koffice-cli`。窗口动作使用单独编译的测试副本，只增加一个[本地 AppKit 事件源](../scripts/native/workspace_events.m)。若原生测试已运行且输入和二进制摘要一致，可复用该事件源构建。PDF 窗口场景先用脚本旋转，再通过按键添加批注。TLS 场景使用本机回环上的独立进程，跨设备网络仍需单独验证。

## 无前台窗口时的补充诊断

`just bombadil-headless` 运行上表中无需窗口焦点的 57 种操作。仍执行嵌入式 RGBA 绘制、真实文件读写、进程间 TLS 和 MCP，另存报告到 `target/verification/bombadil-headless`。诊断报告不能替代原生窗口或完整 Bombadil 验收。完整运行需解锁桌面并避免同时运行另一个需要键盘焦点的窗口测试。

## 结果与复现

每次执行会打印轨迹路径。运行结束后，`python3 scripts/test_bombadil.py` 可单独复查最近通过的轨迹，并在内存中模拟缺失、过期、错误测试范围和篡改 SDK 状态等情形。正式检查先在独立的反例测试中将真实重开结果中的脏标志改为真，要求 Bombadil 以代码 2 退出并准确报告 `savedAndReopened`。随后生成 124 步操作，并在新目录中回放 124 步，逐一比较操作、参数和功能状态。系统窗口编号和含时间信息的文件摘要不做跨运行比较，文件变更仍在每次运行内检查。

- `target/verification/bombadil/report.json` 记录当前构建、规范、样本和测试工具的摘要，列出各操作执行次数和轨迹位置。
- `run-*/walk.bin` 是生成的轨迹，`replay.bin` 是回放，`negative.bin` 是预期失败的反例。各自对应同名日志。操作超时、运行提前结束、覆盖缺失、属性失败或回放不一致都会阻断发布。
- 失败时按控制台给出的路径定位失败轨迹。以下命令可从最近一次成功报告读取路径并单独回放。诊断回放保存在新目录，不能替换验收报告。

```sh
out=target/verification/bombadil
trace=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["traces"]["walk"]["file"])' "$out/report.json")
just bombadil-replay "$out/$trace"
target/tools/bombadil-0.9.0/bombadil trace --json "$out/$trace"
```

该检查覆盖清单中的动作和生成的顺序。全部 WPS 功能、Aster 的 278 个场景以及所有可能的并发交错仍需分别跟踪。参见[覆盖清单](wps-coverage.md)。

## 长时间会话

`just gate-bombadil-sdk` 直接加载本次 SDK 共享库。使用 [独立历史模型](../scripts/sdk_walk.py) 和 [时序性质](../verification/bombadil/sdk.ts) 对照两个同时打开的 Markdown 会话。每步都比较两份文档的字节、版本、保存点、只读状态和待审提案。记录拒绝路径，并验证一次操作不能改变另一个会话。先注入一次虚假的跨会话版本变化，要求首步出现 isolatedTransitions 反例。正常测试再执行 10000 步并回放相同序列，核对完整动作和状态的摘要。

双会话共覆盖 16 类动作，包括后台批量编辑 `asyncBatch`、发布前取消 `asyncCancel` 和存储冲突 `saveConflict`。驱动逐步读取实际外部版本，检查冲突后保留本地草稿，后台任务完成时核对是否只发布一次。该回放使用模型中的存储版本，真实条件写入另由[运行时测试](../scripts/test_sdk_runtime.py)覆盖。

可用 `just gate-bombadil-sdk 100000` 扩大操作量。轨迹、日志和报告位于 `target/verification/bombadil-sdk`。此测试重点是长生命周期和状态转换。五种格式、窗口、协作和协议另由上表的 62 种操作覆盖。

### 五格式并行打开

`just gate-bombadil-formats` 通过 [TypeScript 规范](../verification/bombadil/formats.ts) 交错调度五份已打开的文档。[驱动](../scripts/sdk_formats.py) 轮换真实 SDK 验收样本，并在每一步验证另外四个文档的内容与状态。每种格式每轮各执行一次指定审批人提案、提交、撤销、重做及保存重开。输入文本、位置和页面旋转角度随生成值变化。检查导出的字节和 XML、PDF 增量修订或 Markdown 内容。撤销要恢复原始字节，重做要恢复审批时预览的字节。

默认每种格式 400 轮，总计生成 10,000 步并独立回放 10,000 步。运行 `just gate-bombadil-formats 4000` 可扩大到合计十万步。报告在 `target/verification/bombadil-formats`。[验收器](../scripts/gate_bombadil_formats.py) 逐步核对状态迁移及回放摘要，先注入一次跨会话版本污染，必须触发 isolatedFormats 反例。本检查使用单线程交错调度，多用户并发另由协作测试验证。
