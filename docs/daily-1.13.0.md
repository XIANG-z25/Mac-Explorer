# Mac Explorer Daily 1.13.0

本版基于上游 Mac Explorer 1.11.0，继续使用原生 Swift/AppKit，保留 Daily 的独立应用标识和个人设置。

- 整合上游 1.11.0：可从压缩包预览窗口直接把文件拖到 Explorer 或 Finder 解压（[@qixiaoyu27](https://github.com/qixiaoyu27)，[db9b909](https://github.com/qixiaoyu27/Mac-Explorer/commit/db9b909)）。OneDrive 位置仍由 Finder 处理，不接受拖入。
- Mounty 以读写方式重新挂载到 `~/.mounty` 的硬盘现在保留在侧栏，可直接浏览和推出，无需再去 Finder；挂载变化后约 2 秒内更新侧栏。
- 安卓“保存到 Mac”整批文件夹只建立一次 USB 会话，不再为每个文件和子文件夹单独启动读取进程，大量小文件的文件夹保存明显更快；仍先写入临时目录，失败或取消时不留下半成品，不覆盖已有文件。
- 侧栏的已挂载磁盘改为后台读取并在窗口间共享，展开文件夹、切换隐藏项目或挂载变化时不再在主线程逐个查询磁盘容量；NAS 离线或响应慢时界面不再卡住。
- 挂载变化检测只读取一次挂载表，同时判断只读卷。
- 修复 1.10.1 合并后“系统文件查看器接入”写入上游应用标识的问题：Daily 现在登记、识别并恢复自己的应用标识。“打开方式”不再列出 Daily 自身。
- 修复批量重命名检查完成后状态栏仍显示“正在检查重命名…”。
- 传输文件窗口在前一个提示已处理时继续显示后续任务的提示，不会卡住排队。

## 下载与安装

从本仓库 Release 下载 DMG，将 Mac Explorer Daily.app 拖入应用程序。更新前退出旧版。支持 Apple Silicon 和 macOS 13+，使用 ad-hoc 签名，未经 Apple 公证。

感谢 [上游作者 qixiaoyu27](https://github.com/qixiaoyu27) 及 [上游贡献者](https://github.com/qixiaoyu27/Mac-Explorer/graphs/contributors)；个人功能与集成由 [XIANG-z25](https://github.com/XIANG-z25) 维护。
