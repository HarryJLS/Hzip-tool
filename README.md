# Hzip-tool

参考 FastZip 的功能与界面布局，独立实现的轻量 macOS 压缩工具。原生 Swift / AppKit 界面，Rust 流式 ZIP 核心，7-Zip 提供 7Z 和多格式解压，系统 libarchive 提供 LZIP 支持。

支持 **macOS 13 及以上**，提供 Apple Silicon 和 Intel 两种安装包。

1.0.8 修复压缩途中文件被移除导致的 7Z 中断与超长报错弹窗撑爆屏幕、界面卡死的问题，并完善错误日志排空与可滚动详情展示。版本变化见 [CHANGELOG.md](CHANGELOG.md)。

## 下载与安装

### 1. 下载适合你的 Mac 的版本

打开 [最新版本下载页](https://github.com/HarryJLS/Hzip-tool/releases/latest)，展开 **Assets**，下载 `.dmg`（推荐）或 `.zip`。不要下载 GitHub 自动提供的 `Source code`，它是源代码，不是安装包。

| 你的 Mac | 下载文件名 |
| --- | --- |
| Apple Silicon（M1 / M2 / M3 / M4 等 M 系列芯片） | `Hzip-tool-版本号-macOS-arm64.dmg` 或 `.zip` |
| Intel Mac | `Hzip-tool-版本号-macOS-x86_64.dmg` 或 `.zip` |

不知道芯片类型时，点击屏幕左上角 **苹果菜单 → 关于本机**：显示「芯片 Apple M…」选择 `arm64`；显示「处理器 Intel…」选择 `x86_64`。安装应用无需安装 Rust、Python、Xcode 或单独安装 7-Zip。

### 2. 安装到「应用程序」

1. **DMG 安装**：双击下载的 `.dmg`，在打开的窗口中把 `Hzip-tool.app` 拖到 `Applications` 文件夹。
2. **ZIP 安装**：双击 `.zip` 解压，把得到的 `Hzip-tool.app` 拖到访达的「应用程序」文件夹。
3. 打开「应用程序」中的 **Hzip-tool**。DMG 安装后可以推出磁盘映像。
4. 1.0.0 起可在应用内检查更新。手动更新时先退出 Hzip-tool，再把新版本拖入「应用程序」并确认替换。已有设置和钥匙串中的密码继续保留。

### 3. 首次打开被 macOS 阻止时

当前发布版本使用 **ad-hoc 签名，尚未进行 Apple Developer ID 签名和公证**。macOS 可能提示无法验证开发者或阻止启动。

确认安装包来自本仓库 Releases 后，先尝试打开应用一次，再进入 **系统设置 → 隐私与安全性**，找到 Hzip-tool 对应的提示，点击 **「仍要打开」**，按系统提示验证并确认打开。后续通常可以正常启动。具体操作可参考 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。

不需要关闭系统 Gatekeeper。若提示「应用已损坏」，先重新下载匹配芯片的安装包并校验 SHA-256；如果系统仍然拒绝启动，请提供 macOS 版本、芯片型号和完整提示，便于排查。

可选：同时下载 `SHA256SUMS.txt`，将它与对应的 DMG / ZIP 放在同一目录，在终端执行（按实际版本和芯片替换文件名）：

```sh
cd ~/Downloads
shasum -a 256 Hzip-tool-1.0.8-macOS-arm64.dmg
```

将输出与 `SHA256SUMS.txt` 中该文件的值比较。下载了全部四个安装包时，也可以运行 `shasum -a 256 -c SHA256SUMS.txt` 一次校验全部文件。

### 4. 启用访达右键菜单与文件访问

1. 打开应用的 **「权限与右键菜单」** 页面，点击 **「前往访达扩展」**。
2. 在系统设置中开启 **Hzip-tool** 访达扩展。不同 macOS 版本的入口可能位于「隐私与安全性 → 扩展 → 访达」或「通用 → 登录项与扩展 → 访达扩展」，优先使用应用提供的跳转按钮。
3. 回到访达，选中文件或文件夹并右键，使用 Hzip-tool 的压缩、解压和预览菜单；原生 **「右键 → 服务」** 入口也可使用。若菜单未出现，先启动应用一次，并确认扩展开关已开启。
4. 应用提示无法访问文件时，点击 **「前往文件访问设置」**，允许需要访问的目录，返回应用检查访问后点击 **「继续原任务」**。只读磁盘请选择其他保存位置。

原 FastZip Lite 的设置与密码本继续保留。若此前安装了原版 FastZip，可以按需关闭它的访达扩展，避免重复菜单。应用、访达扩展和服务统一显示为 Hzip-tool，使用蓝绿底、金色闪电图标。

## 功能

| 功能 | 实现 |
| --- | --- |
| ZIP / 7Z 压缩 | 文件、文件夹、批量添加、保留目录结构 |
| 符号链接 | ZIP / 7Z 保留文件、目录、失效及循环链接；解压支持安全相对链接 |
| 四种模式 | 快速打包（Store）、快速、标准、极限 |
| ZIP 算法 | 默认 Deflate；可选 Zstandard，兼顾速度与压缩率 |
| 加密 | AES-256；支持中文与 emoji 密码；7Z 支持文件名加密 |
| 分卷 | 自定义 MB 大小，生成 `.zip.001` / `.7z.001`，从首卷打开 |
| 固实压缩 | 7Z 可选 |
| 多格式解压 | ZIP、7Z、RAR/RAR5、TAR、GZIP、BZIP2、XZ、LZIP、ISO、CAB、PAX、JAR、AR、CPIO 等 |
| TAR 压缩流 | `.tar.gz` / `.tar.bz2` / `.tar.xz` / `.tar.lz` 自动处理两层格式 |
| 压缩包浏览 | 文件列表、大小、加密标记、搜索 |
| 空格预览 | 仅临时解压选中的文件，再交给系统 Quick Look |
| 密码本 | 本机钥匙串存储；可选成功后保存、自动尝试已保存密码 |
| Finder 右键菜单与服务 | 压缩、分别压缩、打包、加密、自定义、解压、解压后移到废纸篓、预览；独立访达扩展使用应用图标 |
| 后台右键任务 | 普通压缩、打包、分别压缩和自动解压静默完成，不打开主窗口或自动弹出配置引导 |
| 大目录压缩 | 压缩阶段不再限制 100,000 个文件；归档浏览上限提升至 1,000,000 个条目 |
| 浮动进度 | 压缩时显示不抢焦点的进度弹窗，包含文件名、阶段、进度条和百分比，结束后自动消失 |
| 文件规则 | 排除系统隐藏文件、自定义通配符规则、添加日期 |
| 操作反馈 | 进度、取消、错误提示、完成后打开目录、最近 100 次记录 |
| 提示与引导 | 首次引导可稍后设置或关闭自动提示；权限帮助、成功弹窗、完成提示音分别设置 |
| 预览缓存 | 显示临时预览文件大小，可手动清理，退出时自动清理 |

默认 ZIP 使用单线程流式 Deflate；Zstandard 同样流式处理，支持 AES-256 与分卷。7Z 默认一个工作线程、快速模式使用 4 MB 字典。ZIP / 7Z 压缩任务可以并发启动（最多 2 个，更多任务排队）；预览、解压和完整性检查仍保持串行，工作进程完成后退出。源文件名包含 `:`、`\` 等跨平台不安全字符时，归档内会自动转义为 `%3A`、`%5C` 等安全名称；无法安全写入归档的特殊文件会被跳过并在任务结果中提示，而不是中断整个压缩。压缩与解压先写临时目录，成功后保存，已有文件不会被覆盖。

分享给系统自带解压工具时选择 Deflate；接收方使用 Hzip-tool 或支持 ZIP Zstandard 的新版本解压工具时，可以选择 Zstandard。大量相似的小文件优先考虑 7Z + 固实压缩。不同数据的最佳算法不同，实测与完整功能核对见 [docs/REVIEW.md](docs/REVIEW.md)。

## 使用

1. 「压缩文件」中拖入文件或点击添加，选择格式、模式、输出位置，点击窗口底部的「开始压缩」。
2. 「解压文件」中选择压缩包，指定一个新目录，或勾选直接解压到所选目录。遇到同名项目时自动重命名。
3. 「压缩包预览」中搜索并选中文件，按空格快速预览。预览文件单个上限为 64 MB，临时文件在退出时清理。
4. 「密码本」中添加常用密码，或按需要开启成功后自动保存。列表不显示明文密码。
5. 「通用设置」分为「启动与提示」「文件与预览」「性能与缓存」，顶部分类栏在滚动时保持可见。点击设置行或开关即可切换并即时保存；自定义排除规则编辑后显示待保存，可按回车或点击「保存规则」。设置页采用蓝色与薄荷绿配色、清晰的实色卡片；其他页面保留磨砂玻璃与柔光背景。界面适配浅色与深色外观，并响应系统「减少透明度」。可选择压缩包的打开行为，并按 ZIP / 7Z 格式设置默认打开应用。压缩与解压完成后是否打开目录分别设置，自动继承旧版的共同设置。
6. 首次引导中选择「稍后设置」会在下次启动时再次提醒；勾选「不再自动显示此引导」可关闭自动提醒。「开始使用」完成引导后不再自动弹出，仍可手动查看。
7. 成功弹窗与提示音默认关闭；批量任务只在最后一个项目完成时提示一次。权限帮助可切换为简短错误提示，操作失败仍会显示错误。权限弹窗默认按钮直接打开文件访问设置；返回应用后检查本次任务涉及的位置，点击「继续原任务」才会重试。只读磁盘提示改选保存位置。
8. 「性能与缓存」中调整线程数、后台运行并清理预览缓存。清理仅涉及本次运行生成的临时预览文件。标准、极限压缩模式的内存与 CPU 开销高于快速模式。

## 应用内自动更新（1.0.0 起）

在「通用设置 → 启动与提示 → 软件更新」或「关于 Hzip-tool」查看更新状态，也可从应用菜单选择「检查更新…」。默认每天自动检查一次 `HarryJLS/Hzip-tool` 的最新正式 GitHub Release；手动检查不受每天一次的限制。草稿、预发布和低于当前版本的发布不会触发安装。

发现新版本后点击「下载并更新」，应用会下载对应 Apple Silicon / Intel 的 ZIP，检查文件大小、SHA-256、应用标识、版本、最低 macOS、程序架构和嵌套代码签名，再等待压缩、解压及当前弹窗结束后安装并重启。「自动安装更新」默认关闭；开启后配合「自动检查更新」即可自动完成上述流程。下载期间可取消更新；更新保留原有设置、任务记录和钥匙串密码。

安装时先保留旧版，替换或启动失败会恢复旧版并显示错误。DMG 中运行、应用目录不可写、网络失败或校验不通过时不会替换应用，可从「GitHub 发布页」手动下载。更新只在应用运行期间检查，关闭窗口后是否持续运行由「性能与缓存 → 关闭窗口后保持后台运行」控制。

发布时继续推送 `v数字.数字.数字` 标签；现有流水线会生成更新所需的 `Hzip-tool-版本-macOS-架构.zip` 和 `SHA256SUMS.txt`，无需额外服务器或令牌。推送 main、上传源码或创建没有安装包的 Release 都不会成为可安装的更新。

## GitHub Actions 自动构建与发布

工作流文件：[`.github/workflows/build.yml`](.github/workflows/build.yml)。Apple Silicon 和 Intel 分别在对应架构的 macOS runner 上构建，测试通过后生成 DMG、ZIP 和 SHA-256 校验文件。

### 手动运行流水线

1. 打开仓库的 [Actions 页面](https://github.com/HarryJLS/Hzip-tool/actions/workflows/build.yml)。
2. 选择 **Build macOS → Run workflow → main → Run workflow**。
3. 等待两个架构的任务通过，进入本次运行详情，在 **Artifacts** 区域下载 `Hzip-tool-macOS-arm64` 或 `Hzip-tool-macOS-x86_64`。
4. 解开下载的 Artifact 外层 ZIP，再按上面的安装步骤使用里面的 DMG / ZIP。Actions 产物保留 30 天，下载需要登录 GitHub；长期面向普通用户分发请使用 Releases。

推送到 `main`、向 `main` 提交 Pull Request 也会自动执行构建和测试，普通提交不会创建正式版本。

### 发布正式下载版本

维护者修改 `VERSION` 为新的三段版本号，提交并推送代码，然后推送对应的 `v` 标签。例如发布下一个版本：

```sh
# 例如在 1.0.7 之后发布 1.0.8，先修改 VERSION 并提交本次版本改动
git add VERSION
git commit -m "chore: release 1.0.8"
git push origin main
git tag v1.0.8
git push origin v1.0.8
```

标签触发流水线后，只有两个架构的全部测试与打包均通过，才会自动创建 GitHub Release，上传四个安装包和 `SHA256SUMS.txt`。正式 Release 文件不受 Actions 产物 30 天保留期影响，公开仓库的用户可直接下载，无需登录 GitHub。

标签版本会写入主应用和访达扩展的 `Info.plist`，文件名也包含版本和架构；正式版本号只支持 `v数字.数字.数字`。也可以在 **Run workflow** 中选择已推送的版本标签，并开启 **publish_release** 手动构建和发布；选择 `main` 时请保持该开关关闭。已有 Release 不会被覆盖，修改后请使用新的版本号。发布任务仅在版本发布时获得仓库内容写入权限，构建与 Pull Request 任务使用只读权限。使用 GitHub 内置 `GITHUB_TOKEN`，无需添加个人令牌或 Apple 证书 Secrets。当前流程生成 ad-hoc 签名安装包；Developer ID 签名和公证需另行配置 Apple 开发者证书。

## 从源码构建与验证

需要 Xcode Command Line Tools、Rust 1.93.0 和 Python 3.9 及以上。完整 Xcode IDE 不是必需项。首次构建需要网络下载 Cargo 依赖；7-Zip 引擎已随项目提供，Intel 构建时会下载对应的官方引擎，压缩与解压无需网络；更新检测与下载需要联网。

先执行 `xcode-select --install` 安装命令行工具，从 [Rust 官方网站](https://www.rust-lang.org/tools/install) 安装 Rust，并确认 `python3 --version` 可用。然后运行：

```sh
git clone https://github.com/HarryJLS/Hzip-tool.git
cd Hzip-tool
rustup toolchain install 1.93.0 --profile minimal
rustup override set 1.93.0
./scripts/build.sh
open "build/Hzip-tool.app"
```

构建脚本会根据当前 Mac 的芯片生成对应版本，并检查主应用、访达扩展和压缩引擎的架构、版本与签名。Rust 与 Swift 统一设置最低支持 macOS 13。打包：

```sh
./scripts/package.sh
```

安装包输出到 `build/releases/`，例如 `Hzip-tool-1.0.8-macOS-arm64.dmg`、同名 ZIP 及 `SHA256SUMS-arm64.txt`。打包过程验证 DMG 完整性、SHA-256，并解开 ZIP 检查应用签名和架构。

完整验证命令：

```sh
cargo test --locked --manifest-path core/Cargo.toml
python3 scripts/test_cli.py
"build/Hzip-tool.app/Contents/MacOS/HzipTool" --self-test
swiftc -O macos/Shared/FinderRequest.swift scripts/FinderRequestTest.swift -o build/finder-request-test
build/finder-request-test
swiftc -O -swift-version 5 macos/Shared/UpdateSupport.swift scripts/UpdateTest.swift -o build/update-test
build/update-test build/Hzip-tool.app
./scripts/verify-app.sh
```

- `scripts/test_cli.py`：39 项真实文件测试，包括 Deflate / Zstandard 往返、分卷、中文密码、ZipCrypto / AES-256、大量文件进度流、压缩途中消失文件跳过与不可读文件失败、时间戳、TAR / LZIP、预览、大文件进度、取消、符号链接、特殊文件跳过与不覆盖已有文件。
- `FinderRequestTest.swift`：右键请求的中文、空格、特殊字符与换行文件名往返，拒绝无效请求，按单文件、多文件和压缩包显示菜单。
- `UpdateTest.swift`：版本比较、架构选择、受信任下载地址、校验值、ZIP 路径与资源分支、真实应用签名、安装替换和失败回滚；`--self-test` 另覆盖更新检测、真实 ZIP 下载准备、空闲等待、设置开关、限频、HTTP / JSON 错误和取消。测试使用隔离 Release 响应与本机构建包，不向 GitHub 发布测试版本。
- `--self-test`：AppKit 集成测试，覆盖设置链接的回退、权限弹窗的默认按钮、返回后检查、重试前权限撤销、引导的稍后设置与关闭提醒、设置迁移、压缩/解压独立设置、权限帮助开关、预览缓存清理，以及压缩、搜索、预览与解压。失败以明确错误和退出码结束，不触发 macOS 崩溃报告。
- `--render-preview build/previews`：导出原生界面、首次引导与权限弹窗的实际渲染结果；可加 `--preview-appearance dark` / `light`、`--preview-compact` 和 `--preview-sidebar-width 340` 验证深浅色、最小窗口及侧栏调宽；`extract-progress.png` 展示淡绿色任务进度。
- `python3 scripts/benchmark.py`：可复现的 64 MiB 数据集性能采样。
- `python3 scripts/compare_compression.py`：五类数据、每项三次、取中位数，逐个产物通过 7-Zip 完整性检查。
- 详细实测记录见 [docs/VALIDATION.md](docs/VALIDATION.md)。

### 界面与侧栏

各页面统一采用淡蓝色半透明玻璃材质，设置开关的开启状态和任务进度使用淡绿色，并适配深色外观。按住左侧栏的空白或品牌区域可拖动窗口；拖动侧栏右边缘可调整宽度，松开后自动记住宽度。窗口较小时会限制侧栏宽度，以保证内容可用。

## 当前边界

- 界面根据 App Store 的公开截图和功能描述实现，并非对原应用所有交互逐像素复刻。
- ACE 格式尚未实现；RAR 为解压支持。原产品的额外云盘鼠标手势未复刻，Finder 集成使用独立访达扩展与原生服务。
- 本机已验证访达扩展启用、右键冷启动压缩和浏览压缩包；其他机器仍需启用扩展，系统 Quick Look 浮窗仍需在目标机器确认。设置页不会把成功打开系统设置当作已获得授权。
- 自动发布会在 Apple Silicon 和 Intel 上分别构建并测试；真实用户机器上的访达扩展启用、Quick Look 和系统权限交互仍需按安装指引确认。
- ZIP 非 ASCII 密码通过 Rust AES 路径处理。外部 ZIP 的特殊压缩方法（如 ZIP 中使用 BZIP2）搭配非 ASCII 密码尚未覆盖。
- 为避免目录外写入，拒绝不安全路径、越界或绝对符号链接以及硬链接；归档内安全的相对符号链接会保留。ZIP 分卷与压缩 TAR 流会使用额外的临时磁盘空间。
- 当前安装包使用 ad-hoc 签名，尚未进行 Developer ID 公证或 App Store 发布，首次启动可能需要在系统设置中确认打开。

## 代码结构

```text
core/src/                 Rust 任务协议、ZIP、7-Zip 调度、LZIP
macos/Sources/            原生界面、进程通信、密码本、Finder 服务
macos/FinderExtension/    带应用图标的直接右键菜单
macos/Shared/             访达命令、更新版本与安装包验证、替换事务
macos/Updater/            应用退出后执行安装、失败恢复与重新启动
scripts/build.sh         构建 .app 并签名
scripts/package.sh       生成 DMG、ZIP 和 SHA-256
scripts/verify-app.sh    验证架构、版本、资源与签名
.github/workflows/      双架构自动构建、测试与 Release 发布
VERSION                 默认应用版本号
scripts/test_cli.py       真实压缩文件测试
scripts/benchmark.py      性能采样
vendor/7zip/              官方引擎、许可与来源信息
```

压缩引擎以独立进程运行，密码通过标准输入传递，不进入进程参数。访达扩展只响应菜单请求，将操作与选中文件的本地路径交给主应用；不扫描文件、更新角标或启动压缩引擎。程序不包含网页运行时、后台文件监控、轮询常驻任务或遥测。第三方许可随应用分发，见 `Contents/Resources/Third-Party-Notices.txt` 与 `7zip-License.txt`。
