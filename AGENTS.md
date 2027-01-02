# 漫格 · macOS 原生工程协作指南

本目录是独立的 nativeCosmic 工程。所有相对路径均以本文件所在目录为起点。日常开发、构建、测试和打包都在这里完成。保留原 Python / Qt 工程供旧版互读验证。

## 开始工作

1. 阅读 [README.md](README.md)，了解当前版本、数据存储、兼容性与构建方式。
2. 对照本地的 `漫格桌面版开发规格.md` 确认任务编号、范围和验收条件。规格描述待开发功能。核实已完成的行为时，查看 [VERIFICATION.md](VERIFICATION.md)、源码和测试。
3. 检查工作区变更，保留用户正在进行的工作。只修改本次任务涉及的代码。新增依赖、重命名、调整目录或构建配置时，遵循用户授权范围。发现范围显著扩大时先说明原因和影响。

## 工程约定

- 新增 Swift 文件按[源码目录](GUIDE.md#源码目录)放入对应功能目录。Xcode 自动收录 `Studio/` 下的源码。命令行测试和视频基准通过 `Scripts/studio-sources.sh` 递归收集源码，仅排除应用入口 `Studio/App/App.swift`。
- 使用 Swift、SwiftUI 和 AppKit，最低支持 macOS 15。打开 `MangaStudio.xcodeproj`，选择 MangaStudio 和 My Mac。版本与应用标识见 `Studio.xcconfig`。
- 主编辑器保持单窗口布局，属性检查器位于侧栏。保留系统深浅色、减少动态效果和键盘输入行为。编辑文字时避免工具快捷键干扰输入法。
- 图层、文字、颜色、透明度等内容变更接入 `Studio/Editor/Studio.swift` 现有撤销与重做逻辑。连续拖动合并为一次操作。避免把无关业务继续堆入画布视图。
- 工程与素材类型见 `Studio/Documents/Document.swift`，页面集合见 `Studio/Documents/Publication.swift`。修改存储结构时检查旧稿读写、历史恢复和独立工程导出。
- 画布、缩略图和成品共用渲染逻辑。以原始画布尺寸和用户指定的输出参数渲染，避免窗口缩放或编辑手柄影响成品。
- 保持冷启动低于 2 秒的原有目标。避免在首帧同步执行耗时的字体枚举或素材处理。保持单窗口启动和项目库写入安全。
- 字体、图标、许可证、浏览器扩展和示例随本工程维护。避免引入指向旧工程目录的硬编码路径或符号链接。

## 构建与验证

在工程根目录运行。代码修改后执行原生构建和相关测试。

```sh
Scripts/build.sh Release
Scripts/test.sh -O
```

界面变更先运行 `Scripts/build.sh Debug`，再按范围执行下列检查。使用隔离测试库，保护用户作品。

| 命令 | 检查内容 |
|---|---|
| `Scripts/ui-test.sh` | 示例工程、编辑窗口和导出预览 |
| `Scripts/ui-test.sh --input` | 图层点击、焦点和文字输入 |
| `Scripts/ui-test.sh --navigation` | 项目打开、返回、保存和文件夹拖放 |
| `python3 Tests/startup.py` | Release 首帧耗时 |

旧版互读验证可通过 `SBE_LEGACY_ROOT` 显式指定旧版工程。原生构建无需旧版环境。不要将 `.build/` 或 `dist/` 加入版本控制。

## 本地打包硬性规定

- 每次打包成功后只保留最新一套发行产物，固定为 `dist/漫格.app` 和 `dist/漫格.dmg`。禁止按版本号、日期、功能名另建目录，禁止并排打包、改名留副本或将旧包转存到其他目录。
- 先运行 `Scripts/build.sh Release`，再运行 `Scripts/package.sh --built`。新版应用签名和镜像校验通过后才能替换。打包失败保留上次可用产物。打包结束清理临时副本。修改打包脚本后运行 [`Tests/package.sh`](Tests/package.sh) 验证替换、回滚和清理。
- 交付前检查 `dist/`，确认没有旧版应用、安装包或历史分发目录。只清理本工程的发行产物，保护用户作品、项目库、扩展、源码、测试资料与无关文件。历史验收记录中的旧路径和并排打包命令仅供追溯。

## Git 与交付

- 默认留在当前分支。仅按明确要求创建分支、合并到 main、推送、创建 PR 或打发布标签。不要强制推送、重写历史或手动触发发布工作流。
- 发布 GitHub 正式版时，在最终打包后运行 [`Scripts/sign-update.swift`](Scripts/sign-update.swift)，按 [发布更新](GUIDE.md#发布更新) 同时上传通用 DMG 和 `MangaStudio-update.json`。每次重新打包都需重新签名。沿用发布钥匙串中的原密钥，禁止上传私钥。公开后用隔离测试库验证下载、原位替换和重启。
- 仅涉及文档和配置的提交沿用 `[skip ci]` 标记。
- 交付时报告改动范围、验证结果及未验证项。功能完成后按对应任务更新状态，将实际测量和复测步骤记入 `VERIFICATION.md`。纯文档修改检查路径、命令和链接。
- 保留历史记录。若恢复使用旧版 `ROADMAP.md`，更新前统计非空行。超过 150 行时先征得用户同意再归档已完成条目，保留全部在办、待办及最近约 40 行上下文。平时无需读取 `archive/`。

本指南迁自 Speech Bubble Editor 的 `AGENTS.md`，原始提交为 `a89412f`。本地 `Docs/AGENTS.legacy.md` 供历史对照。原生版的技术栈、构建命令和文档入口以本指南为准。
