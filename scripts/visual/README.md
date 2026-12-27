# Aster 与 KGPUI 的可选画面对照

这项独立诊断不参与 `just gates` 和打包。它比较同一平台上两套编辑器打开相同文件后的首个稳定画面。KOffice 走 `--open` 和实际工作区绘制路径。参考端在隔离浏览器内挂载 Aster 发行构建，不包含测试夹具的按钮和文本框。原生输入测试、窗口呈现验证和交互状态矩阵仍需独立执行。

## 本地检查

比较需要 Python 3.9 及以上、Pillow 和已构建的 KOffice。已有同平台基准时，比较过程不依赖 Aster、Node 或浏览器。在仓库根目录执行下列命令。

```sh
python3 scripts/test_visual_parity.py
just build
# 当前平台首次从仓库归档恢复基准，已有基准可跳过
just visual-restore
python3 scripts/gate_visual_parity.py --smoke
python3 scripts/gate_visual_parity.py
```

- `--smoke` 只检查 1280×800、浅色、简体中文、1x 的五类编辑器，输出到 `target/verification/visual-smoke/`。
- 默认检查本机 280 个组合。桌面 1280×800、1280×900，紧凑 900×800、768×800，窄屏 640×900、420×720 和 375×812。每个视口覆盖五种编辑器、中英文、明暗主题、1x 和 2x。输出到 `target/verification/visual-parity/`。三平台各自运行，合计 840 个基础画面。
- 两种模式共用 `target/verification/visual-baseline/full` 内的冻结原图，分别存放结果。使用 `--baseline <目录>` 指定已导入的基准包，目录内需包含 `manifest.json`、原图和控件边界。

打开报告目录中的 `index.html`，可切换 Aster 原图、KOffice 实测图和差异图。点击列表中的控件会标出其在原图中的可见矩形。该矩形由真实编辑器 DOM 提供，按物理像素记录，可能与子控件或父容器重叠。控件统计仅用于定位问题。即使差异像素在所有已登记控件之外，也会使单独的对照命令报告差异。

`report.json` 记录每个画面的不同像素数、最大通道差、首个不同像素、差异包围盒和各控件统计。差异图白色表示至少一个 RGBA 通道不同，黑色表示相同。页面缩放仅影响查看。尺寸不符、缺失画面、丢失控件边界、输入指纹变化或任一像素差异都会返回非零状态。尺寸不符的场景只展示两端原图，不进行缩放或计算伪差异值。

## 显式采集参考

采集仅用于维护已评审的 Aster 基准。需要只读的 `../../aster` 或 `KOFFICE_ASTER_BASELINE`，含符合版本的 Office dist、CLI、已安装的 Office 构建依赖与 Studio 的 Playwright 开发依赖。本机使用 Node 26.13.1、Chromium 158.0.8127.36 和 Pillow 11.3.0。可通过 `KOFFICE_CHROMIUM` 指定对应的可执行文件。

```sh
python3 scripts/gate_visual_parity.py --capture-reference
```

采集先执行 Aster 清单检查，再复制发行资源至独立的临时目录。参考端用固定时钟、时区、字体、sRGB、软件栅格化和禁用动效的设置运行。每个画面开启独立浏览器上下文。外部请求会被拦截，当前 PDF 样本无需可选的网络印章目录。等待编辑器就绪、字体加载及相邻截图完全一致后再记录结果。所有场景成功后整体移动临时基准目录，已有目录不会被覆盖。采集不会调用 KOffice 渲染器，也不会写入 `../../aster`。

单独运行 `python3 scripts/gate_visual_parity.py --capture-reference --smoke` 可将五张复采探针写入 `target/verification/visual-baseline/smoke`。该目录仅用于分析参考端自身的波动，不会自动覆盖或替换完整矩阵。macOS arm64 首次复采中，PDF 保存按钮边缘有 5 个像素的最大通道差为 1，另外四类编辑器全部相同。当前验收使用同一组冻结金图，PDF 边缘仍需逐像素相同。在独立目录关闭 Chromium 局部栅格化后，280 帧中有 59 帧的合计 571 个像素变化，均为 1x。对受影响的 59 帧反序复采后，结果与关闭局部栅格化的第一次采集逐字节一致。该实验没有改动冻结基准或阈值。

再次采集可指定全新的 `--baseline` 目录。核验原版版本、字体、构建摘要、浏览器、场景、图像和边界后，评审 `manifest.json` 的 SHA-256，并将对应平台、架构、系统版本和模式的摘要登记到 `verification/baseline/visual.json`。脚本不会更新该文件。不要将候选截图写入参考目录，或为了让测试通过而更新摘要。

浏览器、React、WASM 和页面代码只用于外部对照。它们不参与任何 KOffice 产品构建、渲染或发行。
