# 絵空 Esora

NovelAI 第三方绘图客户端，Windows 版，简体中文界面。可以用 NovelAI 官方的持久令牌，也可以用兼容 NovelAI 接口的第三方服务。

> Esora 不是 NovelAI 官方产品，和 NovelAI 没有关系。

## 能做什么

- **生成**：布局和用语照 NovelAI 官网，从官网过来不用重新学。模型从 V3 到 V5 都有，支持多角色提示词和角色位置、质量词和负面预设、标签补全、权重高亮、提示词片段，生成时能实时预览。
- **以图生图**：图生图、局部重绘、聚焦重绘、Vibe 迁移、精准参考。
- **图片工具**：增强、变体、放大，以及导演工具（移除背景、线稿、草图、上色、表情、去杂物）。
- **画布**：画笔、选区、图层、扩图，还能放 3D 模型图层（VRM、PMX、glb）摆姿势。
- **存图**：每张图自动存盘。服务器返回的 PNG 原样保存，参数都在图里。
- **图库**：按日期、文件夹翻图，搜提示词和种子，收藏，一键复用参数，删除时移到回收站。
- 把图片拖进窗口或粘贴进来，能读出里面的参数。

## 系统要求

Windows 10 或 Windows 11，64 位。

## 安装

在 [GitHub Releases](https://github.com/suzuka-suzuka/Esora/releases/latest) 选择一个版本下载。

- **安装版（推荐）** 下载 `-windows-x64-setup.exe`，按中文向导安装。默认装到当前用户的 `%LOCALAPPDATA%\Programs\Esora`，无需管理员权限。更新时先关闭 Esora，再运行新版安装包。可以在 Windows 的「已安装的应用」中卸载。
- **免安装版** 下载 `-windows-x64.zip`，完整解压后双击 `esora.exe`。保留同目录的 DLL 和 `data` 文件夹。卸载时删除解压目录即可。

两种版本共用当前 Windows 账户的设置和图库。卸载安装版会保留这些数据。安装程序使用自签名证书，Windows 可能显示「未知发布者」。请从本仓库下载，并用发布页的 `SHA256SUMS.txt` 核对文件。

## 第一次使用

打开后点左边的「设置」，在「连接」里填两项：

- **服务地址**：用官方就填 `https://image.novelai.net`；用第三方服务就填它给的根地址。
- **密钥**：官方用持久令牌（`pst-` 开头，在 NovelAI 官网的账户设置里生成）；第三方服务填它给的密钥。

点「测试连接」，显示出剩余点数就可以去生成了。需要代理的话在同一页设置：可以跟随系统代理，也可以手动填 HTTP 代理（不支持 SOCKS）。

## 文件放在哪

| 内容 | 位置 |
| --- | --- |
| 生成的图 | `文档\Esora\images\日期\` |
| 设置、历史记录、错误日志 | `%APPDATA%\Esora\Esora\` |

设置页里能直接打开：存图文件夹在「图片和文件」里，设置文件夹在「关于」里。

## 密钥怎么保存

密钥用 Windows 自带的数据保护功能（DPAPI）加密后再写进设置文件，只有这台电脑上的这个 Windows 账户能解开。设置文件被拷走也读不出密钥，但换电脑时密钥要重新填。手动代理里的密码也是这样加密的。

## 遇到问题

- **功能出错、不正常**：打开「设置 → 关于」，点「错误日志」旁边的「在文件夹中显示」，反馈时附上 `errors.log`。日志里的密钥已经抹掉了。
- **程序直接闪退**：这种情况错误日志可能来不及记。可以打开 Windows 的「事件查看器 → Windows 日志 → 应用程序」，找来源是 `esora.exe` 的错误，截图一起反馈。
- **打不开，提示缺少 DLL**：先确认解压的是整个文件夹。还不行的话，装一下微软的 Visual C++ 运行库（`vc_redist.x64.exe`）。

## 目前的限制

- 只有 Windows 版，只有简体中文界面。
- 存图文件夹的位置还不能改。
- 官方账号只能用持久令牌，不支持用邮箱和密码登录。
- 没有自动更新，新版本要自己下载。

## 开发

```powershell
flutter pub get
flutter test
flutter run -d windows
```

在已配置 Flutter Windows 开发环境和 Windows SDK 签名工具的机器上，用 PowerShell 7.2 或以上版本打包。

```powershell
./scripts/release.ps1
```

脚本检查依赖锁、运行静态分析和测试、编译 Windows x64 程序，并在 `build/dist/v版本号/` 生成安装包、免安装包和 SHA-256 校验文件。首次打包会下载并核验 Inno Setup 7.1.1，放在 `build/tools/`。使用 `-PackageOnly` 可直接打包已编译的 Release 目录。

## 发布新版

同步修改 `pubspec.yaml` 的版本和构建号、`lib/app/version.dart` 的版本，提交后推送匹配的 `v主版本.次版本.修订号` 标签。[Windows release 工作流](https://github.com/suzuka-suzuka/Esora/actions/workflows/windows-release.yml) 会构建安装版和免安装版，验证安装、覆盖安装与卸载，通过后创建 GitHub Release。手动运行工作流或向 main 推送打包脚本变更只会构建和验证，不会发布。

本机打包会在当前用户的个人证书库创建并复用不可导出的自签名证书。GitHub 托管构建每次生成独立的临时证书，指纹随构建变化。两者都不会修改系统信任设置。

## 许可证

Esora 的源代码采用 [GNU 通用公共许可证第 3 版（GPL-3.0）](LICENSE) 发布。第三方依赖和资源保留各自的许可条款，详见[第三方许可说明](licenses/README.md)。
