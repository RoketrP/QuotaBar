# 参与 QuotaBar

感谢你帮助改进 QuotaBar。

## 开始之前

- Bug 和功能建议先在 GitHub Issues 中确认是否已有记录。
- 不要在 Issue、日志或截图中提交 ChatGPT 登录令牌、Cookie、密码或其他敏感信息。
- 大型改动请先创建 Issue 说明用途和交互方案。

## 本地验证

首次从 Xcode 构建前，运行 `scripts/vendor_sparkle.sh` 获取并校验项目所用的 Sparkle 发行包。

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project QuotaBar.xcodeproj \
  -scheme QuotaBar \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO test
```

提交代码前请确认 App 能启动，并验证登录、演示、刷新和设置窗口。

## Pull Request

- 一个 PR 只解决一个清晰问题。
- 说明行为变化和验证方式。
- UI 变化请附 macOS 截图。
- 新增第三方依赖时说明许可证和必要性。

## 发布更新

更新版本号和构建号，运行 `CONFIGURATION=release scripts/package_app.sh` 生成 ZIP 和 SHA-256 文件。用持有发布私钥的机器执行 `scripts/update_appcast.sh > dist/appcast.xml`。上传 ZIP 和 SHA-256 文件到对应 GitHub Release 后，将生成的 XML 保存为 `docs/appcast.xml` 并提交到主分支。已发布的 ZIP 必须与签名时的文件相同。

发布私钥保存在本机的 `.signing/update-ed25519`，目录由 Git 忽略。维护者应将私钥备份到受保护的位置，保持它与应用内的 `SUPublicEDKey` 对应。
