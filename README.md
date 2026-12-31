<div align="center">
  <img src="design/icon-selected-mirrored.png" width="96" alt="Mac Explorer Daily 图标">
  <h1>Mac Explorer Daily</h1>
  <h3>Windows 风格的 Mac 文件管理器 · 个人日常版</h3>
  <p>在 <a href="https://github.com/qixiaoyu27/Mac-Explorer">Mac Explorer</a> 的基础上，加入安卓手机、OneDrive、Keka 解压、NTFS 硬盘等日常需要的功能。<br>原生 Swift / AppKit，与上游版本互不干扰，可以同时安装。</p>
  <p>
    <a href="https://github.com/XIANG-z25/Mac-Explorer/releases/latest"><strong>下载最新版</strong></a> &nbsp;·&nbsp;
    <a href="#daily-有什么不同">功能一览</a> &nbsp;·&nbsp;
    <a href="#下载与安装">安装说明</a> &nbsp;·&nbsp;
    <a href="#更新记录">更新记录</a>
  </p>
  <p>
    <a href="https://github.com/XIANG-z25/Mac-Explorer/releases/latest"><img src="https://img.shields.io/github/v/release/XIANG-z25/Mac-Explorer?label=Daily&amp;color=2f6feb" alt="最新版本"></a>
    <img src="https://img.shields.io/badge/platform-macOS%2013%2B-007ec6" alt="macOS 13+">
    <img src="https://img.shields.io/badge/chip-Apple%20Silicon-0e7490" alt="Apple Silicon">
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-4c8a10" alt="AGPL-3.0"></a>
    <a href="native/README.md"><img src="https://img.shields.io/badge/language-Swift-8641a5?logo=swift&amp;logoColor=white" alt="Swift"></a>
  </p>
</div>

<br>

![Mac Explorer Daily 主窗口](docs/images/daily/main-light.png)

从 Windows 换到 Mac，最想念的往往是资源管理器：多个标签页、一眼看清的地址栏、熟悉的剪切粘贴。[Mac Explorer](https://github.com/qixiaoyu27/Mac-Explorer) 把这些习惯带到了 Mac 上；**Daily** 是我自己每天在用的分支，在它的基础上补齐了手机、网盘、压缩包和移动硬盘这些日常场景。

## Daily 有什么不同

| | Daily 增加的功能 |
| --- | --- |
| 📱 **安卓手机** | USB 连接后直接在主窗口里浏览、搜索、保存照片和文件，无需额外安装软件 |
| ☁️ **OneDrive 与云盘** | 侧栏直接打开 OneDrive，显示每个文件的同步状态，可按需下载或释放空间 |
| 🔍 **更强的搜索** | 搜索文件内容，支持 `大小:>1GB`、`修改日期:本周`、`类型:图片` 等条件 |
| 🗜️ **Keka 解压** | 双击压缩包交给 Keka 解压，编码、密码和解压位置按 Keka 的设置处理 |
| 💽 **NTFS 硬盘** | 配合 Mounty 读写挂载的硬盘直接出现在侧栏，插上即可浏览、拷贝和推出 |
| 🗄️ **NAS** | 批量重命名更快，右键「移入 NAS 回收站」，可撤销 |
| ⚡ **大文件夹** | 5 万个文件按类型排序或分组不到 1 秒，上万张照片的手机相册几秒打开 |
| 🔐 **保留授权** | 固定证书签名，更新后不必重新授予「完全磁盘访问权限」 |

上游的多标签、目录树、八种视图、快速预览、撤销重做、深浅色主题、Git / SVN 状态等功能也都保留。

## 安卓手机，就在主窗口里

![在主窗口中浏览安卓手机](docs/images/daily/android-light.png)

用数据线连接手机，在手机上选择「文件传输」，然后点侧栏的 **安卓手机（USB）**：

- **和本地文件夹一样浏览**：手机占用一个普通标签页，前进、后退、向上、刷新都能用；地址栏显示「手机 › 存储 › 文件夹」，点任意一级的 `›` 可以直接跳到别的存储或子文件夹。
- **照片一目了然**：照片和视频显示缩略图，可切换大图标或详细信息视图，按名称、日期、类型、大小排序；在搜索框输入文字即可过滤当前文件夹。
- **保存到 Mac**：选中文件后点「保存到」，或直接拖到 Explorer 窗口。整批文件夹一次保存，状态栏显示进度和速度，可随时取消，不会覆盖 Mac 上的同名文件。
- **又快又稳**：所有窗口共用一个 USB 连接，大文件夹分批读取；离开手机页面一分钟后自动断开，不占着手机。

自带 libmtp / libusb，不需要另装 Android File Transfer 等软件。目前为**只读**，不能向手机写入、改名或删除。

## 搜索：文件名、内容和条件

![按条件搜索](docs/images/daily/search-light.png)

在搜索框里可以直接组合条件，也可以和普通文字一起用：

| 写法 | 含义 |
| --- | --- |
| `大小:>1GB` | 大于 1 GB 的文件 |
| `修改日期:本周` · `修改日期:2026-01-01..2026-03-31` | 按修改时间筛选 |
| `类型:图片` · `扩展名:pdf` | 按种类或扩展名筛选 |
| `名称:报告` · `内容:预算` | 只匹配文件名，或只搜索文件内容 |

文件内容搜索使用 macOS 的 Spotlight 索引，不需要等待扫描；也接受繁体中文和英文关键字。

## OneDrive 与云盘

OneDrive 在侧栏和地址栏中直接打开，不再跳转到 Finder；新建、复制、移动、重命名和删除到回收站都和普通文件夹一样。OneDrive、iCloud 云盘以及 `~/Library/CloudStorage` 下的其他云盘还会显示同步状态：

- 详细信息视图多一列 **状态**：仅联机、在此设备上可用、正在同步、同步错误；其他视图在图标左下角标出。
- 浏览时**不会自动下载**「仅联机」的文件，缩略图和预览只读取已下载的文件。
- 右键 **下载到此设备** 或 **释放空间**；共享、版本历史等可通过「在 Finder 中显示」使用。

## 压缩包交给 Keka

安装 [Keka](https://www.keka.io/) 后，双击、回车或在地址栏打开压缩包都会直接交给 Keka 解压，解压位置、文件名编码、密码和排队都按 Keka 的设置。右键还有 **用 Keka 解压**（可多选）和 **查看压缩包内容**。没有安装 Keka 时，使用 Explorer 自带的解压。

## NTFS 移动硬盘

macOS 默认只能读取 NTFS 硬盘。安装 [Mounty](https://mounty.app/) 后，它会把 NTFS 硬盘以可读写方式重新挂载到 `~/.mounty`，Daily 会把这些硬盘直接显示在侧栏「此电脑」下，可浏览、拷贝和推出，挂载变化约 2 秒内更新，不用再打开 Finder。这类硬盘上的文件也会显示真实的创建日期，复制到 Mac 时一并保留。

想做到**插上即可写**：在 Mounty 里为这块硬盘勾选自动挂载（中文界面显示为「自动安装」），并开启「登录时自动启动」。

## 熟悉的 Windows 操作

<table>
  <tr>
    <td width="50%"><img src="docs/images/daily/photos-light.png" alt="超大图标查看照片"></td>
    <td width="50%"><img src="docs/images/daily/photos-dark.png" alt="深色模式"></td>
  </tr>
  <tr>
    <td align="center"><sub>超大图标浏览照片</sub></td>
    <td align="center"><sub>深色模式</sub></td>
  </tr>
</table>

- **多标签页**：每个标签页保留自己的位置和历史，⌘T 新建。
- **打字定位**：在文件列表里直接输入字母或数字，跳到名称以此开头的文件，按 `Tab` 切换匹配项。
- **地址栏**：逐级 `›` 跳转，也可以直接输入或粘贴路径，包括 `\\192.168.1.10\共享` 这样的 Windows 共享地址。
- **侧栏**：右边缘可拖动调整宽度；拖动文件时高亮可放入的位置，也可以直接拖进回收站。
- **八种视图**：超大图标到详细信息，每个文件夹记住自己的布局与排序，可按日期、类型等分组。
- **剪切、粘贴、撤销**：延续 Windows 的操作顺序；重名时不会静默覆盖，删除进入回收站。
- **快速预览**：按空格查看文件，右侧还有详细信息窗格和预览窗格。
- **外观与语言**：浅色、深色或跟随系统；简体中文、繁体中文和英文。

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

</details>

## 下载与安装

1. 打开 [最新版本](https://github.com/XIANG-z25/Mac-Explorer/releases/latest)，下载 **Mac-Explorer-Daily-版本号-mac-arm64.dmg**。
2. 退出旧版，打开 DMG，把 **Mac Explorer Daily.app** 拖入「应用程序」并替换，原有设置会保留。
3. 应用使用本地自签名证书，未经 Apple 公证。第一次打开如被系统阻止，请在「系统设置 → 隐私与安全性」中点「仍要打开」。
4. 建议在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中加入 Mac Explorer Daily，避免反复询问文件夹权限；以后更新无需重新授权。

**系统要求**：Apple Silicon（M 系列）· macOS 13 或更高版本。附件同时提供 ZIP 和 `SHA256SUMS.txt`。

**可选配套软件**

| 软件 | 用途 | 说明 |
| --- | --- | --- |
| [Keka](https://www.keka.io/) | 解压各种压缩包 | 未安装时使用 Explorer 自带的解压 |
| [Mounty](https://mounty.app/) | 读写 NTFS 硬盘 | 需要 macFUSE 和 ntfs-3g，安装方法见 Mounty 官网；Mounty 同样需要「完全磁盘访问权限」 |

> Daily 的应用标识是 `local.zx.macexplorer.daily`，与上游 Mac Explorer 分开保存设置。上游的一键安装脚本安装的是上游版本，Daily 请使用本仓库的下载包。

## 更新记录

| 版本 | 主要变化 |
| --- | --- |
| [1.17.2](docs/daily-1.17.2.md) | 打开文件夹后可直接打字定位、用方向键选择；图标等视图会自动滚动到选中的文件 |
| [1.17.1](docs/daily-1.17.1.md) | 读取文件夹、复制与移动、搜索大幅加快；修复文件夹无法复制到 exFAT、FAT32、NTFS 硬盘 |
| [1.17.0](docs/daily-1.17.0.md) | 打字定位文件、可调侧栏宽度、拖进侧栏回收站、Windows 共享地址；NTFS 硬盘显示真实创建日期 |
| [1.16.1](docs/daily-1.16.1.md) | 修复手机列表第一项被列标题遮住；手机地址栏每一级都有 `›` 菜单 |
| [1.16.0](docs/daily-1.16.0.md) | 安卓手机移进主窗口的标签页；固定证书签名，更新不丢失授权 |
| [1.15.1](docs/daily-1.15.1.md) | 大文件夹排序、分组大幅加快；图标进程出错不再影响主程序 |
| [1.15.0](docs/daily-1.15.0.md) | 压缩包交给 Keka 解压 |
| [1.14.1](docs/daily-1.14.1.md) | 内容搜索无结果时不再等待 |
| [1.14.0](docs/daily-1.14.0.md) | OneDrive 直接浏览与云盘状态；Spotlight 内容搜索与条件搜索；安卓浏览提速 |
| [1.13.0](docs/daily-1.13.0.md) | 整合上游 1.11.0；Mounty 硬盘显示在侧栏；安卓批量保存提速 |
| [1.12.0](docs/daily-1.12.0.md) | 安卓 USB 浏览与保存；NAS 批量重命名和 NAS 回收站 |

完整的下载包见 [Releases](https://github.com/XIANG-z25/Mac-Explorer/releases)。

<details>
<summary>版本策略</summary>

<a id="版本策略"></a>

采用 SemVer：兼容修复更新 PATCH，兼容功能更新 MINOR，不兼容变更更新 MAJOR。版本号仅在正式发布到 GitHub 时更新，日常开发、测试和本地构建不递增；已发布版本、tag 和附件不覆盖。

</details>

## 从源码构建

需要 macOS 13+、Xcode Command Line Tools 和 Python 3；安卓组件还需要 `pkgconf`，首次构建会下载并校验固定版本的 libmtp / libusb。

```sh
python3 -I native/scripts/build.py --personal
python3 -I native/scripts/package-release.py --personal --app 'native/output/personal/Mac Explorer Daily.app'
```

版本号在 `native/PERSONAL_VERSION`。登录钥匙串里有名为 `Mac Explorer Daily Local Signing` 的代码签名证书时用它签名，否则使用 ad-hoc 签名（每次更新后需要重新授权）。更多说明见 [开发文档](native/README.md)。

## 致谢与许可

Daily 基于 [qixiaoyu27/Mac-Explorer](https://github.com/qixiaoyu27/Mac-Explorer)，感谢上游作者及 [所有贡献者](https://github.com/qixiaoyu27/Mac-Explorer/graphs/contributors)。Daily 的个人功能由 [XIANG-z25](https://github.com/XIANG-z25) 维护；上游通用功能的问题请反馈到 [上游仓库](https://github.com/qixiaoyu27/Mac-Explorer/issues)。

[AGPL-3.0 开源许可](LICENSE) · 界面图标包含 [Lucide artwork（ISC）](native/ICON-LICENSE.txt)
