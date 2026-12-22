# 校园图景 · iOS 客户端（`iosbranch`）

本分支仅包含 **Flutter 前端与 iOS 原生工程**，与后端服务通过 HTTP/HTTPS 会话接口通信。

## 多版本编译配置（`.xcconfig` + Dart Defines）

工程内置三种版本环境，可独立签名或同机共存调试：

| 版本 (`ENV`) | Bundle ID (`PRODUCT_BUNDLE_IDENTIFIER`) | 桌面名称 | 默认接口 (`config/*.json`) | ATS 安全策略 | Release 混淆 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `dev` | `cn.campusatlas.campusAtlas.dev` | 校园图景 Dev | `http://127.0.0.1:5180` | 允许本地回环/局域网联调 | 关闭 |
| `staging` | `cn.campusatlas.campusAtlas.staging` | 校园图景 Beta | `https://staging-campus.example.edu.cn` | 公网强制 HTTPS | 关闭 |
| `prod` | `cn.campusatlas.campusAtlas` | 校园图景 | `https://campus.example.edu.cn` | 公网强制 HTTPS | Dart 符号剥离与代码混淆 |

## 编译命令

使用一键构建脚本：

```sh
# 1. 开发联调版（iOS 模拟器 Debug 包，直连本机 5180 后端）
./build_ios.sh dev simulator

# 2. 预发布测试版（真机免签 Release 包）
./build_ios.sh staging release

# 3. 正式上线版（开启 Dart 混淆与符号分离）
./build_ios.sh prod release

# 4. 导出 App Store / TestFlight 归档包 (.ipa)
./build_ios.sh prod ipa
```

也可直接调用 `flutter` CLI 并覆盖自定义后端域名：

```sh
flutter run --dart-define-from-file=config/dev.json --dart-define=CAMPUS_API=http://192.168.1.100:5180
```
