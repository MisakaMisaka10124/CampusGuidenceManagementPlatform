# 校园数字孪生管理系统 · iOS 客户端（`iosbranch`）

本分支仅包含 **Flutter 前端与 iOS 原生工程**，与后端服务通过 HTTP/HTTPS 会话接口通信。

## 多版本编译配置（`.xcconfig` + Dart Defines）

工程内置三种版本环境，可独立签名或同机共存调试：

| 版本 (`ENV`) | Bundle ID (`PRODUCT_BUNDLE_IDENTIFIER`) | 桌面名称 | 默认接口 (`config/*.json`) | ATS 安全策略 | Release 混淆 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `dev` | `cn.campusatlas.campusAtlas.dev` | 校园数字孪生管理系统 Dev | 不写，由 `lib/api_config.dart` 推导为 `http://127.0.0.1:5180` | 允许本地回环/局域网联调 | 关闭 |
| `staging` | `cn.campusatlas.campusAtlas.staging` | 校园数字孪生管理系统 Beta | 占位域名，构建时必须用 `CAMPUS_API` 覆盖 | 公网强制 HTTPS | 关闭 |
| `prod` | `cn.campusatlas.campusAtlas` | 校园数字孪生管理系统 | `https://campus.bang-dream.icu`（可用 `CAMPUS_API` 覆盖） | 公网强制 HTTPS | Dart 符号剥离与代码混淆 |

Xcode 直接运行时 Debug 默认 dev、Release 默认 prod；`build_ios.sh` 会临时写入 `ios/Flutter/ActiveEnv.xcconfig` 切换环境并在结束后删除。签名团队写在 `ios/Flutter/LocalSigning.xcconfig`（参考 `.example`，已 gitignore）。构建阶段「Check CAMPUS_ENV & Strip Dev-only Plist Keys」会比对 Dart Defines 里的 `CAMPUS_ENV` 与当前 `ENV`，不一致直接报错拒绝构建。

原生玻璃：`AppDelegate.swift` 注册了单块玻璃 `cn.campusatlas/liquid_glass` 与玻璃组 `cn.campusatlas/liquid_glass_group`（iOS 26 `UIGlassContainerEffect` + 原生 glass `UIButton`，低版本退回模糊材质，开启「降低透明度」时为实色）。

主机位与网络位统一在 `lib/api_config.dart`（`ApiHost` / `ApiPaths`）维护，本分支 `lib/` 由 main 的 `frontend/lib/` 镜像同步，不要在分支上单独改。

原生壳（`ios/`）归本分支所有，改动直接在这里提交并在这里构建验证。`LocalSigning.xcconfig` 最后被引入，写在里面的设置会覆盖所有配置；只有团队无法使用默认 Bundle ID 时才改 `CAMPUS_BUNDLE_ID`，并保留 `.dev` 后缀，避免调试包覆盖正式包。`build_ios.sh` 被强制中断留下的 `ActiveEnv.xcconfig` 会在下次运行时自动清理。

权限：`Info.plist` 声明相机（扫码、报修拍照）与相册（选二维码图片、报修照片）用途说明，`RunnerTests` 会检查这几项与 `CampusEnv` 是否存在（`xcodebuild test` 需要本机装有 iOS 模拟器运行时）。三维场景页面加载失败或 WebContent 进程连续崩溃 3 次会通知 Dart 显示重试，页面成功加载后计数清零。

## 编译命令

使用一键构建脚本：

```sh
# 1. 开发联调版（iOS 模拟器 Debug 包，直连本机 5180 后端）
./build_ios.sh dev simulator

# 2. 预发布测试版（--no-codesign 产物仅用于验证编译，不能直接装到真机）
CAMPUS_API=https://staging.真实域名 ./build_ios.sh staging release

# 3. 正式上线版（开启 Dart 混淆与符号分离）
./build_ios.sh prod release

# 4. 导出 App Store / TestFlight 归档包 (.ipa)
./build_ios.sh prod ipa
```

真机安装正式版（需先配好 LocalSigning.xcconfig）：`flutter run --release --dart-define-from-file=config/prod.json`。

真机联调时用 `CAMPUS_DEV_HOST=开发机局域网IP ./build_ios.sh dev ...` 指定开发机地址。也可直接调用 `flutter` CLI：

```sh
flutter run --dart-define-from-file=config/dev.json --dart-define=CAMPUS_DEV_HOST=192.168.1.100
```
