# Aster 本机复验

本机使用 macOS arm64、KOffice 工作树和冻结的 Aster 提交 `a24ecc6ea`。将 `KOFFICE_ASTER_BASELINE` 指向该提交的只读工作树，需要其中的 Studio 子模块和已编译的参考 CLI。可通过 `KOFFICE_ASTER_OFFICE_BIN` 指定独立的参考 CLI。当前 Aster 主分支已移除旧 Office，不能直接充当基线。

```sh
just build sdk-build baseline-check
just gate-formal gate-unit
just aster-local-contracts
KOFFICE_NATIVE_WAIT_FOR_IDLE=1 just aster-local-appkit
just gate-aster-functional
python3 -B scripts/gate_ga.py
```

脚本会打开并激活临时 AppKit 窗口。使用无人操作的已登录桌面运行，避免其他输入影响结果。CLI 和 MCP 的临时文档都在隔离目录中。不要在重放期间修改工作树。每次源码、测试、清单、SDK 或二进制变化后，重新执行受影响的构建和完整重放。旧记录不能通过修改摘要迁移到新构建。

## 查看单项结果

可单独运行 `python3 -B scripts/aster_local_contracts.py GROUP`。本机证据位于 `target/verification/aster/evidence/macos`，功能检查逐项读取原始观察值并生成 `target/verification/aster/functional.json`。

| GROUP | 检查内容 | 仍需独立核对 |
| --- | --- | --- |
| cli | 29 个命令的契约样例。覆盖双端文件写入与内容对照、独立 OOXML 检查、排序与监听生命周期 | 完整选项组合、兼容别名及异常副作用 |
| mcp | 22 个工具的双端会话、合并及协作样例。XML 读回与 ZIP 原始部件比对，检查缺失及超限错误 | 空白 DOCX 段落数、协作序号、响应字段形状和所有失败分支 |
| extensions | 冻结的 13 个扩展名、错误类型、损坏包、超限输入与已有目标保护 | 二进制标记是惰性样本，未验证真实宏执行或全部旧格式 |
| sdk | 仓库外 K/C/AppKit 宿主、旧版 ABI、保存恢复、受限建议及审批 | 客户宿主、签名分发、升级回滚 |
| boundary | K 与本机桥接源码、动态依赖及禁止的导入 | 其他操作系统的运行时 |
| runtime | 线程、取消和存储检查，40 个独立进程测量初始化、首帧和选择 D3 后的渲染，取第 38 个有序样本 | 各类客户文件的长时间性能分布 |
| performance | 10 万单元格及 1 万公式、打印区域、打印标题、分页与独立重开 | 客户大表、并发编辑与跨设备性能 |

`observed` 代表当前本机样例与固定预期一致。`mapped` 只代表存在测试和预期，可能尚未执行、已经过期或执行失败。原生窗口内执行桌面脚本和 AppKit 发送 NSEvent 的证据应分别看待。签发、客户现场样本和跨平台检查继续使用独立门禁，详见[企业验收矩阵](ga-readiness.md)。
