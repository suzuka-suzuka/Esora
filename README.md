# 絵空 Esora

简体中文 · [繁體中文](docs/README.zh-Hant.md) · [English](docs/README.en.md) · [日本語](docs/README.ja.md)

Esora 是一款 Windows 和 Android 上的 NovelAI 第三方绘图客户端，支持简体中文、繁体中文、英语和日语。可以用 NovelAI 官方的持久令牌，也可以用兼容 NovelAI 接口的第三方服务。

> Esora 不是 NovelAI 官方产品，和 NovelAI 没有关系。

## 界面语言

打开「设置 → 界面 → 界面语言」。手机上从左上角菜单进入「应用设置」。选「简体中文」「繁體中文」「English」或「日本語」后立即生效，重启后保留选择。

默认跟随系统，按系统语言列表依次匹配。中文优先按简繁文字标记匹配，没有标记时港澳台地区使用繁体中文。所有语言都不匹配时使用英语。切换语言不会改写提示词、片段或图片参数。

从 v0.4.0 起可以切换界面语言。使用旧版本时，请先更新应用。

## 能做什么

- **生成**：布局和用语照 NovelAI 官网，从官网过来不用重新学。模型从 V3 到 V5 都有，支持多角色提示词和角色位置、质量词和负面预设、标签补全、权重高亮、提示词片段，生成时能实时预览。
- **以图生图**：图生图、局部重绘、聚焦重绘、Vibe 迁移、精准参考。
- **图片工具**：增强、变体、放大，以及导演工具（移除背景、线稿、草图、上色、表情、去杂物）。
- **画布**：画笔、选区、图层、扩图，还能放 3D 模型图层（VRM、PMX、glb）摆姿势。
- **存图**：每张图自动存盘。服务器返回的 PNG 原样保存，参数都在图里。
- **图库**：按日期、文件夹翻图，搜提示词和种子，收藏，一键复用参数，删除时移到回收站。
- **导入**：在电脑上拖入或粘贴图片，在手机上从相册选图，读取图片里的生成参数。

## 系统要求

- Windows 10 或 Windows 11，x64。
- Android 11 或更高版本。

## 安装

在 [GitHub Releases](https://github.com/suzuka-suzuka/Esora/releases/latest) 选择一个版本下载。

### Windows

- **安装版（推荐）** 下载 `-windows-x64-setup.exe`，选择安装向导语言，按提示安装。默认装到当前用户的 `%LOCALAPPDATA%\Programs\Esora`，无需管理员权限。可以在 Windows 的「已安装的应用」中卸载。
- **免安装版** 点击发布说明中的「免安装版」下载 ZIP，完整解压后双击 `esora.exe`。保留同目录的 DLL 和 `data` 文件夹。卸载时删除解压目录即可。

两种版本共用当前 Windows 账户的设置和图库。卸载安装版会保留这些数据。安装程序使用自签名证书，Windows 可能显示「未知发布者」。请从本仓库下载，并用发布页的 `SHA256SUMS.txt` 核对文件。

### Android

大多数手机可以下载 `-android-arm64-v8a.apk`，不确定架构时选 `-android.apk` 通用版。只需安装一个。卸载会清除应用设置，重装后需要重新填写密钥。

点左上角菜单可以切换生成页、图库和设置。点预览图打开大图，双指缩放，长按历史图片可以选择复用的参数。

## 自动更新

正式版启动后会在后台检查 [GitHub 上的最新正式版](https://github.com/suzuka-suzuka/Esora/releases/latest)。点「查看更新」可以查看改动、下载大小，也可以跳过这次更新。在「设置 → 关于」可以关闭启动检查或随时手动检查，包括已经跳过的版本。检查和下载沿用「连接」中的代理设置，不会把绘图服务的地址、密钥或提示词发给 GitHub。

点「下载更新」后才会下载，中途可以取消。Esora 会核对文件大小和 GitHub 提供的 SHA-256。生成任务和批量任务结束后，保存好正在编辑的内容，再确认安装。

- **Windows** 点「安装并重启」后自动关闭 Esora，在原目录更新并重新打开。免安装版也用同一个更新程序，只替换该目录内的程序文件，保留免安装方式。
- **Android** 优先下载与当前架构匹配的 APK，缺少对应包时选通用版。点「安装更新」后按系统提示确认。首次使用可能需要在系统设置中允许 Esora 安装应用，返回后再点一次「安装更新」。

v0.2.0 及更早版本需要先手动更新一次。Windows 安装版先退出再运行新版安装包，免安装版完整解压新版 ZIP，Android 直接覆盖安装同签名的新版 APK，无需卸载。

## 第一次使用

首次打开 Esora，在欢迎页选择绘图服务。右上角可以切换语言。

- **NovelAI 官方**只需填写密钥。在 NovelAI 官网的账户设置中生成持久令牌，复制以 `pst-` 开头的完整令牌。Esora 会自动使用 `https://image.novelai.net`。
- **第三方服务**需要填写服务商提供的根地址和密钥。

需要代理时，在同一页设置。Windows 默认跟随系统代理。Android 默认使用手机当前网络，不会自动读取 Wi-Fi 代理。需要单独指定代理时，打开「手动设置代理」，填写地址和 HTTP 端口或混合端口，例如 `127.0.0.1:7890`。不支持 SOCKS 端口。

点「连接并进入」，验证成功后会保存配置并在生成页显示余额。想先看看界面，可以点「暂时跳过」。这次填写的连接信息不会保存，下次启动会直接进入生成页。点「未连接」可以再次打开引导。

以后可以在「设置 → 连接」修改配置和测试连接。手机上从左上角菜单进入「应用设置」。

## 文件放在哪

| 内容 | 位置 |
| --- | --- |
| 生成的图 | `文档\Esora\images\日期\` |
| 设置、历史记录、错误日志 | `%APPDATA%\Esora\Esora\` |

以上是 Windows 版的路径。可以从「设置 → 图片和文件」打开存图文件夹，从「设置 → 关于」打开设置文件夹。

Android 版默认按日期存到系统相册的 `Pictures/Esora/`，另存的文件放在「下载」里。首次打开图库时可以选择是否允许读取相册。不给权限也能查看本次安装后生成的图片，读取重装前的旧图可能需要授权。

## 密钥怎么保存

Windows 版使用 DPAPI，Android 版使用 Android Keystore，保存时会加密服务密钥和带登录信息的代理地址。换设备后需要重新填写。系统加密失败时，当前版本会回退到明文保存，请勿分享设置文件。

## 遇到问题

- **功能出错、不正常**：打开「设置 → 关于」，在「错误日志」旁边点「在文件夹中显示」（Windows）或「分享」（Android），检查日志内容后再附上 `errors.log`。
- **程序直接闪退**：这种情况错误日志可能来不及记。可以打开 Windows 的「事件查看器 → Windows 日志 → 应用程序」，找来源是 `esora.exe` 的错误，截图一起反馈。
- **打不开，提示缺少 DLL**：先确认解压的是整个文件夹。还不行的话，装一下微软的 Visual C++ 运行库（`vc_redist.x64.exe`）。

## 目前的限制

- Android 版暂不支持向图库添加自选文件夹。
- 存图文件夹的位置还不能改。
- 官方账号只能用持久令牌，不支持用邮箱和密码登录。

## 开发

```powershell
flutter pub get
flutter gen-l10n
flutter test
flutter run -d windows
```

界面文案放在 [lib/l10n](lib/l10n)，以 `app_zh.arb` 为模板。新增文案时同步更新 `app_zh_Hant.arb`、`app_en.arb`、`app_ja.arb`，各语言的占位符名称保持一致。运行 `flutter gen-l10n` 重新生成 Dart 文件，再用 `flutter test test/localization_test.dart` 检查语言切换和布局。`lib/l10n/generated/` 由 Flutter 生成，无需提交。

构建 Android 版需要 Android SDK（platform 36、build-tools 36、NDK 28.2）和 JDK 17 以上。

```powershell
flutter build apk --release
```

正式签名读 `android/key.properties`（不进仓库，里面是密钥文件路径、别名和密码）；没有这个文件时用调试签名，只适合自己装着试。第一次在新机器上可以用 `scripts/new-android-key.ps1` 生成密钥并写好这个文件，密码在窗口里输入。已经有密钥时不要再生成：换了签名，装过 Esora 的手机就收不到更新，密钥文件和密码要备份好。

在已配置 Flutter Windows 开发环境和 Windows SDK 签名工具的机器上，用 PowerShell 7.2 或以上版本打包。

```powershell
./scripts/release.ps1
```

脚本检查依赖锁、运行静态分析和测试、编译 Windows x64 程序，并在 `build/dist/v版本号/` 生成安装包、免安装包和 SHA-256 校验文件。首次打包会下载并核验 Inno Setup 7.1.1，放在 `build/tools/`。使用 `-PackageOnly` 可直接打包已编译的 Release 目录。

## 发布新版

同步修改 `pubspec.yaml` 的版本和构建号、`lib/app/version.dart` 的版本，提交后推送匹配的 `v主版本.次版本.修订号` 标签。[Windows release 工作流](https://github.com/suzuka-suzuka/Esora/actions/workflows/windows-release.yml) 会构建安装版和免安装版，验证安装、覆盖安装与卸载，通过后创建 GitHub Release。手动运行工作流或向 main 推送打包脚本变更只会构建和验证，不会发布。

本机打包会在当前用户的个人证书库创建并复用不可导出的自签名证书。GitHub 托管构建每次生成独立的临时证书，指纹随构建变化。两者都不会修改系统信任设置。

Android APK 需要在配置好正式签名的机器上单独构建。用 `flutter build apk --release` 构建通用包，用 `flutter build apk --release --split-per-abi` 构建分架构包。每次发布都要递增构建号，四个包使用同一构建号、包名和签名。用 Android SDK 的 `apksigner verify --print-certs` 复核签名后，将 `build/app/outputs/flutter-apk/` 中的安装包按下列文件名附到同版本 Release，并注明 SHA-256。不要上传签名配置或密钥文件。

- 通用包用 `Esora-v版本号-android.apk`。
- 分架构包用 `Esora-v版本号-android-arm64-v8a.apk`、`Esora-v版本号-android-armeabi-v7a.apk`、`Esora-v版本号-android-x86_64.apk`。

客户端按标签和文件名匹配更新，使用 GitHub Release 资产的 `digest` 校验。Android 包尚未上传时手机不会提示安装 Windows 版本。发布说明可用二级标题 `## 本次更新`、`## 更新內容`、`## What's New` 和 `## 変更点` 分别提供简体中文、繁体中文、英语和日语的改动列表。更新对话框优先显示当前语言，只有一份说明时保留原文。

## 许可证

Esora 的源代码采用 [GNU 通用公共许可证第 3 版（GPL-3.0）](LICENSE) 发布。第三方依赖和资源保留各自的许可条款，详见[第三方许可说明](licenses/README.md)。
