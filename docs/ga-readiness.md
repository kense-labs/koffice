# 企业 GA 验收矩阵

当前状态为 **阻断**。企业构建、平台原生验收和企业私有部署的签发方尚未配置。已有开发预览、集成包和本地门禁结果仍按各自范围使用。

[2026-12-28 最新复验](evidence/office/2026-12-28-sheet-print/README.md)记录桌面、SDK、形式化与签发缺口。可对照[此前的基线检查](evidence/office/2026-12-27-aster-baseline/RECHECK.md)。

## 检查与看板

从仓库根目录调用以下脚本。工具按脚本位置解析仓库，也可从其他目录用绝对路径启动。

```sh
python3 scripts/test_ga.py
python3 scripts/gate_ga.py --report-only
python3 scripts/gate_ga.py
```

第二条命令原子更新 `target/verification/ga/report.json`，显示各 ID 的必需范围、已核对的证据与缺口。该文件固定标记 `gate=ga-readiness`、`diagnostic_only=true` 和 `ok=false`。命令成功仅说明看板生成成功。

正式检查用第三条命令。它只读原始证据，不读取看板，不构建、不联网、不签发凭证。退出码 0 表示所有要求均通过，1 表示仍有缺口或证据无效，2 表示输入清单或检查环境异常。发布流程应在受保护的同一源码和产物快照上重新执行正式检查，并保留原有构建、程序测试、形式化验证和发布检查。

## 覆盖范围

| 来源 | ID 前缀 | 项数 | 验收范围 |
| --- | --- | ---: | --- |
| [冻结的 Aster Office 清单](../verification/baseline/office.json) | `scenario.<suite>.<case>` | 278 | 每端逐项 |
| 同一清单的命令、工具 | `cli.`、`mcp.` | 29 + 23 | 每端逐项 |
| [WPS 核心域](wps-coverage.md) | `wps.` | 17 | 每端逐项 |
| [SDK 与交付](sdk-ga.md) | `sdk.` | 10 | 每端逐项 |
| 私有部署、协作、容量、恢复、客户试点和支持 | `enterprise.` | 8 | 企业独立验收 |

共 365 项。macOS、Windows、Linux 各需 357 份凭据，另需 8 份企业凭据，合计 1079 份。先打通 macOS，其他两端仍需独立验收。Bombadil 操作数、截图、像素对照、无窗口运行、测试名称与汇总通过标志均不能抵扣缺口。

前三类自动化清单从 `office.json` 动态展开。补充范围在 [requirements.json](../verification/ga/requirements.json) 按稳定 ID 维护。变更需评审范围、测试和数量，并同步更新 `gate_ga.py` 中对应的规范 JSON 摘要及测试。不能通过删项减少缺口。

## 责任与进度

[测试映射](../verification/ga/coverage.json)按 ID 或尾部通配符把每个需求分给一个主责团队。零个或多个负责人、无匹配的规则、缺失的测试文件都会阻断检查。团队可在 `partial_tests` 登记现有部分覆盖，在 `bindings` 内按完整 ID 登记验收测试与独立预期。新增映射需独立评审后纳入同一源码快照。

看板的 `matrix` 逐项列出主责团队 `owner`、局部用例 `partial_tests`、完整验收约定 `binding`、各端进度 `stage` 和所缺凭据 `missing`。`progress` 汇总每个范围的分布。控制台将不同平台进度不一致的项目记为 `mixed`。任何状态都不代表单项功能的完成百分比。

| 状态 | 判定条件 |
|---|---|
| `unmapped` | 尚无登记的用例 |
| `partial` | 有相关测试源代码，未形成完整测试与预期的约定。该状态不代表已在各端执行 |
| `mapped` | 已登记测试及独立预期，等待候选包观测 |
| `observed` | 看板已复核本次候选的原始观测，缺少有效签发索引。正式检查仍计缺口 |
| `verified` | 当前签发索引、候选包、测试、观测和预期均通过检查 |

固定断言使用 `{"name":"断言名","expected":{"paragraphs":4}}` 一类结构化预期。门禁按规范 JSON 精确比较观测，拒绝只含状态标志的预期。所有列入量化规则、原生回放及形式化检查的需求，首项断言必须使用 `{"name":"断言名","rule":"完整需求 ID"}`。规则由验收脚本执行。后续断言仍按固定预期处理。签发方不能替换测试脚本、声明预期摘要或删减断言。

[固定功能目录](../verification/baseline/functional.json)包含 278 个场景的 4,757 个具名步骤和 867 条显式断言，以及 54 个命令入口、400 组命令选项、13 种扩展名和 18 个模板。可用 `python3 -B scripts/aster_catalog.py --offline` 核对目录，去掉 `--offline` 会使用只读参考库重新提取 ID。[本机功能检查](aster-replacement.md#独立功能检查)和企业签发检查使用同一套规则。

- 每个场景在 `bindings` 中逐项登记原断言 ID，顺序与目录一致。执行轨迹的 `steps` 与原步骤 ID 逐项相等，`driver=native` 且 `real_window=true`。脚本走查与部分映射单独报告。
- `wps.automation` 要求每个命令及每组选项都登记成功和拒绝的独立预期。断言名形如 `cli/sort/valid`、`cli/sort --header/invalid`。预期包含从子命令开始的 `argv` 数组、整数 `exit`、结构化 `result` 和文件等副作用 `effects`。成功退出码为 0，拒绝为非零。此处检查的是最低覆盖范围，仍须审阅语义、参数组合、错误和副作用。
- `wps.desktop` 逐项登记 `template/<ID>`，`wps.preservation` 逐项登记 `extension/<扩展名>`。记录目录中的 `surface` 与结构化的 `before`、`after`、`independent_reopen`。前后内容必须不同，独立重开必须与保存结果相同。
- `wps.interchange` 仅接收[现场聚合记录](onsite-corpus.md)，不外发客户样本、文件路径或逐件摘要。现场审核人负责核实授权、真实性及重开程序独立性。

可用 `python3 scripts/enterprise_mcp.py` 在隔离的 HOME 中检查[离线兼容组件](compat-install.md)。指定 `--cli` 时只传入已验证的 KOffice CLI。该命令在临时工作目录运行，核对原生服务、工具清单、参数、版本、安装与复用、禁用策略、损坏修复和失败回滚，输出一份观测。它不生成正式凭据。测试程序不调用参考实现的安装功能。

[PostgreSQL 账本测试](../scripts/test_enterprise_postgres.py) 登记到 `enterprise.persistence` 的局部用例。看板可读取 `target/verification/enterprise-postgres/report.json`，核对当前迁移和测试脚本摘要、隔离环境、版本及关键事务检查。验证结果显示在 `local_postgres`，异常或过期结果显示在 `local_postgres_error`。单库诊断不会改变阶段、签发状态或凭据缺口。SDK 联调另行运行 `just gate-postgres-adapter` 和 `just gate-s3-adapter`。前者使用本地对象副本，后者使用本机的 S3 兼容服务。

执行 `just enterprise-cli` 可检查选定参数、文件副作用及 MCP 离线安装。`just aster-readiness` 还会运行[CLI 双端样本](aster-cli-options.md)，记录 53 个命令入口的部分检查。执行 `just enterprise-markdown` 可对照 234 条 Markdown 场景中的引擎和桌面脚本行为。两种诊断都保留未验范围，[Markdown 清单](markdown-coverage.md)中的部分一致项不能替代原生输入验收。

[专项看板](aster-replacement.md)另有表格排序及导入测试、文件扩展名和模板缺口、全量 CLI 静态清单和各分组的验收命令。

## 签发边界

每个范围使用独立签发方。可信配置位于 [authorities.json](../verification/ga/authorities.json)，键名为 `macos`、`windows`、`linux`、`enterprise`。未接入时值为 `null`。上线前由发布管理方评审并提交 `verification/ga/<scope>.pem` 公钥及其文件 SHA-256。签发私钥只保存在受控执行环境。检查使用本机 OpenSSL 对原始索引字节进行 SHA-256 分离签名验签，不接受证据目录自行声明的公钥。

构建签发独立于上述四方。[builder.json](../verification/ga/builder.json) 中的 `builder` 指向经评审的 `verification/ga/builder.pem` 文件 SHA-256。构建公钥和验收公钥均按文件摘要固定，另比较解析后的公钥以拒绝同一把密钥的不同 PEM 表示。

源码指纹由 `gate_ga.sources` 生成相对路径到 SHA-256 的映射，再按 `canonical` 规范化求摘要。包括应用、包、字体、SDK、脚本、测试、验证清单、模型、锁、构建配置及 `deploy/` 下的部署输入。构建使用干净的源码快照，运行时配置、私钥和数据库卷保存在源码树外。修改或新增迁移、部署配置会使旧候选和已有签发索引失效。三端须使用相同字节的输入，避免自动换行转换。签发方要核实原生运行环境、发布包来源、独立预期值与脱敏实测数据。检查器能复核签名、内容和绑定关系，无法代替现场执行或证明签发方陈述真实。发布分支、验收脚本和公钥配置都需要独立评审保护。

## 企业候选与本地晋级

在隔离的构建环境完成各平台测试、正式打包及签名。企业流水线使用以下命令。每次使用新的工作目录，留存旧候选、签发记录与回滚版本。开发预览和普通签名包继续使用独立流程。

```sh
just enterprise-package /path/to/authenticated-builds
just ga-readiness
just enterprise-check
just enterprise-release
```

1. `enterprise-package` 仅接收已由受信构建环境产出的四份材料。在输入目录的 `macos`、`windows`、`linux`、`enterprise` 下分别放置 `release.bundle`、`build.json`、`build.sig`。目标依次为 `macos-arm64`、`windows-x64`、`linux-x64`、`private-linux-x64`。最后一个是首个私有服务参考目标。构建脚本和签发环境需另行交付。
2. [候选检查器](../scripts/enterprise_candidate.py)读取四份构建声明，验证签名、源码、SDK 契约、包内文件、目标及摘要。通过后原样复制到 `target/verification/ga/candidate/<scope>/`，在上级生成 `candidate.json`。其 `id` 绑定源码、版本及四份包、构建声明与签名的摘要。任一包变化均需重新验收。本步骤不授予 GA。
3. 分发同一候选快照，原生设备与企业验收环境逐项执行测试并回收下节所述的观测和签发索引。用 `ga-readiness` 查看缺口，用 `enterprise-check` 只读复核所有原始材料。
4. `enterprise-release` 先执行 `gate-ga`。随后[晋级脚本](../scripts/enterprise_promote.py)重新检查原始证据，将已验收文件复制到临时目录，再次验签、比对和复核，最后原子移入 `target/enterprise/<version>/`。保留 `promotion.json` 所列候选和验收索引摘要。拒绝覆盖旧版本。不会改写、重新编译、重签或向外分发这些包。

### 四份输入的约定

- `build.json` 包含 `product=koffice`、`channel=enterprise-candidate`、`source`、`scope`、`target`、`version` 六个身份字段，以及 `gate=ga-build-v1`、`artifact`（包原件 SHA-256）、`toolchain_sha256`（工具链清单 SHA-256）。`build.sig` 对原始声明字节分离签名。版本采用无后缀的稳定版本号，须与受保护的 SDK 契约相同。契约的 `capabilities.channel` 必须为 `enterprise`。候选检查还会核对 C 头文件版本和 K 运行时声明的能力。
- `release.bundle` 是 gzip 压缩的 tar，条目仅限相对路径的普通文件。根目录包含仅由上述六个身份字段组成的 `enterprise.json` 和非空的 `sbom.json`。可信构建方需另行审核清单内容和实际工具链。
- 桌面包根目录有 `bin/koffice`、`bin/koffice-cli`、`sdk/bin/koffice-sdk-mcp` 和 `sdk/lib/` 下对应平台的 `libkoffice.dylib`、`koffice.dll` 或 `libkoffice.so`。Windows 程序加 `.exe`。`sdk/` 原样附带受保护的 SDK 文件、包源码、字体、`k.kcl` 和 `k.lock`。`sdk/sdk.json` 记录 `channel=enterprise`、相同的 `version` 和 `target`。若另附能力或文件清单，清单须与契约和包内文件一致。
- 私有服务包包含 `bin/koffice-server`、`deployment/private-cloud.json` 和 `deployment/offline.json`。包内 `deploy/postgres/` 必须原样带上源码中所有 SQL 迁移，包括 `001_document_ledger.sql`。缺失、增补或更改脚本均会阻断封存。检查器识别原生文件头，macOS 接收单一 arm64 架构。非 Windows 可执行程序和动态库须保留执行权限。原生安装、加载和执行仍由对应平台验收。

## 证据格式

每个范围使用 `target/verification/ga/evidence/<scope>/`。下列文件全部要求为普通非空文件，不接受符号链接。

| 相对路径 | 内容 |
| --- | --- |
| `index.json` | `gate` 固定为 `ga-platform-v2`，`scope` 为范围名。平台 `mode` 为 `native`，企业为 `private`。另含候选 ID `candidate`、源码摘要 `source`、发布包摘要 `artifact` 和 `cases` 对象。该对象把每个所需 ID 映射至其轨迹文件 SHA-256 |
| `index.sig` | 对原始索引的二进制签名，使用与 `openssl dgst -sha256 -verify` 兼容的格式 |
| `traces/<id>.json` | 包含 `id`、`scope`、`source`、`candidate`、`artifact`、`status=passed`、独立验收约定规范摘要 `binding_sha256`、测试源文件相对路径 `test`、`test_sha256`、非空步骤字符串数组 `steps` 和非空断言数组 `assertions` |
| `observations/<id>/<n>` | 按断言顺序从 1 编号的实际 JSON 观测。轨迹内每个断言只含预先约定的 `name` 和观测文件原始字节摘要 `observed_sha256` |

原有 `ga-platform-v1` 证据须用新格式重新执行并签发。验收目录不接收自选的候选包。采用 `gate_ga.canonical` 计算 `binding_sha256`，入参为 [coverage.json](../verification/ga/coverage.json) 中该 ID 对应的完整 `bindings` 条目。签发前应将观测与受评审预期进行独立核对。

测试源文件应位于 `tests/`、`scripts/` 或 `verification/bombadil/`。确定性观测可以来自重开后的 XML 字段、结构化状态、接口返回值和恢复记录。容量与恢复类使用独立监测器输出的 JSON 作为第一项观测，其摘要由验收方复核。避免写入私钥、访问令牌或未脱敏客户原件。

| ID | 首项观测的必需数值 |
| --- | --- |
| `enterprise.capacity` | `online` ≥ 1000，`editors_per_document` ≥ 50，`active_documents` ≥ 100，`sustained_ops_s` ≥ 200，`lan_p95_ms` ≤ 200，`lan_p99_ms` ≤ 500 |
| `enterprise.resilience` | `stable_hours` ≥ 72，`acknowledged_losses` = 0，`failover_s` ≤ 60 |

[test_ga.py](../scripts/test_ga.py) 使用临时目录和一次性测试密钥验证签发格式及负控。测试数据不进入正式证据目录。

## 交付数据核对

每项带量化要求的轨迹使用第一条独立观测作为 JSON 数据源。验签只能确认来源和文件未改变，签发方仍需审核真实环境、样本授权、脱敏情况和计量过程。

| 要求 | 第一条观测的必要内容 |
|---|---|
| `sdk.formal` | `formal` 与 `unit` 分别为本次完整报告。复核桌面入口的内置证明、证明义务数、证书、策略文件、TLA+ 模型和反例清单，并按当前锁与测试源文件重算单测清单 |
| `sdk.runtime` | `init_p95_ms` ≤ 300、`interactive_p95_ms` ≤ 1500、`input_p95_ms` ≤ 50 |
| `wps.calc-scale` | `cells` ≥ 100000、`formulas` ≥ 10000、`recalculate_ms` ≤ 2000 |
| `sdk.native` | 每端按 docx、xlsx、pptx、md、pdf 分别记录 `driver=bombadil`、`real_window=true`、至少十万 `steps`，`replayed` 与步数相同，`digest` 与 `replay_digest` 一致。普通 SDK 离屏长测不具备原生窗口证据 |
| `wps.interchange` | 至少 2,000 份授权脱敏真实文件的规范聚合记录。要求覆盖[全部必选格式](../scripts/gate_ga.py)，绑定候选、构建、平台与校验器版本 |
| `enterprise.private-deployment` | `private_cloud`、`offline` 两个环境均通过 `installed`、`upgraded`、`rolled_back`。离线环境 `external_network=false` |
| `enterprise.support` | `open_p0` 和 `open_p1` 为零。数组 `pilots` 至少包含三个不同的 `host_sha256`。每个宿主 `consecutive_days` ≥ 30，`sessions` 为正整数，以 `crashes` 计的无崩溃会话比例 ≥ 99.95% |

`just gate-formal` 对生产入口 `packages/koffice_surface/workspace.k` 执行 `k verify --solver builtin --stats --no-cache --json`。除策略模块外，按函数和子句核对校对选区、语言继承与焦点顺序、缩放命中、工具栏滚动、窄窗格式按钮、字体菜单定位与选择、字体属性一致性、轮廓扫描范围、PDF 颜色分量、翻页边界与保存回执可见性、单元格文字替换容量和脚本选区面积等共 114 项具名契约。原始证明写入 `target/verification/formal/desktop-proof.json`。GA 和预览打包均核对证明清单、源码与锁文件摘要。内置证明只覆盖已声明的契约，界面事件、文件保存和并发时序仍由独立测试与模型检查覆盖。

在试点现场运行 `python3 -B scripts/enterprise_support.py counts.json` 可预检支持指标。输入只含整数 `open_p0`、`open_p1` 和数组 `daily`。每天每个宿主一条记录，字段为 `host_sha256`、`day`（本地日期 YYYY-MM-DD）、`sessions`、`crashes`。零会话日也要记录。工具逐宿主检查整个上报区间，拒绝日期断档、重复、未来日期和异常计数，使用总崩溃会话数与总会话数计算比例。输出仅供现场核对。宿主独立性、上报完整性、实际支持演练和签发仍须单独核实。仓库测试只使用合成数据。

原生回放为每种格式附带 `observations/sdk.native/<format>-walk.jsonl` 与 `<format>-replay.jsonl`，首项观测中该格式的 `walk_sha256` 和 `replay_sha256` 分别绑定原始文件。每行一项，记录 `phase`（walk 或 replay）、从 1 连续递增的 `seq`、`format`、`scope`、`candidate`、`artifact`、`action`、参数对象 `args` 和归一化状态摘要 `state_sha256`。逐行移除 `phase` 后计算 `canonical`，按顺序拼接每个摘要所代表的 32 个字节，再取 SHA-256 得到对应序列的 `digest` 或 `replay_digest`。受控原生驱动负责从实际 Bombadil 轨迹生成两份记录，留存原始轨迹供审查。

Linux x64 在 Ubuntu LTS 上分别验收 X11 和 Wayland。首项观测的 `target` 为 `linux-x64`，`sessions` 恰好包含 `x11` 和 `wayland`。每个会话分别提供 64 位小写十六进制字符串 `session_id`、无符号 64 位整数 `seed` 和五格式的 `formats`。每种格式每个会话至少 100,000 步并完整回放。两会话的 ID 和种子各自不同。

Linux 轨迹文件在 `observations/sdk.native/<backend>/` 下，每行额外记录 `target`、`backend`、`session_id`、`seed`。检查器拒绝同一文件重复使用、无效动作、状态不变或仅替换会话标签后复用另一会话的动作和参数序列。平台总凭据数保持不变，任一会话缺失就无法通过 Linux 的原生测试。
