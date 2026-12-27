# Aster Office 冻结基线复验

2026-12-27 在 macOS 27.2.1 arm64 上复验。KOffice 使用 K v0.9.2，运行时版本为 `2cc3ef25422c`。该记录仅覆盖参考构建、接口合同和迁移检查，不授予企业发布资格。

## 隔离构建

使用独立的 Aster 检出目录，主仓库固定在 `a24ecc6ea3c68ee8abdc6d6ec0157ecd428ecd6e`，`apps/studio` 固定在该提交记录的 `4972a2260f6bdcb771cc28e1d1c1a484e5982198`。保留原有的 [Office 清单](../../../../verification/baseline/office.json)。以下命令从 KOffice 根目录执行，`KOFFICE_ASTER_BASELINE` 指向上述独立检出目录的绝对路径。

```sh
(
    cd "$KOFFICE_ASTER_BASELINE" &&
    CARGO_PROFILE_DEV_DEBUG=0 cargo build --locked --offline -j 3 -p aster-office-cli --bin aster-office &&
    bun install --frozen-lockfile --ignore-scripts &&
    cd packages/office &&
    bun run rslib build
)
python3 -B scripts/aster_catalog.py
just baseline-check
just gate-aster-contract
just gate-compat
just gate-aster-migration
```

Office 网页构建使用此版本随附的 `generated/office-kernel.wasm`。参考程序为 Rust 调试配置构建，未生成调试符号。以上依赖只用于 Aster 对照环境。

| 本机产物 | SHA-256 |
| --- | --- |
| Aster Office 0.45.0 可执行文件 | `c2ed6508ca82a9a640cf3cf71bb783bd08edfbc91db006336d28c026b3864469` |
| Aster dist 文件摘要清单 | `a493dcc20a31e80f2e266617c4cd5cc05d85ea2a9e9dfe2989e947683850d649` |
| KOffice 本次兼容检查的 koffice-cli | `ea85b6ea499f8ff1dbe19b13f92ab732b03ac3a05a10e212c209017e1e7d4e0b` |

## 复验结果

- 基线通过。原版提供 29 个命令和 23 个 MCP 工具。功能目录重新提取出 278 个场景、4,757 个步骤、867 条断言，与离线清单一致。目录一致只确认范围，逐场景运行结果仍需独立取证。
- 六组合同测试共 33 项通过。兼容安装的 5 项测试和企业 MCP 检查通过，包含拒绝写入、损坏修复和替换失败时保留原件。
- 文件迁移覆盖 5 种格式的 6 个文件，验证了原件保留、重复执行、危险路径拒绝和篡改检测。
