# Esora

[简体中文](../README.md) · [繁體中文](README.zh-Hant.md) · English · [日本語](README.ja.md)

Esora is an independent NovelAI image generation client for Windows and Android. Connect to 星绘, NovelAI or another compatible service. Esora is unaffiliated with NovelAI.

## Choose a language

Go to **Settings → Interface → App language**. On Android, open the top-left menu and choose **App settings**. Select **简体中文**, **繁體中文**, **English** or **日本語**. The change takes effect immediately and persists after you close the app. Your prompts, snippets and image parameters stay intact.

**System default** follows your preferred languages in order. Chinese follows the system script setting. When no script is specified, Taiwan, Hong Kong and Macao use Traditional Chinese. If none of your languages match, Esora uses English.

Language selection is available from v0.4.0. If you use an earlier version, update Esora first.

## Install

Download one package from [GitHub Releases](https://github.com/suzuka-suzuka/Esora/releases/latest).

- **Windows 10 or 11, x64** — Run the file ending in `-windows-x64-setup.exe`. Choose the installer language and follow the wizard. The default location is `%LOCALAPPDATA%\Programs\Esora`. Installation is per user. Windows may display an unknown publisher because the installer is self-signed. Check the file against `SHA256SUMS.txt` on the release page.
- **Portable Windows build** — Extract the entire Windows ZIP and run `esora.exe`. Keep the DLLs and the `data` folder alongside it. Both Windows builds share your settings and gallery. Uninstalling the desktop app leaves these files in place.
- **Android 11 or later** — Most devices use `-android-arm64-v8a.apk`. Choose `-android.apk` if unsure. Install just one APK. Uninstalling clears app settings, including your saved key.

## Connect and generate

The welcome screen selects **星绘** by default on first launch.

- **星绘** — Paste your full key starting with `skr_`. The service URL `https://relay.tenshimomone.com` is built in.
- **NovelAI** — Paste the full persistent token starting with `pst-` from your NovelAI account settings. Esora uses `https://image.novelai.net` automatically.
- **Third-party** — Enter the base URL and API key from your provider.

On Windows, Esora uses the system proxy by default. To specify a proxy, choose **Manual** from the **Proxy** menu and enter the address and an HTTP or mixed port, such as `127.0.0.1:7890`. SOCKS ports are unsupported.

On Android, Esora uses your phone’s current network. In-app proxy settings have been removed, and proxies configured in earlier versions no longer apply.

Choose **Connect and continue** to verify your key and see your balance. Enter a prompt, review the estimated Anlas cost and generate an image.

**Skip for now** opens the workspace without saving your connection details. Esora remembers that choice. Select **Not connected** to reopen setup or go to **Settings → Connection** to switch services or test your connection. A new service replaces your current connection only once you fill in its required fields.

On a phone, tap the prompt bar and open **References** to upload an image or draw from scratch. To use an image from the gallery, open it there and tap **Use image**.

You can generate up to 20 batches per run. With live preview on, each image in a batch updates in place on the output canvas. Finished images stay visible. For Inpaint and Focused Inpaint, only the masked area changes in the preview.

Esora supports V3 through V5, character prompts and positioning, tag suggestions and prompt snippets. Depending on the model, you can use Image to Image, Inpaint, Focused Inpaint, Vibe Transfer and Precise Reference. Director Tools can remove backgrounds, extract line art, make sketches, colorize, change expressions and remove clutter. The canvas supports layers, selections and outpainting.

Drop or paste an image on Windows, or choose one from your phone's gallery, to import its generation settings. In **Gallery**, filter all images, favorites or a folder by date. You can search by prompt or seed, mark favorites and reuse settings.

## Files and privacy

Esora saves the original PNG returned by the service, including embedded generation parameters. On Windows, images are saved under `Documents\Esora\images\`. Settings, history and logs are under `%APPDATA%\Esora\Esora\`. On Android, generated images go to `Pictures/Esora/` and exported files go to Downloads. Access to photos may be needed to find images from a previous installation.

Use **Settings → Images and files** to change where new images and favorites go. On Android, choose a subfolder of `Pictures` or `DCIM` in internal storage. Older files stay in place and remain in the gallery.

Copy and Share use a static PNG without metadata or NovelAI generation data in the alpha channel by default. Save As and history ZIPs have a separate option, off by default. The gallery can also save a clean copy. Originals, Vibe files and reference packs keep their data. Sharing originals outside Esora bypasses these settings.

Android can receive one image for import or multiple images as references (up to 16 images and 128 MiB per share).

Images open fitted to the gallery window. Click the image to hide or show the toolbars. Double-click to switch between fit and original size.

In **Settings → Interface**, choose one of 19 NovelAI themes or set your own background, text and accent colors. On Windows, see **Settings → Shortcuts** for the keyboard controls.

Android runs a foreground service during generation and batches. If a request is interrupted, check your balance before trying again. Esora does not automatically resubmit generation requests.

On Windows, Esora uses DPAPI to encrypt API keys and proxy credentials. On Android, it uses Android Keystore to encrypt API keys. If system encryption fails, the app can fall back to plain text. Keep the settings file private. Review `errors.log` before sharing it via **Settings → About → Error log**.

## Updates

Release builds check GitHub at startup. Update checks and downloads use Esora’s proxy settings on Windows and your phone’s current network on Android. Manage checks or check manually under **Settings → About**. Esora downloads an update only after you choose **Download update**, then verifies its size and SHA-256 digest. Finish active jobs and save your work before installing. Windows restarts the app after updating. Android may ask you to allow installation from Esora. Versions up to v0.2.0 need one manual update.

See the [project README](../README.md) for build instructions, the [GPL-3.0 license](../LICENSE) and [third-party notices](../licenses/README.md).
