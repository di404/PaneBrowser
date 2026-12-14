<p align="center">
  <img src="Assets/icon.png" width="128" height="128" alt="PaneBrowser Icon">
</p>

<h1 align="center">PaneBrowser</h1>

<p align="center">
  一个基于 macOS 原生 WebKit 的极简分屏浏览器，把多个网页像便当盒一样装进同一个窗口里。<br>
  A lightweight native macOS WebKit split-pane browser with iTerm2-style recursive splitting and HiRes virtual viewport scaling.
</p>

## 为什么做这个

同时看多个直播、监控页或对照多个网页时，开一堆浏览器窗口既占空间、又有重复的标题栏，而换重型浏览器（Chromium / Firefox 系）动辄几百 MB 且功耗发热高。

**PaneBrowser** 直接调用 macOS 系统原生的 `AppKit + WebKit`，编译后体积仅几百 KB，省电且支持系统原生视频硬解。

## 核心特性

* **iTerm2 风格递归分屏**：在任意格子上向右（`⌘D`）或向下（`⌘⇧D`）切分，关闭当前格（`⌘W`）自动补位，每条分割线均可自由拖动，切分和调整都不会挤压或打乱其他窗口。
* **右键菜单零记忆操作**：所有分屏、交换位置、比例锁定、虚拟分辨率切换、刷新与隐藏顶栏都内置在每个格子的右键菜单中（若网页自身拦截了右键，可按住 `⌥ + 右键` 强制呼出）。
* **无缝交换窗口位置**：右键选择「交换位置」或点击顶栏 `⇄` 按钮，点选目标格子即可瞬间互换两个窗口的位置，直播画面与声音零重载、不中断。
* **虚拟分辨率缩放（渲高显低）**：不依赖会触发最小字号限制和重排的 `pageZoom`，而是让 `WKWebView` 以真实桌面分辨率（默认 `1280px`，可按格子单独切换 `1920px` 或原始比例）正常渲染，再由系统合成层等比投影到小格子中，哪怕缩到 200px 宽也绝不叠字或错位，鼠标点击坐标自动精准映射。
* **16:9 比例锁定与自适应空位**：为视频/直播格子开启「锁定 16:9 比例」后，拖动变窄时画面会等比收缩不再填黑边，多出的空间自动成为自适应空位（单格默认垂直居中、多格默认靠顶紧贴，可随时右键切换），悬停点击 `+` 即可在空位中继续加窗。
* **沉浸模式与状态记忆**：按 `⌘B` 一键隐藏顶栏和红黄绿按钮进入纯画面模式；所有格子共享同一份持久化 Cookie，并自动保存整棵分屏树、比例和网址，下次打开直接恢复。

## 安装与使用

需要 macOS（自带 Swift 编译器 / Xcode Command Line Tools）。

```bash
git clone https://github.com/di404/PaneBrowser.git
cd PaneBrowser
make install
```

安装完成后不会占用 `/Applications` 目录，也不会固定在程序坞中：
* 应用位置：`~/.local/share/panebrowser/PaneBrowser.app`
* 命令行入口：`~/.local/bin/panebrowser`

### 启动方式

```bash
# 直接打开（自动恢复上次的分屏布局和网址）
panebrowser

# 启动时直接打开多个网址
panebrowser https://example.com https://live.bilibili.com/123
```

也支持通过自定义协议 `panebrowser://open?url=<URL>` 外部唤起。

### 常用快捷键

| 快捷键 | 功能 |
| :--- | :--- |
| `⌘ D` | 当前格向右分屏 |
| `⌘ ⇧ D` | 当前格向下分屏 |
| `⌘ W` | 关闭当前格（仅剩一格时关闭窗口） |
| `⌘ ⌥ 方向键` | 在格子之间切换焦点 |
| `⌘ L` | 聚焦顶部地址栏 |
| `⌘ B` | 隐藏 / 显示顶部控制栏 |
| `⌘ R` | 刷新当前格 |
| `⌘ [` / `⌘ ]` | 当前格后退 / 前进 |
| `⌥ + 右键` | 强制弹出 PaneBrowser 右键菜单 |

### 卸载

```bash
make uninstall
```

## License

[MIT](LICENSE)
