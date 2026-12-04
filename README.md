> **Mac Explorer Daily · 个人维护分支（1.13.0）**
>
> 基于 [qixiaoyu27/Mac-Explorer 1.11.0](https://github.com/qixiaoyu27/Mac-Explorer/tree/v1.11.0)，保留个人版功能、独立应用标识和设置。由 [XIANG-z25](https://github.com/XIANG-z25) 维护；感谢上游作者及贡献者。
>
> [下载个人版 DMG / ZIP](https://github.com/XIANG-z25/Mac-Explorer/releases/latest) · [本次更新](docs/daily-1.13.0.md) · 源码分支：`zx/daily-native`。下方界面介绍来自上游，个人版差异以更新说明为准。

<div align="center">
  <img src="design/icon-selected-mirrored.png" width="88" alt="Mac Explorer 图标">
  <h1>Mac Explorer</h1>
  <p><strong>简体中文</strong> &nbsp;·&nbsp; <a href="README.zh-TW.md">繁體中文</a> &nbsp;·&nbsp; <a href="README.en.md">English</a></p>
  <h3>熟悉的操作，Mac 的体验。</h3>
  <p>一款原生 macOS 文件管理器，让熟悉的 Windows 文件管理习惯，在 Mac 上继续。<br>从工作文档到生活照片，为每天与文件打交道的你而做。</p>
  <p>
    <a href="#下载与安装"><strong>一键安装</strong></a> &nbsp;·&nbsp;
    <a href="#日常所需触手可及">功能一览</a> &nbsp;·&nbsp;
    <a href="https://github.com/XIANG-z25/Mac-Explorer/releases">更新记录</a>
  </p>
  <p>
    <img src="https://img.shields.io/badge/platform-macOS%2013%2B-007ec6" alt="macOS 13+">
    <img src="https://img.shields.io/badge/chip-Apple%20Silicon-0e7490" alt="Apple Silicon">
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-4c8a10" alt="AGPL-3.0 license"></a>
    <a href="native/README.md"><img src="https://img.shields.io/badge/language-Swift-8641a5?logo=swift&amp;logoColor=white" alt="Swift"></a>
    <a href="native/README.md"><img src="https://img.shields.io/badge/interface-AppKit-d05b23" alt="AppKit"></a>
  </p>
</div>

<br>

![Mac Explorer 界面预览](docs/images/explorer-light-0.1.53.png)

<p align="center"><sub>图示为早期版本，当前版本界面以实际应用为准。</sub></p>

换到 Mac，有很多值得喜欢的新体验，也有一些早已顺手的习惯：沿着目录树找文件，复制一段路径直达目的地，在几个文件夹之间剪切、粘贴。Mac Explorer 希望把这些习惯接续下来，让你把注意力留给手头的事情。

无论是整理一周的下载、挑选旅行照片，还是在多个项目之间切换，你都可以用熟悉的方式开始，再慢慢把视图、工具栏和快捷键调整成自己的样子。

<table>
  <tr>
    <td align="center" width="112"><a href="https://llm.ching-jade.com/home"><img src="docs/images/qingyu-api-logo.png" width="72" alt="青玉 API"></a></td>
    <td>
      <strong>青玉 API</strong><br>
      这是我们自己的 AI API 中转站，主打一个便宜量大，欢迎和同行比价。不管是写代码、跑脚本，还是处理日常工作，想用就用不用心疼。<br>
      <a href="https://llm.ching-jade.com/home"><strong>不管用不用，先点进来看看价格吧～</strong></a>
    </td>
  </tr>
</table>

## 下载与安装

1. 前往 [个人版下载页面](https://github.com/XIANG-z25/Mac-Explorer/releases/latest)，下载 **Mac-Explorer-Daily-1.13.0-mac-arm64.dmg**。
2. 退出旧版，打开 DMG，把 **Mac Explorer Daily.app** 拖入「应用程序」并替换同名应用，保留 Daily 的偏好设置。
3. 安装包采用 ad-hoc 临时签名，未经 Apple 公证。如系统阻止打开，请确认下载来源后在「系统设置 → 隐私与安全性」允许打开。

支持 Apple Silicon（M 系列）和 macOS 13+。附件同时提供 ZIP 与 `SHA256SUMS.txt`。个人版请使用本仓库的下载包；上游的一键安装器安装的是上游应用。

个人版构建与打包：

```sh
python3 -I native/scripts/build.py --personal
python3 -I native/scripts/package-release.py --personal --app 'native/output/personal/Mac Explorer Daily.app'
```

个人版版本号在 `native/PERSONAL_VERSION`，普通上游构建仍使用 `native/VERSION`。安卓组件构建需要 `pkgconf`，首次构建会下载并校验固定版本的 libmtp/libusb。

## 日常所需，触手可及

文件管理贯穿一天里许多细小的时刻。找到刚下载的附件，确认一份文档，把整理好的资料交给同事——这些小事，值得一套顺手的工具。

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>浏览，有条不紊</h3>
      <p>资料在下载目录，成品在项目文件夹，参考内容又放在另一处。用多个标签页保留各自的位置，沿目录树浏览，或输入路径直达目的地。</p>
      <p>把常用文件夹固定到快速访问，也能导入 Finder 收藏夹，让熟悉的位置随手可达。</p>
    </td>
    <td width="50%" valign="top">
      <h3>查看，恰到好处</h3>
      <p>挑照片时看大图标，整理文档时看名称、日期和大小。八种视图适应不同内容，每个文件夹记住自己的布局与排序。</p>
      <p>不确定是不是要找的文件？按下空格快速预览，看过之后再决定。</p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>整理，顺手完成</h3>
      <p>把零散的下载归档，为文档改个清楚的名字，将准备好的资料打包。剪切、粘贴、拖放、重命名与撤销，延续熟悉的操作顺序。</p>
      <p>收到压缩包时，先浏览内容再决定解压；需要分享时，也可以直接创建 ZIP。</p>
    </td>
    <td width="50%" valign="top">
      <h3>习惯，由你定义</h3>
      <p>喜欢明亮清晰，或习惯深色环境，都可以选择，也可以跟随系统。简体中文、繁体中文与英文，让界面用你熟悉的语言表达。</p>
      <p>将常用操作留在工具栏，把快捷键调成顺手的组合，让工具配合你的节奏。</p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>不同位置，一处浏览</h3>
      <p>本机文稿、iCloud Drive、外接磁盘和网络共享，各有各的用途。用熟悉的导航方式访问这些位置，减少来回寻找入口。</p>
      <p>从个人资料到共享文件夹，让日常整理有一个清晰的起点。</p>
    </td>
    <td width="50%" valign="top">
      <h3>项目细节，随时查看</h3>
      <p>处理代码项目时，通过 Git / SVN 集成查看文件状态与差异，按需完成版本管理操作。</p>
      <p>不需要这些功能时，可以关闭检测，将注意力留给眼前的文件。</p>
    </td>
  </tr>
</table>

<br>

## 熟悉，也尊重你的选择

### 和 Finder 一起，各得其所

你可以继续使用 Finder，也可以在需要目录树、多标签或熟悉的剪切粘贴流程时打开 Mac Explorer。它们可以共存，不必一次改变所有习惯。文件夹访问权限仍由 macOS 管理，系统集成功能由你主动开启。

### 认真对待每一次整理

文件里装着工作成果，也可能是只拍过一次的照片。普通删除会进入系统回收站；复制、移动与解压遇到重名文件时，不会静默覆盖。处理文件时，让结果清楚、让必要的确认被看见，是我们看重的基本体验。

### 免费开源，一起慢慢打磨

你可以自由使用，也可以查看源代码、提出改进或参与开发。一处不顺手的交互、一条不够清楚的提示，都值得被认真讨论。我们希望在这些具体的小事里，让 Mac Explorer 越来越好用。

<details>
<summary>常用快捷键</summary>

| 操作 | 快捷键 |
| --- | --- |
| 复制 / 剪切 / 粘贴 | ⌘C / ⌘X / ⌘V |
| 新建标签页 | ⌘T |
| 前往文件夹 | ⇧⌘G |
| 搜索 | ⌘F |
| 重命名 | Return 或 F2 |
| 快速查看 | Space |
| 移到回收站 | ⌘⌫ |
| 打开设置 | ⌘, |

更多操作与自定义选项可在应用菜单和设置中查看。

</details>

## 反馈与参与

如果某一步让你停下来想了想，或某个熟悉的操作还不够顺手，欢迎 [告诉我们](https://github.com/qixiaoyu27/Mac-Explorer/issues)。描述你当时想做什么、遇到了什么，会帮助我们理解问题；报告故障时，请附上应用与 macOS 版本、复现步骤，并隐去私人信息。

也欢迎参与代码、测试和文档改进，相关说明见 [开发文档](native/README.md) 与 [贡献约定](AGENTS.md)。感谢每一位愿意花时间试用、反馈和贡献的人，让这个项目一点点变得更完善。

<details>
<summary>版本策略</summary>

<a id="版本策略"></a>

采用 SemVer：兼容修复更新 PATCH，兼容功能更新 MINOR，不兼容变更更新 MAJOR。版本号仅在正式发布到 GitHub 时更新，日常开发、测试和本地构建不递增；已发布版本、tag 和附件不覆盖。

</details>

---

[AGPL-3.0 开源许可](LICENSE) · 界面图标包含 [Lucide artwork（ISC）](native/ICON-LICENSE.txt)
