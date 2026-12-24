# 大肥鱼管家发布流程

两种构建共享 `Resources/Info.plist` 中的版本和构建号，使用不同的应用标识。以下命令在仓库根目录执行。需要 macOS、Xcode 26 或更新版本和 Python 3，商店版另需 XcodeGen 2.40 或更新版本。

| 渠道 | 应用标识 | 内容 |
| --- | --- | --- |
| GitHub | `app.pomelo.cleaner` | 完整版，包含 CLI、MCP、WidgetKit 扩展和风扇服务 |
| Mac App Store | `app.pomelo.cleaner.store` | 独立的沙盒应用，只分析所选文件夹、列出大文件和重复文件，确认后移到废纸篓 |

## 无凭据演练

```sh
swift test
python3 scripts/l10n.py check
./scripts/make_release.sh --preflight
./scripts/store.sh test
./scripts/store.sh preflight
./scripts/store_screenshots.sh
```

完整版在 `build/developer-id-preflight` 生成带 PREFLIGHT 标记的演练包。商店版在 `build/store/preflight-*` 生成临时签名归档。两者仅用于本地检查。商店截图由单独编译的预览程序使用临时样本目录生成，位于 `build/store/screenshots`。

## GitHub 完整版

2.3.1 使用 Xcode 的云端 Developer ID 签名并通过 Xcode 提交公证。分发前用 `xcodebuild -exportNotarizedApp` 导出带票据的应用，核对各组件的签名、权限、架构和时间戳。使用 `ditto -c -k --keepParent` 压缩应用，解压后执行 `xcrun stapler validate` 和 `spctl --assess --type execute`。发布附件为 `Dafeiyu.zip` 与 `SHA256SUMS.txt`。

### 使用 Xcode 云签名生成 ZIP

在 Xcode 登录具备云签名和公证权限的团队账号，设置 `TEAM_ID` 和该团队本机有效的 `SIGN_IDENTITY`（以 `Apple Development: ` 开头的完整名称）。在仓库根目录运行 `python3 -B scripts/cloud_release.py --submit`。脚本在 `build/v<版本>/` 下创建独立目录，构建通用版并通过 Developer ID 渠道提交公证。公证完成后，保持同一提交和团队，执行输出的 `--finish` 命令。若仍在审核中，稍后重试同一个 `--finish` 即可。只有解压验证通过才会生成 `release/Dafeiyu.zip` 和 `release/SHA256SUMS.txt`。此流程不会发布到 GitHub 或商店。

### 使用本机证书同时生成 ZIP 和 DMG

在 Xcode 的 Apple Accounts 中选择付费开发团队，检查 Manage Certificates 里是否有可用的 **Developer ID Application** 身份及其私钥。可用 `security find-identity -v -p codesigning` 检查本机。需由 Apple 开发团队的有权成员签发或导入。已有签名证书时请先确认是否可用，避免误撤销其他项目依赖的证书。

向 Apple 公证时使用本机钥匙串配置。首次运行 `xcrun notarytool store-credentials Dafeiyu`，在终端的交互提示中输入认证信息。Apple 账户方式需使用专用密码，也可以使用已获授权的 App Store Connect API 密钥。切勿把凭据提交到仓库。

```sh
export TEAM_ID=XXXXXXXXXX    # 替换为付费开发团队的十位标识
export NOTARY_PROFILE=Dafeiyu
./scripts/make_release.sh --developer-id
```

脚本要求匹配团队的唯一有效 Developer ID Application 身份，先签嵌套组件再签主程序，逐架构检查强化运行时和时间戳。App 与 DMG 分两次提交 Apple 公证，分别附加票据，ZIP 内含已附加票据的 App。仅在全部通过后，才会生成 `build/developer-id/<版本>-<构建号>-<随机值>/release/`。同级 `logs` 目录保存公证请求 ID 和日志，等待中断时可使用 `xcrun notarytool info` 查询原请求。

GitHub Release 应指向构建使用的同一提交，安装脚本依赖 `Dafeiyu.zip` 和 `SHA256SUMS.txt`。可额外附上单独签名和公证的 `Dafeiyu.dmg`。校验单只列出实际发布的安装包。核对附件及校验值后再标为 Latest。无参数的 `./scripts/make_release.sh` 保留旧的本地打包行为，不能代替 Developer ID 流程。

## Mac App Store

`Store/project.yml` 只编译商店版界面与选定的扫描代码。仅在预览程序中定义 `STORE_PREVIEW`，商店构建不包含演示文件。编辑工程配置时修改 YAML，然后执行 `./scripts/store.sh generate`，生成的 `Store/DafeiyuStore.xcodeproj` 不纳入版本库。

登录 Xcode 并设置付费团队的 `TEAM_ID` 后，可分别运行以下命令。每个命令都会重新归档。正式命令启用 Xcode 自动签名和配置更新，可向 Apple 登记标识并申请签名资源。若团队已登记其他商店标识，请先明确设置 `STORE_BUNDLE_ID` 并确认与 App Store Connect 一致。

| 命令 | 结果 |
| --- | --- |
| `./scripts/store.sh archive` | 归档并核对签名团队、沙盒权限、架构、隐私清单和包内容 |
| `./scripts/store.sh export` | 归档后通过 Xcode 导出商店安装包并检查签名 |
| `./scripts/store.sh upload` | 归档后上传到 App Store Connect，保留项目版本号和构建号 |

首次上传前须在 App Store Connect 建立对应的 macOS 应用记录。上传构建与提交审核是两个步骤。待构建处理完毕，选择正确的构建，核实 [中英文商店资料和审核备注](Listing.md)、截图、隐私声明、年龄分级、可用地区、定价、内容权利和审核联系方式，再提交审核。实际分发以 Apple 处理和审核结果为准。

[Apple 公证指南](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) · [上传构建](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/) · [App 审核指南](https://developer.apple.com/app-store/review/guidelines/#hardware-compatibility)
