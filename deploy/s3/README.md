# K 对象存储适配器

[objects.k](objects.k) 面向启用版本控制的 S3 兼容存储。可信宿主提供一次操作所需的预签名 URL。K 客户端无需存储服务账号密码。当前开发配置仅支持本机 IPv4 回环和路径式桶地址，不连接外部存储。

## 本机验证

先构建 SDK，准备评估用本地镜像。测试脚本只使用已拉取的镜像。该历史版本的 MinIO 仅用于隔离联调。镜像、生产运维条件和分发许可需另行评估。

```sh
just sdk-build
docker pull bitnamilegacy/minio:2025.7.23
docker pull postgres:16-alpine
python3 -B scripts/test_s3_adapter.py
python3 -B scripts/test_s3_adapter.py --with-postgres
```

前一条测试在临时容器启动 MinIO，后者另行启动 PostgreSQL 16。每个容器只在 127.0.0.1 映射独立随机端口，使用一次性账号和密码，不挂载宿主数据目录。结束后删除本次容器及其匿名卷。报告在 `target/verification/s3-adapter/report.json` 和 `target/verification/s3-postgres/report.json`。

- 两种模式都用真实 SDK 的 C ABI 准备 DOCX 合同和 XLSX 报表提案。分别上传原件和预览，登记对象版本，再按版本取回。核对预览、批准后导出和重开内容，独立解析 XML 并复算公式。
- 联合模式调用 [K 账本客户端](../postgres/ADAPTER.md)，将真实对象引用绑定到提案和审批记录。指定审批人通过数据库返回的引用取回待审对象。检查未审批提交、错误摘要、重复提交和回执查询。整版另行复核后发布，再从发布记录读取对象并核对内容。
- 负向用例覆盖缺少签名条件、重复 PUT、版本缺失或不匹配、签名错误、长度不符、上传内容被改和服务端对象摘要不符。失败的下载不输出文件内容。

## 接入契约

将两个 K 文件放在同一目录，运行 `k build --offline client.k -o objects-client`。CLI 首行从标准输入读取预签名 URL。宿主应通过私有管道传入，不把链接写入日志、命令行或报告。端口和桶、租户、文档、SHA-256 均由可信宿主独立提供。

- `objects-client put PORT BUCKET TENANT DOC SHA256 SIZE` 在 URL 换行后接收原始文件字节。成功时标准输出为服务返回的版本标识。
- `objects-client get PORT BUCKET TENANT DOC SHA256 SIZE VERSION` 只接收 URL。成功时标准输出为经校验的文件字节。
- 退出码 0 表示成功，1 为无效参数或地址，2 为内容或响应版本不符，3 为对象键已存在，4 为服务拒绝请求，5 为写入结果未知，6 为下载失败。已存在或结果未知时须先核对真实对象，禁止直接认定写入成功。

适配器固定请求路径为 `/桶/租户/文档/小写十六进制 SHA-256`。对象大小为 1 字节至 20 MiB。开发配置限制 URL 长度为 2048 字节，签名有效期不超过 300 秒，标识符为至多 128 字符的 ASCII 字母、数字、下划线、连字符和非首位的点。禁用代理和跳转。PUT 要求 SigV4 同时签入 Host、If-None-Match 和 x-amz-checksum-sha256。GET 要求签入 versionId 参数，并核对响应版本、字节数和 SHA-256。

测试宿主在本机完成签名和服务间协调。条件写入和特定版本读取的保障限于该访问路径。拥有管理员权限的存储账号仍能删除对象。正式部署仍需独立的签名服务、TLS、桶访问策略、版本保留与删除保护、审计、备份恢复和未引用对象清理。跨数据库与对象存储的写入应先上传并复核完整对象，再提交账本事务。丢失回执时按操作 ID 对账，确认后才可通知 SDK 已保存。
