# 校园图景

Flutter Web、ASP.NET Core 10 与 SQLite 实现的校园数字孪生课设。Web 前端由后端同源托管。

## 启动

前置环境：安装 **Flutter SDK**（支持 Web 构建）与 **.NET 10 SDK**。

仓库不包含 `frontend/build/web` 构建产物（已被 `.gitignore` 忽略），首次克隆后需先构建前端，再启动后端：

```sh
# 1. 构建 Flutter Web 前端
cd frontend
flutter pub get
flutter build web --no-web-resources-cdn

# 2. 返回项目根目录并启动后端（同源托管前端页面）
cd ..
dotnet run --project backend/Campus.csproj --urls http://localhost:5180
```

浏览器打开 http://localhost:5180 。首次启动默认在当前工作目录创建 `data/campus.db`（在仓库根目录运行即 `./data/campus.db`，可通过 `CAMPUS_DATA` 覆盖为 `backend/data` 等自定义目录），管理员账号 `admin` 及演示教师/学生账号（`teacher01`、`student01`）均会随机生成 12 位高熵初始密码并在终端打印一次，首次登录强制要求修改密码。也可以在首次启动前设置不少于 8 位的 `CAMPUS_ADMIN_PASSWORD` 指定管理员初始密码。学生可在登录窗口自助注册；教师账号由管理员统一创建或批量导入。

开发与验证使用 Flutter 3.x（Dart `^3.13.0`）和 .NET 10：
- 设置 `CAMPUS_DATA` 可更改数据库及会话密钥目录（默认 `./data`）。
- 生产环境（`ASPNETCORE_ENVIRONMENT=Production`）或设置 `CAMPUS_REQUIRE_HTTPS=true` 时默认启用 HTTPS 重定向、HSTS 与 `Secure` 会话 Cookie；若在内网纯 HTTP 反向代理后调试，可设置 `CAMPUS_ALLOW_HTTP=true` 关闭强制 HTTPS。
- 前后端分离调试（如 `flutter run -d chrome`）时，Development 环境自动放行本地 `localhost`/`127.0.0.1` 跨域请求，也可通过 `CAMPUS_CORS_ORIGINS` 指定白名单域名。

### 编译期切换 SQLite / MySQL 后端

后端通过 `backend/database.props` 在编译期选择单实例数据库实现（测试环境默认 `Sqlite`，上线可切 `MySql`，连接串通过环境变量 `CAMPUS_MYSQL_CONNECTION` 注入，不写入仓库配置）：

```sh
# 测试环境（默认编译 SQLite 后端，无需额外参数）
dotnet build backend/Campus.csproj

# 切换为 MySQL 后端（连接池化单实例部署，通过环境变量 CAMPUS_MYSQL_CONNECTION 注入连接串）
dotnet build backend/Campus.csproj -p:DatabaseProvider=MySql
```

## 数据与业务

- 模型中的 13 处建筑与设施（`A/B/C座教学楼`、`一公寓`～`五公寓`、`艺体中心`、`学生食堂`、`小食堂`、`田径场`、`篮球场`）按坐标关联；初始化共生成 196 间空间（含 126 间教学/文体教室、68 间公寓/餐饮房间与 2 处露天运动场地）及 630 条每周课程演示数据（含起止周与单双周）。
- 查询按指定日期、时间、楼层、容量及设备筛选。待审核预约保留时段，相邻时段可分别预约。审核通过前再次检查冲突；支持满员候补 FIFO 自动递补与连续 2–12 周周期预约。
- 管理员在建筑目录支持新增、编辑与带引用保护的建筑删除，在教室详情维护设备、容量与每周课程；课表支持一键导出标准 `.ics` 日历文件（自动跳过法定节假日），建筑/教室/步行路线均支持生成只读深链与二维码分享。
- 报修工单支持故障分类、紧急程度、压缩现场照片上传、同位置重复提交提醒与完工 1–5 星满意度评价；公告支持全校/年级/班级定向投放与定时上下架；后台巡检线程每 5 分钟自动清理过期候补与到期维护状态。
- 校园步行导航基于 4m 精度道路与桥梁网格执行 A* 寻路与视线平滑，并支持下课/上课道路人流粒子模拟、昼夜光影与实时天气氛围（Open-Meteo 代理 + 离线降级）及管理员/教师应急疏散沙盘推演与预案管理。
- 内置物理隔离的纯只读知识库服务（`ReadOnlyKnowledgeService`），支持自然语言查询与 3D 定位、可解释空教室推荐、排课四类冲突检测与三套零冲突调课建议、异常预警与学期利用率优化分析；可选通过环境变量（`CAMPUS_LLM_ENDPOINT`/`CAMPUS_LLM_MODEL`/`CAMPUS_LLM_API_KEY`）或管理员动态配置中心接入外部大模型润色（密钥经 `IDataProtector` 加密存储，未配置或超时自动降级本地规则引擎，绝对无写库权限）。
- 管理工作台内置企业级运维中心：多维统计报表与 UTF-8 CSV 导出（`E1`）、全链路写操作与问答审计日志（`E2`）、细粒度 RBAC 角色与权限矩阵（`E3`）、SQLite `VACUUM INTO` 在线热快照备份与事务回滚（`E4`）、学期只读归档与新学期初始化（`E5`）、`X-API-Key` 开放同步快照接口与 SSO 占位（`E6`）及动态运营规则配置中心（`E7`）。
- SQLite 与 MySQL 均启用外键强约束、参数化查询与事务同步（16 张表结构 100% 一致）；静态场景资源通过 `v=13` 版本查询参数配合浏览器缓存；前端按需刷新并在后台定时同步状态。

## 场景、多端与分支协作

原始 GLB、FBX 和 Blender 工程位于 `model/`。Web 端使用从 GLB 提取的几何、实例矩阵和纹理图集。拖动可平移、右键或 Shift+拖动旋转、滚轮缩放，方向键与 `[` / `]` 键盘漫游；浏览器不支持 WebGL 2 时切换为静态校园平面预览图。

`scripts/build_scene.py` 需要 Python 3 与 Pillow，可重建几何、纹理和实例文件。平面预览图随仓库提供。

- `frontend/lib/api.dart` 与 `session_web.dart` / `session_native.dart` 封装跨端会话客户端：Web 使用同源 Cookie，iOS/Android/macOS 将会话持久化在应用私有支持目录（不写入 `/tmp`）。
- `frontend/lib/scene/` 通过条件导出隔离渲染桥接：Web 端使用同源 `HtmlElementView` iframe；iOS（`WKWebView`）与 Android（`android.webkit.WebView`）通过 `127.0.0.1` 本地回环服务加载打包的三维 WebGL 2 资产（`v=13`）；桌面端（仓库尚未初始化 `frontend/macos/` 平台工程）当前提供升级版二维交互式校园平面沙盘，支持建筑点击、步行路线与应急疏散预览（如需 macOS 原生 `WKWebView`，需在本地执行 `flutter create --platforms=macos .` 后接入）。
- **iOS 本地签名说明**：`frontend/ios/Runner.xcodeproj/project.pbxproj` 使用 `objectVersion = 60`（需 **Xcode 16+**），仓库不提交个人 `DEVELOPMENT_TEAM`。本地真机构建请复制 `frontend/ios/Flutter/LocalSigning.xcconfig.example` 为 `LocalSigning.xcconfig`（已加入 `.gitignore`）并填写个人 Team ID。原生构建请使用 `--dart-define=CAMPUS_API=https://你的服务域名` 指向 HTTPS 后端。
- **三分支同步规范（严禁 `git merge`）**：`main` 分支（前端位于 `frontend/`）与 `android` / `ios` 独立构建分支目录层级不同，**严禁在三分支之间执行 `git merge`**。请始终在 `main` 上提交代码后，使用 `./scripts/sync_branches.sh --dry-run` 预检并执行 `./scripts/sync_branches.sh` 按文件白名单与 SHA-256 校验同步。
- 界面以整幅三维校园为底图，侧栏、顶栏、内容面板与浮窗均为冷色调纯黑白灰磨砂半透明 Liquid Glass 材质，三维建筑保持原生材质无染色。资料参见 [Apple 材质指南](https://developer.apple.com/design/human-interface-guidelines/materials) 与 [排版指南](https://developer.apple.com/design/human-interface-guidelines/typography)。

管理员可在管理工作台或账户菜单内维护用户、角色、班级与校历。系统强制保留至少一名有效管理员。
