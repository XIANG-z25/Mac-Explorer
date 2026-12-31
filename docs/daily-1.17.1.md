# Mac Explorer Daily 1.17.1

本版引入上游 1.16.0 的性能改进，加快读取文件夹、复制与移动、搜索，并修复向外接硬盘复制文件夹失败的问题。

## 更快的文件操作

- 打开文件很多的文件夹更快，外接硬盘最明显：2000 个文件的 exFAT 文件夹从 0.5 秒以上降到 0.1 秒内，NTFS 硬盘耗时降到约四成。（[@qixiaoyu27](https://github.com/qixiaoyu27)，[b51db4f](https://github.com/qixiaoyu27/Mac-Explorer/commit/b51db4f912748413718ccdd0424914c61b12906a)、[8f8a810](https://github.com/qixiaoyu27/Mac-Explorer/commit/8f8a810103744ee0437d6cda63736f4d20fc0aee)；[@XIANG-z25](https://github.com/XIANG-z25)，[3abcf36](https://github.com/XIANG-z25/Mac-Explorer/commit/3abcf36346af29d0c27e52210117fbeae3613576)）
- 一次复制或移动大量小文件更快：在 Mac 内置磁盘上复制 1000 个文件从约 1.1 秒降到 0.2 秒，移动从约 0.5 秒降到 0.1 秒，复制 2 万个文件的文件夹从约 8.5 秒降到 3.3 秒。（[@qixiaoyu27](https://github.com/qixiaoyu27)，[b51db4f](https://github.com/qixiaoyu27/Mac-Explorer/commit/b51db4f912748413718ccdd0424914c61b12906a)、[8f8a810](https://github.com/qixiaoyu27/Mac-Explorer/commit/8f8a810103744ee0437d6cda63736f4d20fc0aee)）
- 在 2 万个文件中搜索文件名从约 0.4 秒降到 0.1 秒内，结果和顺序不变。（[@XIANG-z25](https://github.com/XIANG-z25)，[3abcf36](https://github.com/XIANG-z25/Mac-Explorer/commit/3abcf36346af29d0c27e52210117fbeae3613576)）

## 外接硬盘

- 修复文件夹无法复制或移动到 exFAT、FAT32 和 NTFS 硬盘，以及无法在这些硬盘内复制的问题，不再提示“文件内容校验失败”。（[@XIANG-z25](https://github.com/XIANG-z25)，[8dff261](https://github.com/XIANG-z25/Mac-Explorer/commit/8dff261df2d5787bf9e2751b709c99973ed1ed4f)）
- 复制到 HFS+、exFAT、FAT32 和 NTFS 硬盘时，不再因日期误报“无法保留全部文件属性”。（[@XIANG-z25](https://github.com/XIANG-z25)，[8dff261](https://github.com/XIANG-z25/Mac-Explorer/commit/8dff261df2d5787bf9e2751b709c99973ed1ed4f)）
- 从这些硬盘复制文件夹到 Mac 时，不再留下多余的 `._` 隐藏文件，移动后源文件夹会完整移除；以前留下的这类文件也不影响再次复制到外接硬盘。（[@XIANG-z25](https://github.com/XIANG-z25)，[8dff261](https://github.com/XIANG-z25/Mac-Explorer/commit/8dff261df2d5787bf9e2751b709c99973ed1ed4f)）

## 其他改进

- 复制到拒绝写入部分属性的 NAS 时，多个文件的提示依次显示，可以选择本次复制中同名属性不再重复询问。（[@qixiaoyu27](https://github.com/qixiaoyu27)，[964eef0](https://github.com/qixiaoyu27/Mac-Explorer/commit/964eef007df063d2777a3890f16b58faa5c409e3)）
- 可以打开 `/tmp`、`/private/etc` 等经系统链接到达的文件夹，不再提示“不是文件夹”。（[@XIANG-z25](https://github.com/XIANG-z25)，[3abcf36](https://github.com/XIANG-z25/Mac-Explorer/commit/3abcf36346af29d0c27e52210117fbeae3613576)）

## 下载与安装

从本仓库 Release 下载 DMG，将 Mac Explorer Daily.app 拖入应用程序。更新前退出旧版。支持 Apple Silicon 和 macOS 13+，使用本地自签名证书，未经 Apple 公证。

感谢 [上游作者 qixiaoyu27](https://github.com/qixiaoyu27) 及 [上游贡献者](https://github.com/qixiaoyu27/Mac-Explorer/graphs/contributors)；个人功能与集成由 [XIANG-z25](https://github.com/XIANG-z25) 维护。
