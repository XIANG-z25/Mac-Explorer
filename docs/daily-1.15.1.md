# Mac Explorer Daily 1.15.1

本版提升大文件夹的响应速度和长期运行的稳定性。

- 大文件夹按类型排序或分组明显加快：5 万个文件从约 14 秒降到 1 秒内；按名称、日期和大小排序，以及读取上万个文件的文件夹也更快。
- 滚动和刷新文件列表时不再为每一行重复查询默认打开程序；在别处更改默认程序后，回到窗口或刷新即可更新图标。
- 生成图标的辅助进程崩溃时不再连带 Explorer 退出；它卡住时（例如 NAS 无响应）会自动重启，后续图标不再一直加载不出来。
- 补全 NAS 回收站和重命名相关提示的英文与繁体中文翻译。

## 下载与安装

从本仓库 Release 下载 DMG，将 Mac Explorer Daily.app 拖入应用程序。更新前退出旧版。支持 Apple Silicon 和 macOS 13+，使用 ad-hoc 签名，未经 Apple 公证。

感谢 [上游作者 qixiaoyu27](https://github.com/qixiaoyu27) 及 [上游贡献者](https://github.com/qixiaoyu27/Mac-Explorer/graphs/contributors)；个人功能与集成由 [XIANG-z25](https://github.com/XIANG-z25) 维护。
