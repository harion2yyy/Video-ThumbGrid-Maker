# Video ThumbGrid Maker

![macOS](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple)
![SwiftUI](https://img.shields.io/badge/SwiftUI-Native-F05138?logo=swift)
![Version](https://img.shields.io/badge/Version-v1.0.0-0A84FF)

一款原生 macOS 视频网格缩略图（Contact Sheet）批量生成工具，采用现代系统设置卡片与分栏风格设计，专为高效整理本地视频库打造。

## 界面预览

### 1. 主界面与实时预览
![主界面预览](assets/main.jpg)

### 2. 系统设置与批量导出
| 偏好设置面板 | 批量导出进度 |
| :---: | :---: |
| ![偏好设置](assets/settings.jpg) | ![导出进度](assets/export.jpg) |

## 核心特性

- **原生 macOS 界面**：简洁的左右分栏与分组卡片交互，全面支持简体中文与深色模式。
- **递归子文件夹导入**：支持直接拖入多层级母文件夹，自动扫描所有子目录中的视频文件。
- **原目录就地导出**：自动按行列配置生成 `_grid_行x列` 缩略图，并保存回各视频所在的原文件夹（也支持自定义输出目录）。
- **原生表格交互**：支持鼠标框选、`⌘ / ⇧` 多选、键盘 `Delete` 移除以及右键在 Finder 中定位。
- **轻量化单窗口体验**：关闭主窗口即自动退出应用，不残留后台进程。

## 安装与使用

### 直接下载（推荐）
前往 [Releases v1.0.0](https://github.com/harion2yyy/Video-ThumbGrid-Maker/releases/tag/v1.0.0) 下载 `.zip` 压缩包，解压后将 `Video ThumbGrid Maker.app` 拖入「应用程序」文件夹即可使用。

### 从源码运行与打包
在项目根目录运行以下命令即可直接用 Xcode 打开调试：

    xed .

或在终端一键编译并打包独立的 `.app` 应用：

    bash Scripts/package-app.sh

## 开源协议

本项目基于原开源项目重构为纯 macOS 独立版本，保留根目录下的 `LICENSE` 协议文件。
