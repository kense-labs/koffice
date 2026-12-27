# KOffice 离线兼容组件

CLI 和 MCP 共用纯 K 的安装逻辑。组件是当前原生 KOffice CLI 的可执行副本，自带同一套文档命令和 MCP 服务。安装过程只使用本地文件，不联网、不调用第三方安装器。本文的权限和原子替换验证针对 macOS 的 POSIX 文件系统，Windows 尚待原生验证。

## 使用

```sh
koffice-cli compat status --json
koffice-cli compat install --json
```

`status` 只读。初始状态返回 `available=false`、`source=missing`，路径和版本为空。安装成功后，使用 `data.path` 返回的绝对路径启动组件，例如追加 `--version --json`、`validate 文件.docx --json` 或 `mcp`。MCP 调用 `office_install_compat`，参数为 `{}`，其文本结果包含相同的状态对象。原有 `compatible`、`runtime`、`tools` 和 `yjsWireVersion` 字段保留。

默认目录是 `$HOME/.koffice-compat/<版本>/koffice-cli`。HOME 必须指向一个已存在的绝对目录，不能是根目录。私有目录与托管文件的权限均为 0700。可用状态包含版本、字节数与 SHA-256。每次都与当前程序的实际字节比对，签名和来源信任由宿主分发环节保证。重复安装会复用匹配的组件。不同版本使用不同目录，同一版本的不同构建会触发替换。

## 策略与修复

- 优先读取非空 `KOFFICE_COMPAT_EXECUTABLE`，其次读取 `ASTER_OFFICECLI_EXECUTABLE`。仅允许与当前程序逐字节相同、有执行权限、组和其他用户不可写的绝对普通文件。无效配置返回 `use.office.explicit_provider_invalid`，不会执行配置路径或回退安装。
- `KOFFICE_NO_AUTO_INSTALL`、`ASTER_NO_AUTO_INSTALL` 和 `ASTER_OFFLINE` 中任一为真时，仍允许复用有效组件。缺失或损坏时，安装请求返回 `use.office.auto_install_disabled`。空字符串、1、on、true、yes 表示真，0、off、false、no 表示假，忽略大小写。无法识别的值在需要安装时返回 `use.first_use.policy_invalid`。
- 将损坏文件替换前，先在同一目录写入临时副本，设置权限、同步并核对字节，再用一次重命名提交。写入失败保留旧文件并清理临时副本。目录权限不符、目录或目标是符号链接时拒绝安装并返回 `use.office.install_failed`，由目录所有者检查后再重试。

## 回归验证

```sh
KOFFICE_CLI=target/bin/koffice-cli python3 -B tests/test_compat_install.py
python3 -B scripts/enterprise_mcp.py --cli target/bin/koffice-cli
```

两组测试均使用隔离的临时 HOME。测试覆盖真实创建与校验 DOCX、MCP 重复调用、并发安装、禁用策略、显式路径、损坏修复、链接拒绝以及子进程写入受限时的回滚。A/B 会话仅在 KOffice 侧执行安装工具。
