<p align="center">
  <img src="icons/InkCat.png" width="128" height="128" alt="漫格的墨猫图标">
</p>

<h1 align="center">漫格</h1>

<p align="center">macOS 原生漫画编辑器，支持多页排版、对白气泡和配音视频制作。</p>

<p align="center">
  <strong><a href="https://github.com/pipixiaa22/ckreyApp/releases/latest">下载最新版</a></strong>
  &nbsp;·&nbsp; <a href="GUIDE.md">使用指南</a>
  &nbsp;·&nbsp; <a href="https://github.com/pipixiaa22/ckreyApp/issues">反馈问题</a>
</p>

## 漫画编辑

导入图片，编排分格和图层，直接在画布上调整气泡和尾巴。选中气泡后，按住 ⌥ 滚动调整大小，按住 ⌘ 滚动调整字号。支持中文横排、竖排与跨页修改对白。

![《望潮岬》的双联气泡与悬浮工具条，右侧可选形状、调整描边和尾巴](Docs/screenshots/editor.png)

## 视频工作台

逐句录音或导入配音，在时间线上安排对白、转场和配乐，再导出 MP4 视频与 SRT 字幕。

![视频工作台中的编号开关、对白顺序、本句设置和画面、对白、配乐时间线](Docs/screenshots/video.png)

## 多平台导出

按页导出图片、拼接长图，或将整部漫画导出为 PDF、CBZ。可用 Apple 本地翻译或 Google 翻译制作英文图片，对照原稿修改译文，气泡大小随文字自动调整。

通过浏览器扩展，可为抖音和快手分别选择原文或英文图片，自选封面并预填描述、话题和发布时间，最后在网页确认发布。

![多平台导出面板，抖音选择原文，快手选择英文，左侧预览英文气泡](Docs/screenshots/export.png)

漫画编辑、录音和本地导出均可离线使用。

## 智能存储

在「设置 → 项目存储」先试压，再选择手动整理或自动优化闲置项目。图片按需无损还原，保留历史版本。自动优化默认关闭。**压缩后的项目库需用 1.5.7 或更新版本打开**，旧版请使用导出的独立工程。[了解适用范围与备份方式](GUIDE.md#智能存储)

## 安装

支持 **macOS 15 及以上版本**，兼容 Apple Silicon 和 Intel。

打开下载的 DMG 文件，将「漫格」拖入「应用程序」。安装包使用本机签名，尚未通过 Apple 公证。

**软件更新**　1.5.3 或更早版本需手动安装一次。自 1.5.4 起，可在「漫格 → 检查更新…」查看新版说明并确认更新，也可在设置中开启[自动下载，退出时安装](GUIDE.md#软件更新)。

初次使用时，可从镜像的「示例工程」文件夹中任选一个 `.sbe` 文件，拖入项目库。

开发者可查看[源码目录](GUIDE.md#源码目录)和[构建说明](GUIDE.md#从源码构建)。

## 许可证

漫格基于 Long Weekend Labs 的 Speech Bubble Editor 4.6.0，遵循 [GNU GPL v3](LICENSE)。

智能存储使用 [libwebp 1.6.0](Vendor/Notices)，采用 BSD 许可。
