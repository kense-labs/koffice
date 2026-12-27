# KOffice 文档版本与审批账本

该迁移用于 PostgreSQL 16 单库集成验证。[K 客户端联调](ADAPTER.md)通过测试宿主连接 SDK 和数据库，桌面协作房间和 OA 尚未接入此库。数据库只记录不可变对象引用。测试使用合成对象元数据，没有上传文件到 S3。

## 本地复验

在仓库根目录运行。测试按本机镜像 ID 创建独立容器，禁用容器网络和 PostgreSQL TCP，只经容器内 Unix 套接字执行 SQL。测试期间重启一次，结束后删除本次容器及匿名卷。测试使用的一次性本地认证设置仅限该隔离容器。

```sh
docker pull postgres:16-alpine
python3 -B scripts/test_enterprise_postgres.py
```

结果位于 `target/verification/enterprise-postgres/report.json`，内含服务器版本、镜像 ID、脚本和迁移摘要及验证项目。该结果仅证明单库事务行为。真实对象存储、身份提供方、服务接入、故障转移、断电和异地恢复须单独验证。

## 安装到独立评估库

由管理员预建无登录权限的运行角色 `koffice_service`。迁移所有者需要在目标数据库创建 schema 的权限。以下命令假设已经选定专用空库与正确账号。若集群已有同名角色，应先核对权限和归属。

```sql
CREATE ROLE koffice_service NOLOGIN;
```

以独立迁移所有者执行一次。脚本自带事务，重复执行会拒绝覆盖已存在的 schema。

```sh
psql -X -v ON_ERROR_STOP=1 -f deploy/postgres/001_document_ledger.sql
```

由管理员将校验身份后的网关登录账号加入 `koffice_service`，再由迁移所有者登记允许的租户及主体。下面仅演示已存在的两个登录账号。

```sql
GRANT koffice_service TO tenant_writer, tenant_reviewer;
INSERT INTO koffice.principals(login,tenant,actor,can_create) VALUES
    ('tenant_writer','acme','author',true),
    ('tenant_reviewer','acme','legal',false);
```

网关使用独立登录账号。避免把多个互不信任的身份登记给同一数据库登录账号。函数使用 `session_user` 检查主体，切换角色不会改变登录身份。运行账号不得拥有迁移角色或基础表写权限。管理员有能力更改底层数据，审计留存还需外部归档。迁移前保留可恢复的备份，失败时回滚事务。已经使用的评估库如需回退，应先停写并核对对象版本，再从备份恢复到独立数据库验证。

## 写入和审批

唯一写入口为 `koffice.submit(tenant, doc, actor, operation_id, action, payload jsonb)`，返回本操作对应的文档版本。标识符限 ASCII 字母、数字、下划线、连字符及非首位的点，最多 128 字符。摘要为 64 位小写十六进制。向客户端确认前须等待事务提交成功。

| action | payload 字段 | 限制与效果 |
|---|---|---|
| create | object | 已授予建档权的主体成为所有者，初始版本为 0 |
| member | member, role | 所有者设置 editor、reviewer、viewer 或 none。任何成员变动均使旧审批失效，包括撤销后恢复 |
| edit | base, digest, object | 所有者或编辑者提交人工操作摘要和完整新文件，当前版本必须等于 base |
| request_ai | base, digest, object, reviewer, expires_ms | 所有者或编辑者提交受信服务验证过的 AI 提案摘要、完整预览对象及指定复核人 |
| request_publish | base, digest, reviewer, expires_ms | 仅所有者。digest 必须等于当前整版文件的 SHA-256 |
| approve / reject | review, digest | 指定复核人对请求操作 ID 和绑定摘要做唯一决定 |
| apply_ai | review, digest | 原申请人应用已批准的预览对象，生成新版本 |
| publish | review, digest | 原所有者将已批准的当前整版设为发布版，保留完整历史 |

`expires_ms` 使用 Unix 纪元毫秒，申请有效期最长一小时。审批和执行时重新检查权限、期限、基础版本、成员变更及操作用途。直接编辑或应用 AI 提案只生成草稿。整版复核独立执行，后续编辑不影响上次已发布内容。

`object` 只接受以下五个字段。示例键按租户、文档和正文 SHA-256 组成。

```json
{
  "bucket": "office-demo",
  "key": "acme/contract/0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
  "version_id": "object-store-version-17",
  "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
  "bytes": 49152
}
```

网关应先写入启用了版本控制的对象桶，按指定版本回读并核对字节数和摘要，再提交元数据。下载时也要指定对象版本并复核。对象生命周期必须保护已引用的版本，未引用的上传需延迟核对后清理。数据库无法验证真实对象、AI 来源、OA 回调或区分伪装成人工操作的模型输入。网关须隔离人工与模型权限，独立验证提案、审批回调及文件内容，禁止把数据库凭据或人工编辑入口交给模型。

## 查询与失败处理

以下接口的前三个参数均为 `tenant, doc, actor`。

- `read_version(..., published)` 查询当前草稿或发布版。查看者只可读发布版，未授权或尚未发布返回 NULL。
- `read_review(..., request_id)` 仅向指定复核人提供当前仍可决策的完整对象引用及绑定信息。
- `receipt(..., operation_id)` 为原提交人只读查询已提交的版本。响应丢失时先对账。NULL 也可能表示已撤权，不能据此推断未提交。
- `audit_page(..., after_id)` 仅所有者可读，首次传 0，每页至多 100 项。后续传最后一个 event。事件按文档有序，编号允许间隔。记录已提交的命令元数据，拒绝的调用由网关另外记录。

同一文档的写入、权限和审批在同一行锁下串行。相同操作 ID、主体、动作和 JSON 内容重试返回原回执。任一项变化会导致冲突或拒绝。遇到旧版本须刷新文档并重新编辑或审批。事务失败后先回滚，禁止以更换操作 ID 的方式盲目重发结果未知的请求。
