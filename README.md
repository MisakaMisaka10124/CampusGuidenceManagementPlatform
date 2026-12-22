# 校园图景 · Android 客户端（`androidbranch`）

本分支仅包含 **Flutter 前端与 Android 原生工程**，与后端服务通过 HTTP/HTTPS 会话接口通信。

## 多版本编译配置（Flavors + Dart Defines）

工程内置三种版本环境，可同机共存安装：

| 版本 (`--flavor`) | 包名 (`applicationId`) | 应用名 | 默认接口 (`config/*.json`) | 明文 HTTP | Release 混淆/分包 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `dev` | `cn.campusatlas.campus_atlas.dev` | 校园图景 Dev | `http://10.0.2.2:5180` | 允许（本地联调） | 关闭 |
| `staging` | `cn.campusatlas.campus_atlas.staging` | 校园图景 Beta | `https://staging-campus.example.edu.cn` | 禁止（仅 HTTPS） | R8 资源压缩 |
| `prod` | `cn.campusatlas.campus_atlas` | 校园图景 | `https://campus.example.edu.cn` | 禁止（仅 HTTPS） | R8 + ABI 分包 + Dart 符号混淆 |

## 编译命令

使用一键构建脚本：

```sh
# 1. 开发联调版 Debug APK（连接宿主机 5180 端口）
./build_android.sh dev debug

# 2. 预发布测试版 Release APK
./build_android.sh staging release

# 3. 正式上线版 Release APK（自动按 ABI 分包并开启 Dart 代码混淆）
./build_android.sh prod release

# 4. 正式上线版 Google Play AppBundle (.aab)
./build_android.sh prod appbundle
```

也可直接调用 `flutter` CLI 并覆盖自定义后端域名：

```sh
flutter run --flavor dev --dart-define-from-file=config/dev.json --dart-define=CAMPUS_API=http://192.168.1.100:5180
```
