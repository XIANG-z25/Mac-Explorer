# Mac Explorer Daily 1.17.0

本版引入上游 1.11.1 至 1.16.0 中的六项改进，并修复 Mounty 挂载的 NTFS 硬盘不显示创建日期的问题。

## 引入自上游

- 在文件列表里直接输入字母或数字，即可选中名称以此开头的文件或文件夹；继续输入可缩小范围，按 `Tab` 切换到下一个匹配项，停顿超过 1 秒后重新开始。（[@qixiaoyu27](https://github.com/qixiaoyu27)，[5736b67](https://github.com/qixiaoyu27/Mac-Explorer/commit/5736b673117427f9e88d7531db71d6cf6ba33725)）
- 侧栏右边缘可以拖动，调整后的宽度会保存并同步到其他窗口。（[#59](https://github.com/qixiaoyu27/Mac-Explorer/pull/59)，[@liangzhaoliang95](https://github.com/liangzhaoliang95)；[@qixiaoyu27](https://github.com/qixiaoyu27)，[440a4b3](https://github.com/qixiaoyu27/Mac-Explorer/commit/440a4b32d7e24e76caa30e38d6ea61637f0a4a22)）
- 拖动文件时，侧栏会高亮可以放入的位置，也可以直接拖到侧栏的回收站；NAS 上的文件会移入 NAS 回收站。（[#65](https://github.com/qixiaoyu27/Mac-Explorer/pull/65)，[@liangzhaoliang95](https://github.com/liangzhaoliang95)）
- 地址栏、“网络”页和“连接服务器”支持 `\\192.168.1.10\共享` 这样的 Windows 共享地址。（[@qixiaoyu27](https://github.com/qixiaoyu27)，[7ae14a7](https://github.com/qixiaoyu27/Mac-Explorer/commit/7ae14a78ebad2ac5c03a04a2828d0defa4c9ad65)）
- 其他应用“在文件夹中显示”或打开文件夹时，默认在新标签页中打开，不打断当前浏览的位置；可在“设置 → 常规 → 启动位置”关闭。（[@qixiaoyu27](https://github.com/qixiaoyu27)，[7ec656e](https://github.com/qixiaoyu27/Mac-Explorer/commit/7ec656e3d997d1ac9b47504df10025de2962c569)）
- 查看旧 ZIP 压缩包的内容时，中文文件名不再显示为乱码。（[@qixiaoyu27](https://github.com/qixiaoyu27)，[3292bec](https://github.com/qixiaoyu27/Mac-Explorer/commit/3292bec167288848fe02fe673709ceb000682f3b)）

## NTFS 硬盘的日期

- Mounty 挂载的 NTFS 硬盘会显示真实的创建日期，不再显示为 1970/1/1；排序、分组和属性同样使用该日期。
- 从这类硬盘复制或移动文件到 Mac 时保留原创建日期，不再变成 1970 年。
- 复制文件到这类硬盘时，创建日期记为复制时间，不再写入错误的 1601 年；以前写错的日期可以正常显示。

## 其他修复

- 连续两次操作失败时，显示最近一次的原因，不再停留在前一次的提示。

## 下载与安装

从本仓库 Release 下载 DMG，将 Mac Explorer Daily.app 拖入应用程序。更新前退出旧版。支持 Apple Silicon 和 macOS 13+，使用本地自签名证书，未经 Apple 公证。

感谢 [上游作者 qixiaoyu27](https://github.com/qixiaoyu27) 及 [上游贡献者](https://github.com/qixiaoyu27/Mac-Explorer/graphs/contributors)；个人功能与集成由 [XIANG-z25](https://github.com/XIANG-z25) 维护。
