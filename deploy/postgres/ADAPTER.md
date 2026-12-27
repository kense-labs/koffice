# K 本机 PostgreSQL 适配器

[ledger.k](ledger.k) 通过 K 0.9.2 的 `net.pg` 调用[文档账本](README.md)。[client.k](client.k) 演示一次连接、一次请求。连接地址固定为 IPv4 回环，数据库名固定为 postgres。客户端用操作系统提供的随机值生成每次认证的 nonce，用 SCRAM-SHA-256 验证连接。当前未接入传输加密，适用于本机开发验证。

## 联调

已有同一构建的 SDK 目录和本地 PostgreSQL 镜像时，直接执行最后一条命令。运行环境需有 Docker、K 编译器和 macOS SDK 构建工具。

```sh
just sdk-build
docker pull postgres:16-alpine
python3 -B scripts/test_postgres_adapter.py
```

测试在临时目录中离线编译独立 K 客户端，创建只映射到 `127.0.0.1` 随机端口的 PostgreSQL 16 容器。登录角色和一次性密码由测试生成。数据库初始化经容器内的 psql 完成，实际业务调用均由 K 客户端发起。结束后清理临时对象文件、容器和匿名卷。运行记录位于 `target/verification/postgres-adapter/report.json`。

1. 测试宿主调用真实 SDK C ABI 打开 DOCX 合同或 XLSX 报表，绑定租户、文档及指定审批人。由 K 客户端登记原件并授予复核权限。
2. SDK 生成合同条款替换或报表计算公式的提案。宿主把预览字节写入按 SHA-256 命名的新文件，将该对象的引用、摘要、版本、指定审批人和到期时间经参数绑定写入数据库。
3. 复核人使用单独的数据库登录账号取得待审对象。测试核对预览字节，并验证未授权应用、错误摘要、错误密码和操作编号冲突均失败。
4. 审批成功后，宿主在内存中应用提案并与封存的预览逐字节核对，再提交数据库事务。只读查询回执，重试同一操作，检查版本和审计各仅新增一次。最后核对已登记文件、独立解析 OOXML、复算报表，确认保存。

测试用 Python 宿主连接两个真实组件。数据库中的对象引用指向测试目录对应的本地文件，未连接真实 S3、OA 或多节点服务。此流程未替换桌面房间后端。内存版本和 PostgreSQL 之间没有跨进程原子提交。如提交失败，应保留未确认状态，重新查询权威版本及回执，再决定如何处理本地草稿。

## 调用约定

在同一目录放置两个 K 文件，执行 `k build --offline client.k -o ledger-client`。客户端参数为 `ledger-client PORT LOGIN TENANT DOC ACTOR OP_OR_KEY ACTION`。首行标准输入是密码，使用受控管道传入，避免把密码放进命令行。写请求第二行是 JSON 对象，字段见[迁移操作表](README.md)。

- 业务写入传操作 ID 和动作。客户端执行 BEGIN、参数化的 submit 和 COMMIT，只有收到服务器确认才输出版本号。
- `receipt` 的查询键为操作 ID，`read_review` 为请求 ID，`read_version` 为布尔值。查询输出 JSON 值。空回执可能意味着无权访问。
- 退出码 0 表示成功，2 为用法错误，3 为连接或数据库不可用，4 为提交结果未知，5 为请求被拒。遇到 4 应首先使用原身份和操作 ID 查询回执，避免生成新 ID 重发。

复用模块时由宿主维护 `pg::Client`，依次调用 `ko_ledger::connect`、`submit` 或 `lookup`、`disconnect`。保持同一连接串行调用。每次事务选择固定 SQL 模板，值均通过 PostgreSQL Bind 传输。写请求最多 16,384 字节。只有宿主确认文件内容、对象标识和回执均一致，才可通知 SDK 保存成功。
