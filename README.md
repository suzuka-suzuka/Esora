# 絵空 Esora

NovelAI 第三方绘图客户端，支持 Windows 和 Android，使用简体中文界面。可以用 NovelAI 官方的持久令牌，也可以用兼容 NovelAI 接口的第三方服务。

> Esora 不是 NovelAI 官方产品，和 NovelAI 没有关系。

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

- **安装版（推荐）** 下载 `-windows-x64-setup.exe`，按中文向导安装。默认装到当前用户的 `%LOCALAPPDATA%\Programs\Esora`，无需管理员权限。更新时先关闭 Esora，再运行新版安装包。可以在 Windows 的「已安装的应用」中卸载。
- **免安装版** 点击发布说明中的「免安装版」下载 ZIP，完整解压后双击 `esora.exe`。保留同目录的 DLL 和 `data` 文件夹。卸载时删除解压目录即可。

两种版本共用当前 Windows 账户的设置和图库。卸载安装版会保留这些数据。安装程序使用自签名证书，Windows 可能显示「未知发布者」。请从本仓库下载，并用发布页的 `SHA256SUMS.txt` 核对文件。

### Android

下载以 `-android.apk` 结尾的安装包，在手机上打开安装。后续更新直接安装新版 APK 即可。卸载会清除应用设置，重装后需要重新填写密钥。

点左上角菜单可以切换生成页、图库和设置。点预览图打开大图，双指缩放，长按历史图片可以选择复用的参数。

## 第一次使用

打开「设置 → 连接」，填写服务地址和密钥。手机上可以从左上角菜单进入「应用设置」。

- **服务地址**：用官方就填 `https://image.novelai.net`；用第三方服务就填它给的根地址。
- **密钥**：官方用持久令牌（`pst-` 开头，在 NovelAI 官网的账户设置里生成）；第三方服务填它给的密钥。

点「测试连接」，显示出剩余点数就可以去生成了。需要代理的话在同一页设置：可以跟随系统代理，也可以手动填 HTTP 代理（不支持 SOCKS）。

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

- 目前只提供简体中文界面。Android 版暂不支持向图库添加自选文件夹。
- 存图文件夹的位置还不能改。
- 官方账号只能用持久令牌，不支持用邮箱和密码登录。
- 没有自动更新，新版本要自己下载。

## 开发

```powershell
flutter pub get
flutter test
flutter run -d windows
```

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

Android APK 需要在配置好正式签名的机器上单独构建。用 Android SDK 的 `apksigner verify --print-certs` 复核签名后，将 `build/app/outputs/flutter-apk/app-release.apk` 改名为 `Esora-v版本号-android.apk`，附到同版本 Release 并注明 SHA-256。不要上传签名配置或密钥文件。

## 许可证

Esora 的源代码采用 [GNU 通用公共许可证第 3 版（GPL-3.0）](LICENSE) 发布。第三方依赖和资源保留各自的许可条款，详见[第三方许可说明](licenses/README.md)。
