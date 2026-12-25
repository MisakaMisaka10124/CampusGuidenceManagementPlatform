# 校园数字孪生管理系统 · Android 客户端（`androidbranch`）

本分支仅包含 **Flutter 前端与 Android 原生工程**，与后端服务通过 HTTP/HTTPS 会话接口通信。

## 多版本编译配置（Flavors + Dart Defines）

工程内置三种版本环境，可同机共存安装：

| 版本 (`--flavor`) | 包名 (`applicationId`) | 应用名 | 默认接口 (`config/*.json`) | 明文 HTTP | Release 混淆/分包 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `dev` | `cn.campusatlas.campus_atlas.dev` | 校园数字孪生管理系统 Dev | 不写，由 `lib/api_config.dart` 推导为 `http://10.0.2.2:5180` | 仅 127.0.0.1 / localhost / 10.0.2.2 | 关闭 |
| `staging` | `cn.campusatlas.campus_atlas.staging` | 校园数字孪生管理系统 Beta | 占位域名，构建时必须用 `CAMPUS_API` 覆盖 | 禁止（仅 HTTPS） | R8 资源压缩 |
| `prod` | `cn.campusatlas.campus_atlas` | 校园数字孪生管理系统 | 占位域名，构建时必须用 `CAMPUS_API` 覆盖 | 禁止（仅 HTTPS） | R8 + 仅 arm64-v8a + Dart 符号混淆 |

主机位与网络位统一在 `lib/api_config.dart`（`ApiHost` / `ApiPaths`）维护，本分支 `lib/` 由 main 的 `frontend/lib/` 镜像同步，不要在分支上单独改。

## 编译命令

使用一键构建脚本：

```sh
# 1. 开发联调版 Debug APK（连接宿主机 5180 端口）
./build_android.sh dev debug

# 1b. 真机联调：把手机的 5180 反向代理到开发机，再走回环
adb reverse tcp:5180 tcp:5180
CAMPUS_DEV_HOST=127.0.0.1 ./build_android.sh dev debug

# 2. 预发布测试版 Release APK
CAMPUS_API=https://staging.真实域名 ./build_android.sh staging release

# 3. 正式上线版 Release APK（只出 arm64-v8a 并开启 Dart 代码混淆）
CAMPUS_API=https://真实域名 ./build_android.sh prod release

# 4. 正式上线版 Google Play AppBundle (.aab)
CAMPUS_API=https://真实域名 ./build_android.sh prod appbundle
```

正式签名：在 `android/key.properties` 写入 `storeFile` / `storePassword` / `keyAlias` / `keyPassword`（该文件与 keystore 均已 gitignore）。缺少时两者都拒绝构建；staging 本地验证可设 `CAMPUS_ALLOW_DEBUG_SIGNING=1` 改用 debug 签名，prod 始终要求正式签名。

原生部分：Android 12+ 系统启动页样式在 `android/app/src/main/res/values-v31`、`values-night-v31`（图标用自适应图标前景）；预测性返回已在 Manifest 开启。

原生壳（`android/`）归本分支所有，改动直接在这里提交并在这里构建验证。干净克隆后先运行一次 `flutter pub get` 生成 `android/local.properties`（也可设置 `FLUTTER_ROOT`）。权限：`CAMERA` 用于扫码和报修拍照，相册选图走系统选择器，不需要存储权限；拒绝相机后需在系统设置里重新打开。三维场景页面加载失败或渲染进程连续崩溃（重建按 1s、2s、4s 退避，最多 3 次）会通知 Dart 显示重试。Gradle 一次打包多个 flavor 时跳过 `CAMPUS_ENV` 一致性检查并给出警告，请用 `build_android.sh` 逐个 flavor 构建。

也可直接调用 `flutter` CLI：

```sh
flutter run --flavor dev --dart-define-from-file=config/dev.json --dart-define=CAMPUS_DEV_HOST=127.0.0.1
```
