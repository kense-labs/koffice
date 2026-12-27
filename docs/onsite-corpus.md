# 客户现场文件互通验收

`scripts/onsite_corpus.py` 在客户侧检查 `wps.interchange` 的原件、转换结果和独立重开记录，只导出汇总 JSON。工具不会运行阅读器、联网、签名或上传文件。来源授权、脱敏、真实业务用途和阅读器独立性由现场审核人核实。汇总数据不能单独证明这些陈述。

## 两种验收用途

| 用途 | 构建身份 | 允许使用的位置 |
| --- | --- | --- |
| 默认企业候选验收 | `enterprise_candidate.checked_candidate` 复核已封存的正式候选、构建签名、源码与选定平台包 | 交给平台验收签发方审核，随后由企业 GA 签名索引绑定 |
| `--local` 功能验收 | `aster_functional.identity` 绑定当前源码、本机实际构建与 SDK，`--scope` 须等于 `host_scope()` | 仅供本机 Aster 替代功能核对，不能用于企业晋级 |

两个流程都重新计算 `ga.canonical(ga.sources(ga.ROOT))`，并在验证后复核源码和构建身份。请将客户数据保存在检出目录之外。正式流程从已验候选读取 `id` 和 `builds[scope].artifact`，本地流程从功能验收身份读取相应字段。改变源码、平台或候选后重新生成现场证据。不能通过修改汇总中的标识转换用途。

## 现场输入

在同一客户私有目录中放置清单 `manifest.json`、原件、产物和每个产物的独立重开记录。三个文件路径均以清单目录为基准，用斜杠分隔，不能指向上级、符号链接或复用另一条记录的文件。保存原件和产物时使用不同的文件。现场验证期间保持输入不变。

下方为结构示意，只有一行，不满足验收数量。尖括号字段需使用实际的 64 位小写十六进制摘要。

```json
{
  "gate": "ga-onsite-input-v1",
  "scope": "linux",
  "source": "<source>",
  "candidate": "<candidate.id>",
  "artifact": "<builds.linux.artifact>",
  "samples": [
    {
      "format": "docx",
      "original": "originals/a.docx",
      "output": "outputs/a.docx",
      "reopen": "reviews/a.json",
      "licensed": true,
      "sanitized": true,
      "real": true
    }
  ]
}
```

独立阅读器在客户环境重开真实输出并执行内容检查，保存 `reviews/a.json`。审核人应保留原始重开日志和阅读器版本，核对阅读器二进制摘要。校验器检查该摘要的格式并拒绝直接填入候选包摘要。它无法通过一个摘要判定两套软件是否真正独立。

```json
{
  "gate": "ga-independent-reopen-v1",
  "scope": "linux",
  "source": "<source>",
  "candidate": "<candidate.id>",
  "artifact": "<builds.linux.artifact>",
  "format": "docx",
  "original_sha256": "<original-sha256>",
  "output_sha256": "<output-sha256>",
  "reader_sha256": "<independent-reader-sha256>",
  "independent_reopen": true
}
```

校验器逐一读取原件及输出，重新计算 SHA-256，核对重开记录和构建身份，拒绝重复内容。随后在现场调用 `ga.check_details("wps.interchange", ...)`。每个平台至少需要 2,000 个不同真实原件，所有必选格式须出现，清单由 [gate_ga.py](../scripts/gate_ga.py) 的 `REQUIRED_FORMATS` 定义。格式名使用 1 至 16 个小写英文字母或数字，额外格式统一计入 `other`。

## 生成汇总并交接

在受控验收环境运行下列命令之一。输出目录须已存在且支持同目录硬链接，目标文件必须未占用。写入失败时不会覆盖先前结果。

```sh
python3 -B scripts/onsite_corpus.py --scope linux --manifest /vault/manifest.json --output /review/enterprise.json
python3 -B scripts/onsite_corpus.py --local --scope macos --manifest /vault/local/manifest.json --output /review/local.json
```

汇总仅包含固定的 `gate=ga-onsite-corpus-v1`、`rule=wps.interchange`、`validator_version=1`，四个身份字段 `source`、`candidate`、`artifact`、`scope`，以及 `distinct_samples` 和各格式的 `counts`。原件标识、文件路径、逐样本摘要、阅读器信息和自定义字段均不导出。审核人应另行确认聚合计数符合客户数据披露要求。

- **现场留存**包括完整清单、原件、转换结果、独立阅读器证据和操作日志。不要将此目录打入验收包。
- **本地功能验收**将汇总原字节保存为 `target/verification/aster/evidence/<scope>/observations/wps.interchange/1`。
- **正式验收**将经审核的汇总原字节保存为 `target/verification/ga/evidence/<scope>/observations/wps.interchange/1`。验收方按 [GA 证据约定](ga-readiness.md) 记录其摘要，绑定 trace 后签发平台索引。工具本身不产生有效回执。

两种流程均使用断言 `onsite-interchange`，步骤固定为 `["onsite-verify","independent-reopen","aggregate"]`。禁止在 trace 中添加自由文本或客户字段。回执校验调用 `verify_summary(data, scope, candidate, source)`，并比较 `encode_summary(data)` 与原字节。请勿美化、追加换行或重新编码。

`python3 -B scripts/test_onsite_corpus.py` 仅在临时目录构造合成字节和模拟记录，检验校验逻辑、泄露防护和失败分支。测试结果不计入企业真实语料验收。
