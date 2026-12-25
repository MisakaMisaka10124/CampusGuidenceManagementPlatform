# 校园数字孪生管理系统

Flutter Web、ASP.NET Core 10 与 SQLite / MySQL 实现的校园数字孪生课设。Web 前端由后端同源托管。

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

浏览器打开 http://localhost:5180 。`dotnet run` 时首次启动默认在当前工作目录创建 `data/campus.db`（在仓库根目录运行即 `./data/campus.db`）；发布的单文件包默认放在可执行文件旁的 `data/`；两者都可用 `CAMPUS_DATA` 指定其他目录，管理员账号 `admin` 及演示教师/学生账号（`teacher01`、`student01`）均会随机生成 12 位高熵初始密码并在终端打印一次，首次登录强制要求修改密码。也可以在首次启动前设置 `CAMPUS_ADMIN_PASSWORD` 指定管理员初始密码，须同时包含英文字母和数字。学生可在登录窗口自助注册；教师账号由管理员统一创建或批量导入。

开发与验证使用 Flutter 3.50.1（Dart `^3.13.0`）和 .NET 10，CI 与发布流水线的版本统一记录在 `.github/tool-versions.env`：
- Web 根目录：依次查找内容根目录与可执行文件旁的 `../frontend/build/web`（取第一个含 `index.html` 的），可用 `CAMPUS_WEB_ROOT` 指定；启动日志会打印实际使用的 Web 根目录与数据目录。
- 设置 `CAMPUS_DATA` 可更改数据库及会话密钥目录（默认 `./data`）。
- 生产环境（`ASPNETCORE_ENVIRONMENT=Production`）或设置 `CAMPUS_REQUIRE_HTTPS=true` 时默认启用 HTTPS 重定向、HSTS 与 `Secure` 会话 Cookie；若在内网纯 HTTP 反向代理后调试，可设置 `CAMPUS_ALLOW_HTTP=true` 关闭强制 HTTPS。
- 前后端分离调试（如 `flutter run -d chrome`）时，Development 环境自动放行本地 `localhost`/`127.0.0.1` 跨域请求，也可通过 `CAMPUS_CORS_ORIGINS` 指定白名单域名。
- 监听地址优先级：`--urls` > `ASPNETCORE_URLS` > `CAMPUS_URLS` > 默认 `http://localhost:5180`。
- `backend/appsettings.json` 不入库（已 gitignore），需要时复制 `backend/appsettings.Example.json`；其中不得写入任何密码或连接串。

### 主机位与接口路径集中配置

前后端所有网络地址与 API 路径各自只在一个文件中维护，改端口、域名或接口前缀时只需改这里：

- 后端 `backend/ApiRoutes.cs`：`NetworkConfig`（默认监听 scheme/host/端口 5180、本机 CORS 主机、天气接口与默认坐标）与 `ApiRoutes`（全部 `/api/*` 路由常量）。
- 前端 `frontend/lib/api_config.dart`：`ApiHost`（`CAMPUS_API` 覆盖地址、开发端口 5180、iOS 模拟器 `127.0.0.1`、Android 模拟器 `10.0.2.2`、真机联调 `CAMPUS_DEV_HOST`、三维场景回环主机、超时与 NTP 服务器）与 `ApiPaths`（全部接口相对路径）。

### 数据库：编译期切换 SQLite / MySQL，首次启动自动建库

数据库实现在**编译期**确定，运行时不会在两者之间切换：`backend/database.props` 默认 `DatabaseProvider=Sqlite`，命令行 `-p:DatabaseProvider=MySql` 可临时覆盖。`Campus.csproj` 据此定义编译符号，只把对应驱动编进程序。

- **SQLite**：首次启动在 `CAMPUS_DATA`（默认 `./data`）下自动创建 `campus.db`，自动建表、增量迁移并写入演示数据。
- **MySQL**：连接串只能通过环境变量 `CAMPUS_MYSQL_CONNECTION` 注入（未设置直接拒绝启动，不会回退到配置文件），且必须包含 `Database=库名`。若该库不存在，启动时会用同一账号自动执行 `CREATE DATABASE IF NOT EXISTS ... utf8mb4`，随后自动建表与写入演示数据，无需手动建库（账号需有建库权限）。

```sh
# 默认 SQLite
dotnet run --project backend/Campus.csproj --urls http://localhost:5180

# MySQL
export CAMPUS_MYSQL_CONNECTION="Server=127.0.0.1;Port=3306;Database=campus;Uid=campus;Pwd=***;"
dotnet run --project backend/Campus.csproj -p:DatabaseProvider=MySql --urls http://localhost:5180
```

两种实现的 16 张表结构一致，但数据不会自动互相迁移：切换数据库后会得到一份全新初始化的数据。在线热快照与回滚（`VACUUM INTO`）仅 SQLite 支持。

## 数据与业务

- 模型中的 13 处建筑与设施（`A/B/C座教学楼`、`一公寓`～`五公寓`、`艺体中心`、`学生食堂`、`小食堂`、`田径场`、`篮球场`）按坐标关联；初始化共生成 196 间空间（含 126 间教学/文体教室、68 间公寓/餐饮房间与 2 处露天运动场地）及 630 条每周课程演示数据（含起止周与单双周）。
- 预约范围：只有教学楼里的教室（含多媒体教室、笔记本实验室等按教室登记的房间）、自习室、研讨室和图书馆可以预约，前后端同一规则；宿舍、食堂、场馆不提供预约入口。
- 查询按指定日期、时间、楼层、容量及设备筛选。待审核预约保留时段，相邻时段可分别预约。审核通过前再次检查冲突；支持满员候补 FIFO 自动递补与2 / 4 / 8 周周期预约（上限 8 周，逐周返回结果）。
- 管理员在建筑目录支持新增、编辑与带引用保护的建筑删除，在教室详情维护设备、容量与每周课程；课表支持一键导出标准 `.ics` 日历文件（自动跳过法定节假日），建筑/教室/步行路线均支持生成只读深链与二维码分享。
- 报修工单支持故障分类、紧急程度、压缩现场照片上传、同位置重复提交提醒与完工 1–5 星满意度评价。网页端选本地图片；App 端可拍照或从相册选图。两端都压成 JPEG data URL：长边从 800 起逐档缩小，质量先 72 后 50，不超过 300000 字符（后端上限 320000）。相机或相册权限被拒时提示去系统设置打开。公告支持全校/年级/班级定向投放与定时上下架（教师只能投放到本人授课的班级）；后台巡检线程每 5 分钟自动清理过期候补与到期维护状态。
- 校园步行导航基于 4m 精度道路与桥梁网格执行 A* 寻路与视线平滑，并支持昼夜光影与实时天气氛围（Open-Meteo 代理 + 离线降级）及管理员/教师应急疏散沙盘推演与预案管理。天气与疏散入口横屏在左侧栏、竖屏在「更多」，点开后从入口旁弹出小窗。
- 内置物理隔离的纯只读知识库服务（`ReadOnlyKnowledgeService`），前端入口为「校园智能问答助手」（横屏在左侧栏，竖屏在底栏「问答」），支持自然语言查询与 3D 定位、可解释空教室推荐、排课冲突检测（教室、教师、班级、设备、预约、维护、考试周）与最多三套调课建议、异常预警与学期利用率优化分析；可选通过环境变量（`CAMPUS_LLM_ENDPOINT`/`CAMPUS_LLM_MODEL`/`CAMPUS_LLM_API_KEY`）或管理员动态配置中心接入外部大模型（密钥经 `IDataProtector` 加密存储）。大模型通过「校园命令行」查数据：后端定义了一组只读白名单命令（`calendar`、`rooms free`、`room/teacher/class schedule`、`building info`、`bookings mine`、`repairs list`、`announcements`、`stats utilization`），模型输出 `$ 命令` 行，后端解析后只在按调用者权限裁剪过的只读快照上执行并回填结果（不是真实 shell，不启动进程、不拼 SQL；每轮最多 3 条、最多 3 轮、总时长 12 秒），执行过的命令会作为引用展示并写入审计；超时或失败先退回「规则结论 + 润色」，再退回本地规则引擎，绝对无写库权限。
- 管理工作台内置企业级运维中心：多维统计报表与 UTF-8 CSV 导出（`E1`）、全链路写操作与问答审计日志（`E2`）、细粒度 RBAC 角色与权限矩阵（`E3`）、SQLite `VACUUM INTO` 在线热快照备份与事务回滚（`E4`）、学期只读归档与新学期初始化（`E5`）、`X-API-Key` 开放同步快照接口（`E6`；统一身份认证尚未实现，`/api/sso/status` 如实返回 `implemented=false`，回调固定返回 501）及动态运营规则配置中心（`E7`）。
- SQLite 与 MySQL 均启用外键强约束、参数化查询与事务同步（16 张同名表，由各自的 `EnsureSchema` 建立，列定义保持对应）；静态场景资源通过 `v=18` 版本查询参数配合浏览器缓存；前端按需刷新并在后台定时同步状态。

## 场景、多端与分支协作

原始 GLB、FBX 和 Blender 工程体积过大，不在仓库中（`model/`、`exports/` 已被忽略），需要重建场景时自行放到其中一个目录。Web 端使用从 GLB 提取的几何、实例矩阵和纹理图集。拖动可平移、右键或 Shift+拖动旋转、滚轮缩放，方向键与 `[` / `]` 键盘漫游；浏览器不支持 WebGL 2 时切换为静态校园平面预览图。

`scripts/build_scene.py` 需要 Python 3 与 Pillow，可重建几何、纹理和实例文件；它会校验 GLB 结构以及 `scene.js` 依赖的材质顺序（8×14 图集、10 号天空盒），不符合时直接报错，不会留下半成品。平面预览图 `campus.webp` 随仓库提供，不由脚本生成。

- `frontend/lib/api.dart` 与 `session_web.dart` / `session_native.dart` 封装跨端会话客户端：Web 使用同源 Cookie，iOS/Android 将会话持久化在应用私有支持目录（不写入 `/tmp`）。
- `frontend/lib/scene/` 通过条件导出隔离渲染桥接：Web 端使用同源 `HtmlElementView` iframe。视图工厂全局只注册一次（Flutter Web 不能注销）；`creationParams` 会经平台通道编码，只能传整数编号，再按编号取回该实例的 iframe，不能直接传 iframe 对象。iOS（`WKWebView`）与 Android（`android.webkit.WebView`）通过 `127.0.0.1` 本地回环服务加载打包的三维 WebGL 2 资产（`v=18`），页面加载失败或 25 秒内没有就绪会显示重试按钮；桌面端（仓库尚未初始化 `frontend/macos/` 平台工程）当前提供升级版二维交互式校园平面沙盘，支持建筑点击、步行路线与应急疏散预览（如需 macOS 原生 `WKWebView`，需在本地执行 `flutter create --platforms=macos .` 后接入）。
- **iOS 本地签名说明**（在 `iosbranch` 上操作）：工程使用 `objectVersion = 54`，构建需 **Xcode 26+**（iOS 26 SDK 的 `UIGlassEffect`），仓库不提交个人 `DEVELOPMENT_TEAM`。本地真机构建请复制 `ios/Flutter/LocalSigning.xcconfig.example` 为 `LocalSigning.xcconfig`（已加入 `.gitignore`）并填写个人 Team ID；模板里的 Bundle ID 示例带 `.dev` 后缀，避免调试包覆盖正式包。真机运行：`flutter run -d <设备 ID> --dart-define-from-file=config/dev.json`。原生构建请使用 `--dart-define=CAMPUS_API=https://你的服务域名` 指向 HTTPS 后端。
- **三分支同步规范（严禁 `git merge`）**：`main` 分支（前端位于 `frontend/`）与 `android` / `ios` 独立构建分支目录层级不同，**严禁在三分支之间执行 `git merge`**。请始终在 `main` 上提交代码后，先执行 `./scripts/sync_branches.sh all`（默认 dry-run，只列出差异），确认后执行 `./scripts/sync_branches.sh --apply all` 写入 `androidbranch` / `iosbranch` 的 worktree（已有 worktree 会直接复用），再在 worktree 中 `flutter analyze`、构建并各自 commit / push；脚本本身从不提交。同步范围只有 `lib`、`web`、`fonts` 与 `pubspec.yaml/lock`：**原生壳（`android/`、`ios/`）自阶段 5 起归各自分支所有**，可在分支上直接修改，脚本不会再覆盖或清理它们。main 上的 `frontend/android`、`frontend/ios` 只是早期来源，不保证与分支一致：**修改原生壳请直接在对应分支上改，并在分支上构建验证**，不要在 main 上改了再指望同步过去。main 上被 `.gitignore` 忽略的构建产物（如 `web/scene-assets.build/`）不会被同步；`verify_branch_sync.sh` 会比对符号链接目标与空目录，并报告分支误提交的 `.DS_Store`。
- **原生分支构建**：`androidbranch` 根目录 `./build_android.sh <dev|staging|prod> <debug|profile|release|appbundle>`（正式签名读取 gitignore 的 `android/key.properties`，prod release 缺签名拒绝构建，staging 本地验证需 `CAMPUS_ALLOW_DEBUG_SIGNING=1`；真机联调可 `adb reverse tcp:5180 tcp:5180` 后用 `CAMPUS_DEV_HOST=127.0.0.1`）；`iosbranch` 根目录 `./build_ios.sh <dev|staging|prod> <simulator|debug|release|ipa|config-only>`（真机联调用 `CAMPUS_DEV_HOST=开发机局域网IP`）。iOS 已附带 `PrivacyInfo.xcprivacy` 隐私清单；Profile 配置使用 Dev 环境，非 dev 构建会在打包阶段去掉局域网明文（`NSAllowsLocalNetworking`）与 `NSLocalNetworkUsageDescription`。staging 构建需 `CAMPUS_API=https://真实域名`。
- 界面以整幅三维校园为底图，侧栏、顶栏、内容面板与浮窗均为冷色调纯黑白灰磨砂半透明 Liquid Glass 材质，三维建筑保持原生材质无染色。资料参见 [Apple 材质指南](https://developer.apple.com/design/human-interface-guidelines/materials) 与 [排版指南](https://developer.apple.com/design/human-interface-guidelines/typography)。

管理员可在管理工作台或账户菜单内维护用户、角色、班级与校历。系统强制保留至少一名有效管理员。

### 角色与权限

权限由后端按角色计算，前端只按下发的权限显示入口，后端逐个接口再校验一次：

| 角色 | 权限 |
| --- | --- |
| 管理员 | 全部 |
| 院系管理员 | 课程编辑、预约审核、发布公告、统计报表、操作日志、应急疏散 |
| 维修人员 | 报修处理、统计报表 |
| 观察员 | 统计报表、操作日志 |
| 教师 | 发布公告（限本人授课班级）、应急疏散 |

有统计报表或操作日志权限的账号也能进入工作台，但只看到自己有权限的工具；批量导入、用户管理、备份、归档、接口密钥和运营规则仍只对管理员开放。

### 扫码

- 手机：「更多」→「扫描二维码」，可以直接拍或从相册选图；电脑：左侧栏上传二维码图片识别。扫到本系统的分享链接（建筑、教室、路线）直接在应用内打开，其他内容显示原文并可复制。
- 分享二维码内容是带路径的完整链接，用手机相机扫也能在浏览器里打开同一位置。
- 权限：`iosbranch` 的 `Info.plist` 声明 `NSCameraUsageDescription`、`NSPhotoLibraryUsageDescription`；`androidbranch` 声明 `CAMERA`，相册选图走系统选择器，不需要存储权限。拒绝相机后仍可从相册选图；Android 上需要到系统设置里重新打开相机权限。
- Web 端摄像头扫码用到的识别库从 CDN 加载，离线时请改用上传图片。

## 发布流程

发布由 `.github/workflows/release.yml` 自动完成：后端与 Web 前端取 main，Android 取 `androidbranch`，最后汇总到一个 GitHub Release。iOS 不在流水线中发布，需要时在 `iosbranch` 本地用 Xcode 签名安装。

- **触发**：在 main 上打 tag 并推送。prod 用 `vX.Y.Z`（如 `git tag v1.2.3 && git push origin v1.2.3`），staging 用 `vX.Y.Z-beta.N`（如 `v1.2.3-beta.1`），两类 tag 互不混用，其他格式直接拒绝。也可在 Actions 页手动运行 Release（只能选 main，版本号格式须与所选环境一致，tag 已存在会拒绝，默认先建草稿）。同一时间只跑一个发布，后来的排队。发布前先把 main 与 `androidbranch` 推送到远端，流水线读取的是远端分支。
- **Android 提交校验**：注入签名之前，先确认 Android 提交在 `androidbranch` 上（手动指定的 `android_ref` 也只能是它或它的历史提交），再用 `scripts/verify_branch_sync.sh` 与发布用的 main 提交逐文件比对哈希，未同步直接拒绝。
- **产物**：`campus-server-<sqlite|mysql>-<linux-x64|win-x64>-*.zip`（自带 .NET 运行环境的单文件后端，内置 Web 前端与启动脚本，无需安装 .NET；SQLite 版使用系统 SQLite 库，Linux 需要 `libsqlite3.so.0`，如 `apt install libsqlite3-0`；警告视为错误）、`campus-web-*.zip`、Android 的 apk 与 aab（含混淆符号表）、`SHA256SUMS.txt`。staging 产物文件名带 `-staging`。Release 说明记录各产物来自哪个分支的哪个提交。
- **冒烟测试**：发布前在无关目录直接启动 Linux SQLite 单文件包，首页与 `/api/time` 都返回 200、数据目录落在可执行文件旁才继续。
- **版本号**：tag 或手动输入的版本作为版本名（Web 与 Android 的构建名取 `X.Y.Z` 部分），构建号为「发布提交在 main 上的提交数 × 100000 + 运行序号」，换提交必然递增，同一提交重跑也不会变小；任一已发布的 tag（本次 tag 除外）不在本次提交的历史里（即从更早的 main 提交补发），流水线直接拒绝，避免构建号倒退。Web 包按所选环境注入 `CAMPUS_ENV`。本地构建不传 `--build-name/--build-number` 时使用 `pubspec.yaml` 中的版本号。
- **测试**：发布流水线自己会跑前端 `flutter test` 与后端单元测试，不依赖 CI 是否通过；任何产物缺失都会报错，重跑时已存在的 Release 改为覆盖上传同名产物。
- **审批**：prod 发布的 Android 构建与 Release 创建绑定 `production` 环境，需在 Settings → Environments → production 配置审批人后才会被拦下等待放行。所有 action 都钉到 commit SHA。
- **仓库变量（Settings → Variables）**：`CAMPUS_API_PROD`、`CAMPUS_API_STAGING`（移动端后端地址，必须是 https 真实域名；占位域名会被构建脚本拒绝）。
- **仓库密钥（Settings → Secrets）**：`ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`。keystore 与密码不要提交仓库，并务必备份。
- **缺配置时的行为**：缺少所选环境的后端地址变量直接拒绝（prod 不会退回 staging 地址）；prod 缺 Android 签名时构建脚本直接拒绝；staging 缺 Android 签名时用 debug 签名（仅供测试安装）；配置了 keystore 却缺口令或别名同样拒绝。
