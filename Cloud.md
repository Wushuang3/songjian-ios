# 松间音乐 iPhone 云构建
仅用于 GitHub 私有仓库。把 ZIP 解压后的内容放在仓库根目录，保留隐藏目录 .github。不要把压缩包本身当作工程上传。项目已内置 index.html，构建机不需要安装 Node。

启动前打开 GitHub 账户 Billing and licensing，确认标准 macOS 运行器所需的 Actions 免费额度足够，并启用用尽额度即停止的预算限制。工作流仅允许私有仓库手动触发，超时 15 分钟，不会自行开通付费资源。超时限制不能代替账户费用上限。

在默认分支的 Actions 选择 Songjian iPhone IPA → Run workflow。成功后在 Artifacts 下载 Songjian-iPhone，解压得到 IPA。产物保留 1 天。

默认不勾选签名，生成未签名 IPA，不能直接安装。需要可安装的开发测试包时，在仓库 Settings → Secrets and variables → Actions 新增以下三个 Repository secrets，勾选签名再运行。
- IOS_P12_BASE64 包含私钥的 Apple Development 证书 .p12 的 Base64
- IOS_P12_PASSWORD 该证书的导出密码
- IOS_PROFILE_BASE64 同一团队的 iOS App Development 描述文件 .mobileprovision 的 Base64，须为明确的 Bundle ID，包含目标设备和上述证书。

仅在自己控制且信任的私有仓库使用签名。不要把密钥、证书、密码提交到仓库或聊天。证书和描述文件可在本机用 PowerShell 分别转换并复制到剪贴板，以下路径替换为自己的文件位置。

    [Convert]::ToBase64String([IO.File]::ReadAllBytes('C:\sign\dev.p12')) | Set-Clipboard
    [Convert]::ToBase64String([IO.File]::ReadAllBytes('C:\sign\app.mobileprovision')) | Set-Clipboard

开发签名只适用于授权设备，不能公开分发。当前工程还没有在 macOS 环境中运行过，首次构建需要查看编译和签名结果。
