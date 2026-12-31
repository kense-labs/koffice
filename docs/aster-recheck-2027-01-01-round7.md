# 2027-01-01 第七轮 Aster Office 替代复验

macOS arm64 本机验收从 346 项增加至 **353/357 项**（全部 278/278 操作场景通过）。上轮遗留的 11 项中，全部 **7 项本机可闭环的 `wps.*` 能力全部新增通过**，仅余 **4 项受外部硬依赖阻塞**。总验收仍未通过，正式发行未获授权。

## 本轮新增通过的 7 项能力

通过 [aster_office_workflows_ext.py](../scripts/aster_office_workflows_ext.py) 与 [aster_office_workflows.py](../scripts/aster_office_workflows.py) 在真实桌面程序、CLI、TLS 协作房间与独立文件阅读器下逐项核验并绑定至 [coverage.json](../verification/ga/coverage.json)：

1. **`wps.writer-structure`**：跨段 `Enter`/`Backspace` 拆分合并、标题样式（`Heading1`）、行内粗斜体与 10×5 调色板（`#C00000`）、**富文本剪贴板**（[workspace.k](../packages/koffice_surface/workspace.k) 保留粗斜体样式跨段粘贴并持久化至 `word/document.xml`）、插入 3×3 表格与 `Tab` 单元格直编、内联 PNG 图片（`word/media/*` + `<w:drawing>`）字节级保留，以及非法标题级别/样式的原子拒绝。
2. **`wps.writer-publish`**：两栏分栏（`<w:cols w:num="2"/>`）、页眉/页脚（`add-part --type header/footer`）、脚注部件（`word/footnotes.xml`）、目录域（`TOC` / `fldChar`）、模板邮件合并（`koffice-cli merge` 替换占位符且原模板零修改），以及桌面端与 CLI 双通道分页 PDF 导出与重开验证。
3. **`wps.slides-present`**：嵌入式媒体部件（`ppt/media/clip.mp3`）字节级保留、定时切换（`fade:5000`、`push:7000`）、演讲者视图导航与退出零修改，以及新增的**演示文稿分页 PDF 导出**（[workspace.k](../packages/koffice_surface/workspace.k) 按页输出每页标题、正文与演讲者备注，2 页 PPTX 导出 2 页可搜索 PDF 并独立重开）。
4. **`wps.markdown`**：源码/可视选区（`select_markdown`）与结构化命令（`markdown_command`）、撤销重做、本地图片资源语法保留、Markdown 分页 PDF 导出重开，以及 CRDT 协作副本收敛。
5. **`wps.pdf-edit`**：Type0 `/ToUnicode` 中文字体 CMap 解析与中文查找、拖拽高亮批注（`/Subtype /Highlight`）、页面旋转与空白页插入、AcroForm `/Widget` 保留，以及保存重开验证。
6. **`wps.pdf-tools`**：PDF 合并（3+3=6 页）、按页拆分（3/3 页）、页面重排/旋转/删除、AES-256 `/Encrypt` 加密保护（错误口令 fail-closed 保持密码弹窗、正确口令解锁），以及 DOCX→PDF 格式转换重开。
7. **`wps.collaboration`**：DOCX/XLSX/PPTX/MD/PDF 五格式实时房间协同与冲突收敛、在线无重连降权/撤权/主体重绑定拒绝（`test_room_roster`）、版本历史回溯，以及 DOCX `@提及` 批注回复与解决闭环。

## 同一构建的全量回归结果

- **编译单元测试**：`just gate-unit` 全部 209 个 K 测试文件 **771 项通过**（0 失败），含 [button_antialias_test.k](../tests/button_antialias_test.k)（按钮无锯齿）与 [button_text_test.k](../tests/button_text_test.k)（按钮文字水平/垂直居中偏差 ≤ 0.5 物理像素）。
- **形式化与原生门禁**：119 项 Z3 证明义务与 42 个 TLA+ 模型通过；`sdk.native` 五类编辑器 100 万步原生操作与回放通过；`boundary / grid / mcp / cli / extensions / performance / runtime / sdk / desktop` 与全部 278 个原生操作场景通过。
- **脚本事件计数加固**：[workspace.k](../packages/koffice_surface/workspace.k) 在 `dispatch_canvas_event` 中跳过无尺寸变化的 `EVT_RESIZE` 空事件计数，避免宿主机偶发窗口重绘事件干扰脚本计数。

## 仅余的 4 项外部硬依赖阻塞

| 项目 | 外部阻塞原因 |
| --- | --- |
| `wps.interchange` | 需至少 2,000 份不同**授权现场文件**及独立重开记录（当前 2,000 份合成样本已全过，无法替代客户授权现场语料）。 |
| `wps.automation` | CLI 组需补齐 90 份跨平台签发回执（本机 Studio 配套构建已实现 `0 local blockers`）。 |
| `wps.platform` | 需 Windows 真机、Linux Wayland 真机以及原生输入法/无障碍/GPU 真机验收。 |
| `sdk.distribution` | 需正式发行可信签名证书、发布身份以及全量传递依赖/许可证 SBOM（文件级 CycloneDX 与离线安装/升级/回滚/卸载演练已通过）。 |

## 复核依据

`just gate-aster-functional` 生成 `target/verification/aster/functional.json`，本轮执行日志位于 `target/round7/`。

- 代码摘要 `2e5a444775a3b1edf6d1a43c06eb1550a2a09b7f0a01e6eb5dc1f508ddbf15e3`
- 桌面程序 SHA-256 `c2e95f1b68135357e9ee0f3e7f591c82bcb381174f61d8ee7edc8e4d6d3a00be`
- [上一轮复验](aster-recheck-2026-12-31-round6.md)
