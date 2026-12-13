# Mac Explorer Daily 1.16.0

本版把安卓手机放进主窗口浏览，并改用固定证书签名。

- 安卓手机直接在当前标签页中浏览，不再弹出单独窗口：与其他位置共用标签页、前进后退、地址栏、搜索框和侧边栏；地址栏显示“手机 › 存储 › 文件夹”，可逐级返回。手机仍为只读，可打开、保存或拖出文件。
- 改用固定的本地证书签名，以后更新不再丢失“完全磁盘访问权限”等系统授权。

## 下载与安装

从本仓库 Release 下载 DMG，将 Mac Explorer Daily.app 拖入应用程序。更新前退出旧版。支持 Apple Silicon 和 macOS 13+，使用本地自签名证书，未经 Apple 公证。从 1.15.1 或更早版本更新后，系统可能需要重新授权一次。

感谢 [上游作者 qixiaoyu27](https://github.com/qixiaoyu27) 及 [上游贡献者](https://github.com/qixiaoyu27/Mac-Explorer/graphs/contributors)；个人功能与集成由 [XIANG-z25](https://github.com/XIANG-z25) 维护。
