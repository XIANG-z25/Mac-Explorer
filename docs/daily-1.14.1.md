# Mac Explorer Daily 1.14.1

本版修复 1.14.0 新搜索功能的两个问题。

- 搜索文件内容没有结果时，不再等待数秒才显示：此前在主目录等大型文件夹中需要约 10 秒，现在约 0.5 秒。未建立 Spotlight 索引的位置仍会立即提示无法搜索内容。
- 在已建立索引的大型文件夹中搜索且没有匹配项时，状态栏不再误报“已达到搜索上限”。

## 下载与安装

从本仓库 Release 下载 DMG，将 Mac Explorer Daily.app 拖入应用程序。更新前退出旧版。支持 Apple Silicon 和 macOS 13+，使用 ad-hoc 签名，未经 Apple 公证。

感谢 [上游作者 qixiaoyu27](https://github.com/qixiaoyu27) 及 [上游贡献者](https://github.com/qixiaoyu27/Mac-Explorer/graphs/contributors)；个人功能与集成由 [XIANG-z25](https://github.com/XIANG-z25) 维护。
