# KOffice 单机协作服务预览

适用于 macOS arm64 的本机联调。将压缩包与同名 .sha256 文件放在新目录，核对来自可信渠道的摘要后解压。主体程序可离线运行。包内不含预设凭证、数据库、用户文档或生产环境配置。示例文档由测试程序生成。

```sh
archive=koffice-server-0.1.0-preview.6-macos-arm64.tar.gz
shasum -a 256 -c "$archive.sha256"
tar -xzf "$archive"
cd koffice
bin/koffice-server --version
```

## 在本机启动一个房间

在解压目录运行下列命令。它们建立独立的私有目录并为两位成员生成随机令牌，令牌只写入成员文件。两位用户分别使用与其身份对应的令牌。私有目录不可共享，内含令牌、原件、证书私钥和操作记录。

```sh
umask 077
room=$(mktemp -d)
printf '%s\n' "$room"
cp examples/contract.docx "$room/base.docx"
printf '[{"actor":"author","role":"owner","token":"%s"},{"actor":"peer","role":"edit","token":"%s"}]\n' \
  "$(openssl rand -hex 32)" "$(openssl rand -hex 32)" > "$room/members.json"
bin/koffice-server --init-room-tls "$room/tls" --room-host 127.0.0.1
bin/koffice-server --open "$room/base.docx" --serve-room "$room/room.log" \
  --members "$room/members.json" --room-bind 127.0.0.1 --room-port 0 \
  --port-file "$room/first.port" --room-tls "$room/tls"
```

另开终端，用同版本 SDK 的 room_connect 连接 127.0.0.1。端口见 first.port，信任文件为 tls/ca.der，每个客户端进程单独设置 KOFFICE_ROOM_TOKEN，输入文件为未经修改的 base.docx 副本。保持两个进程和各自凭据独立。登录用户和指定审批人由宿主认证。服务只以成员配置和请求协议检查操作。

## 检查、备份和重启

在服务终端按 Ctrl+C 停止后，保留原有 room 变量，执行下列命令校验日志。输出中的 revision 是日志版本。该命令不检查运行中进程的存活状态。

```sh
bin/koffice-server --status --open "$room/base.docx" --serve-room "$room/room.log" \
  --members "$room/members.json"
```

停服后在受保护的位置备份整个房间目录。重启时使用原始基准、日志、成员文件和证书，为端口文件选新名称。恢复时先在隔离目录核对版本并重开导出文件。新批量操作日志不兼容旧服务，回滚需要配套的旧版备份。切勿将已编辑导出文件当作初始基准。

## 存储适配器

`bin/ledger-client` 和 `bin/objects-client` 是本地验证工具，与文件日志服务分开运行。使用前准备 PostgreSQL 16 专用评估库与支持版本控制的本机 S3 兼容服务。数据库部署及账号要求见 deploy/postgres/README.md，调用约定见 deploy/postgres/ADAPTER.md。对象适配器通过宿主提供的预签名地址执行条件写入和按版本读取，调用约定见 deploy/s3/README.md。两个工具只支持本机回环。单机服务不自动同步数据库或对象存储，尚无 OIDC 或多节点切换。企业私有云与离线内网仍需单独验收。

### 受控房间

对新的 DOCX 或 XLSX 房间在启动参数中增加 `--controlled` 和 `--room-tls`，状态检查也需 `--controlled`。使用新日志路径，禁止将普通日志改名用作受控日志。宿主使用同版本 SDK 的 `ko_v1_room_connect_controlled` 传入独立成员凭据和 CA。受控服务不提供 FETCH 原件下载，原件由可信宿主分发。

离线草稿默认关闭。按文档在相应成员条目上增加 `"offlineDrafts":true`，默认八小时，可另加 `"offlineDraftSeconds":3600` 调整为一小时。期限支持 1 到 86,400 秒。撤权时删除两个字段并原子替换成员配置。客户端下一次联系服务时更新授权，断线设备最迟在本地时限到期后停止新建草稿。授权不改变角色，不具备编辑权限的成员不能补交。现有单机服务仍依赖可信宿主区分人工编辑和模型建议。
