# 校园数字孪生管理系统（CampusGuidenceManagementPlatform）前端开发文档

> 适用范围：Flutter Web / macOS / iOS / Android 多端前端与 WebGL 2 三维校园渲染引擎  
> 技术栈：Flutter 3.50.1（Dart SDK `^3.13.0`，版本见 `.github/tool-versions.env`）+ `material_ui` + `http` + `pointer_interceptor` + `mobile_scanner` / `zxing2` / `image_picker`（扫码）+ 自研 WebGL 2 场景引擎（`scene.js`）

---

## 1. 目录结构与核心模块

```text
frontend/
├── pubspec.yaml                  # 依赖声明、字体（Campus Sans）、三维资产打包配置与版本号（当前 1.2.5+125）
├── test/                         # 单元与组件测试（flutter test）：App 更新 SemVer 与链接守卫、账号规则、公告范围、预约模板、Cookie 合并、边缘右滑返回、格式化、键盘弹窗（含输入框焦点保留）、面板标题栏与模板卡片布局、导航数据、扫码、分享链接、照片压缩、授时
├── lib/
│   ├── main.dart                 # 应用入口、Theme/Apple HIG 色板、主状态 _Campus（含四参权限视图、O(1) 索引缓存与局部刷新）、App 更新弹窗（§1）、锚定小窗（天气含30分钟覆盖到期/问答/无障碍校园导航与整栋维修提醒）、含班级与分类筛选的全局搜索、分页通知中心（待办/全部 + 类别筛选 + 个人偏好与免打扰）、个人多设备会话管理与建筑目录（含删除影响预览）
│   ├── app_update.dart           # 语义化版本 SemVer 规范化比对、忽略本版策略、Android Release APK / iOS Releases 下载链接构造与平台弹窗判断（§1）
│   ├── account_rules.dart        # 姓名（仅中文或英文字母）、大陆手机号、强口令（普通≥8位、管理员≥10位且防弱口令）校验
│   ├── design.dart               # Apple HIG Liquid Glass 设计系统（HigTokens、CampusPalette、Glass、GlassCircleButton、GlassButton、GlassSelectField、GlassSegmentedControl、GlassDialog、SectionHeading、BookingTemplateTile、GlassSkeletonView、GlassEmptyState；`interceptScenePointers` 决定 `PointerInterceptor` 是否生效）
│   ├── glass_web.dart            # Web 端深色偏好/预约模板持久化、文本导出(.ics/.csv)、压缩图片上传（报修照片）与深链 URL 读写
│   ├── glass_native.dart         # 原生端应用私有支持目录偏好/预约模板持久化、文本读取、深链辅助，以及报修拍照/相册选图（`image_picker`）
│   ├── qr_code.dart              # 零依赖纯 Dart ISO/IEC 18004 二维码编码器与 Apple Liquid Glass 分享弹窗（A8）
│   ├── qr_scan.dart              # 扫码：手机拍照 / 相册选图，电脑上传图片；分享链接交给 openSharedTarget 在应用内打开
│   ├── photo_compress.dart       # 报修照片压缩（网页与 App 同一规则：长边 800 起逐档缩小、JPEG 质量 72/50、不超过 300000 字符）与权限被拒异常
│   ├── share_link.dart           # 分享链接生成（composeShareUrl，带子路径的完整网址）与扫码结果分类（classifyScan，只在本平台主机上带 share 参数时才在应用内打开）
│   ├── announcement_scope.dart   # 公告编辑器投放范围初值：编辑旧公告时保留原范围与目标班级，新建时教师只能选授课班级
│   ├── booking_template_store.dart # 预约模板按账号分组存储、旧版不分账号数据迁移与损坏内容备份
│   ├── cookie_merge.dart         # 并发请求的 Set-Cookie 合并：只有更晚发出的请求能改写 Cookie，旧会话不覆盖新会话
│   ├── glass_shapes.dart         # iOS 玻璃组：同一原生容器内的玻璃形状描述与按帧合并提交
│   ├── resources.dart            # part of main.dart：课表页（含 .ics 导出含预约候补与冲突检测调课）、教师「我的班级」页、教室资源目录（按座/独占容量徽标）、预约/候补全流程（原地改期/签到/提前结束/催审/事件时间线/服务端模板）、报修三视图维修专员工作台与留言/时间线/评价闭环、多目标公告（年级下拉/实时受众预览/详情已读/确认收到/按班未读统计/催读/下架）、建筑增改删、院系/班级（含班主任选择器）与账号生命周期/Grant 授权管理
│   ├── workbench.dart            # part of main.dart：NTP 标准时钟横幅、学期与校历管理、7天×5节周课表网格、空教室智能找房（按座/独占可用性）、应急疏散推演（C6）、「校园智能问答助手」问答/推荐/异常预警弹窗、管理工作台与企业级运维中心（双人确认待办、注册核验、学籍花名册、E1–E7）
│   ├── time_sync.dart            # 前端标准授时服务（CampusTimeSync：启动校准、每日 00:00 自动校准、教学周次与单双周推算）
│   ├── time_sync_native.dart     # 原生端 RFC 5905 UDP 123 NTPv4 客户端（失败自动回退 /api/time RTT 校准）
│   ├── time_sync_web.dart        # Web 端 Cristian RTT 半程延迟补偿授时器（受限于浏览器网络栈，对接后端 /api/time）
│   ├── navigation.dart           # 4m 精度校园道路/桥梁网格 RLE 解码、A* 寻路与 C6 警戒避险疏散路径
│   ├── api_config.dart           # 唯一的主机位/路径配置：ApiHost（CAMPUS_API、开发端口 5180、模拟器回环、CAMPUS_DEV_HOST、场景回环、超时、NTP 服务器）与 ApiPaths（全部接口相对路径）；新增接口只改这里
│   ├── api.dart                  # 统一 API 客户端（含 getJson / getText / send / weather 与 ApiException），地址与路径全部取自 api_config.dart
│   ├── session_web.dart          # Web 端 BrowserClient（withCredentials）会话实现
│   ├── session_native.dart       # 原生端持久化 Cookie 会话存储（应用私有支持目录，支持 Cookie 过期与多端重启保持登录）
│   ├── build_config.dart         # 编译期配置（应用名称、环境标识；后端地址统一见 api_config.dart）
│   └── scene/
│       ├── scene.dart            # 条件导出三维场景组件
│       ├── browser.dart          # Web 端 HtmlElementView iframe 桥接（工厂只注册一次；creationParams 只传整数编号再取回 iframe；postMessage 同源校验双向通信，v=18）
│       └── native.dart           # iOS/Android 本地 127.0.0.1 回环 HTTP 资产服务 + 原生 WebView 桥接（v=18）；原生端回报 onLoadError、25 秒未就绪超时，均显示「点击重试」；桌面端提供二维交互式校园平面沙盘
└── web/
    ├── index.html                # Web 入口（仅清理自身旧版本缓存）
    ├── scene.html                # WebGL 2 三维校园承载页、#fx 粒子层与磨砂标注/疏散覆盖层样式（scene.js?v=18）
    ├── scene.js                  # WebGL 2 渲染器、95 个 OBB 遮挡消隐、首次 FPV 运镜、C5 昼夜光照与雨雪雾氛围（无楼体染色、无夜间窗灯）、C6 应急疏散覆盖层
    └── scene-assets/             # scene.json / campus.bin.gz / materials.jpg / skybox.jpg / campus.webp
```

---

## 2. Apple HIG 液态磨砂玻璃设计规范（`design.dart`）

全端 UI 严格遵循 Apple Human Interface Guidelines（Materials / Liquid Glass）：
- **色板策略（`CampusPalette`）**：主体采用克制的单色体系（浅色 `#F5F5F7` / `#141416` / `#86868B`，深色 `#111114` / `#F5F5F7` / `#8E8E93`），仅在教室/业务状态胶囊中使用语义色（空闲绿 `#059669` / `#34D399`、上课或占用红 `#DC2626` / `#F87171`、维护或告警琥珀 `#D97706` / `#FBBF24`）。
- **字号与文案**：小字统一用 `HigTokens.footnote`（12.5），不再写说明性小字；确认语和提示只写事实本身。
- **核心组件**：
  - `Glass`：三段微光渐变 + 高斯模糊 + 高光细描边 + 柔影。
  - `GlassCircleButton`：46×46 圆形磨砂浮钮（用于竖屏左上角搜索与首页右上角带未读角标的通知铃铛）。
  - `GlassSelectField`：自绘磨砂弹出菜单，替代原生 `DropdownButton`（彻底避免 Web iframe 吞点击与色板违和）。
  - `GlassSegmentedControl<T>`：Apple 胶囊分段切换器。
  - `showGlassModal` + `GlassDialog`：统一缩放+淡入回弹磨砂弹窗（全局通知中心、表单、详情、确认框统一使用）。键盘弹起时弹窗贴着键盘上沿、按剩余高度收缩，底部按钮跟内容一起滚动；窄屏浮层与小窗同样扣掉键盘高度（`MediaQuery.viewInsetsOf`）。新增弹窗不要自己处理键盘。弹窗内容必须始终是滚动区里的第一个子节点（键盘升降只增减尾部按钮），否则输入框会被重建而丢焦点。
  - `SectionHeading`：面板标题栏，按钮贴右边缘（最宽占 60%），面板宽度小于 560 时按钮移到标题下方；`main.dart` 的 `section()` 已统一使用，新增面板不要自己拼标题行。
  - `BookingTemplateTile`：预约模板卡片，「一键发起」与删除按钮固定在卡片内，文字单行省略。
  - `GlassSkeletonView` / `GlassEmptyState`：统一加载骨架屏与带行动按钮的引导式空状态。

---

## 3. 自适应布局与核心交互

| 维度 | 横屏模式（`width >= 820`） | 竖屏模式（窄屏 / 移动端） |
| :--- | :--- | :--- |
| **全局搜索** | 置顶于左侧展开导航栏最上方（收起时为顶部搜索图标），支持 `⌘K` / `Ctrl+K` 快捷键 | 左上角 46×46 磨砂圆钮，点按以弹簧动画横向弹开为长条磨砂搜索框 |
| **通知中心** | 仅首页右上角磨砂铃铛（带未读红点角标），点按打开 `showGlassModal`；二级页面不显示 | 同横屏，仅首页右上角显示 |
| **主导航** | 左侧磨砂玻璃列表（支持折叠为 68px 紧凑图标栏）；管理员置顶「管理工作台」；页面入口后依次为校园导航、天气、智能问答、疏散（需 `evac:run`），后三者从入口旁弹出锚定小窗；明暗切换在侧栏顶部 | 底部 4 入口磨砂胶囊（`课表 / 导航 / 问答 / 更多`）；预约管理、天气、疏散、其余模块、账户与深浅色主题收纳进「更多」二级磨砂菜单 |
| **系统返回** | `Esc` 关闭搜索 | `PopScope` 按「收起搜索 → 关二级菜单/浮窗 → 返回 3D 场景 → 退出」顺序响应 |
| **3D 互操作** | 所有浮层与弹窗均包裹 `PointerInterceptor`（仅 Web 生效，由 `interceptScenePointers` 控制，防止穿透至 WebGL iframe；iOS 上它会铺全屏原生视图抢走输入焦点，故不启用，手机上层控件本身即可挡住触摸；三维场景与原生玻璃视图均包在 `ExcludeFocus` 里不抢焦点）；动画/悬停期间自动暂停场景重绘省电 | 底部悬浮窗叠加 `SafeArea` 与 `maxHeight` 滚动约束 |

> **竖屏布局冻结**：竖屏现有布局（左上搜索钮、首页右上铃铛、底部 4 入口胶囊 `课表 / 导航 / 问答 / 更多`，Stage 7 按用户要求调整）不得改动；新增功能按钮一律放进 `main.dart` 中竖屏「更多功能与设置」二级菜单。
>
> **管理工作台入口**：`canOpenWorkbench`（已登录且为管理员，或有 `analytics:read` / `audit:read`）决定入口显示与页面 7 是否可停留；刷新后权限失效会自动退回首页。页面标题管理员为「管理工作台」，其余为「工作台」。
>
> **分享与扫码**：分享二维码编码 `composeShareUrl` 生成的完整网址（`https://域名/子路径/?share=building|room|route&…`），网页打开链接与扫码都进入 `openSharedTarget`，执行时按 id 取最新数据，目标不存在时提示而不跳转。手机「更多」里扫码（拍照 / 相册），电脑左侧栏上传图片识别；Web 端摄像头识别库从 CDN 加载。
>
> **报修现场照片**：网页端选本地文件；App 端弹出「拍照 / 从相册选择」，走 `image_picker`。压缩在 `photo_compress.dart`：长边从 800 起逐档缩小到 280，每档先试 JPEG 质量 72 再试 50，结果不超过 300000 字符；透明图铺白底；无法解码或仍超限返回失败。相机或相册权限被拒时提示去系统设置打开。Android 需要 `CAMERA` 权限，iOS 需要相机与相册用途说明（扫码和报修共用），二者都写在各自分支的原生壳里。
>
> **弹窗异步约定**：`showGlassModal` 内的首次加载放在 `WidgetsBinding.instance.addPostFrameCallback` 中触发，不要在 `build` 里直接请求；异步回调更新弹窗状态时使用 `workbench.dart` 的 `guardSetter(context, setModalState)`，避免弹窗关闭后继续 `setState`。

---

## 4. 前端标准时间校准（`time_sync*.dart`）

前端不依赖用户设备本地不准确时钟，维护 UTC+8 标准时间基准：
1. **启动校准**：应用初始化时调用 `timeSync.start(...)`：
   - 原生端（`time_sync_native.dart`）直接发起 RFC 5905 UDP 123 NTPv4 握手（`ntp.ntsc.ac.cn`、`ntp.aliyun.com`、`ntp.tencent.com`、`time.apple.com`、`pool.ntp.org`），若校园网封锁 UDP 123 则回退至 `/api/time` 半程 RTT 校准。
   - Web 端（`time_sync_web.dart`）受浏览器安全沙箱限制无法直连 UDP 123，通过无缓存请求 `/api/time` 执行 Cristian 半程 RTT 延迟补偿与后端标准时钟对齐。
2. **每日零点自动校准与局部刷新**：内部 `_scheduleNextMidnightCalibration` 自动在次日 `00:00:01` 重新校准；每秒滴答仅递增 `clockRevision` 驱动时钟横幅局部重绘，不触发整棵页面树重建，并在跨零点时自动推进当前日期与周次。
3. **教学周次与单双周计算**：依据后端下发的 `semester.startDate`（自动对齐第一周周一）向后推算任意日期所属教学周次、单双周状态，并结合 `calendarEvents` 判定法定节假日自动停课。

---

## 5. 三维场景引擎与建筑标注规范（`web/scene.js`）

- **首次启动 FPV 运镜**：仅在 `init()` 首次资源就绪时自动触发一次 `startIntro()`（`webglcontextrestored` 恢复时跳过开屏运镜）：
  1. 初始镜头定位于上南下北高空俯视图（`TOP_YAW = Math.PI, TOP_PITCH = 1.495, TOP_DIST = 760`）；
  2. 沿三维三次贝塞尔曲线（含轻微无人机侧倾 `fpvRoll`）俯冲拉平至正对北大门与 `A座教学楼` 的主视角（`HERO_YAW = 2.7624, HERO_PITCH = 0.29, HERO_DIST = 215`）；
  3. 任意鼠标/触摸打断立即启动 260ms 平滑落位插值接管镜头，避免突兀跳变；侧边栏不提供重复触发按钮。
- **纯净建筑渲染、氛围增强与标注（`v=18`）**：
  - 建筑本体保持原生材质与光影（严禁对楼体做红黄绿染色）；`C5` 仅调整天空/太阳/环境光照、雾效（不做夜间窗格亮灯），并在 `#fx` 叠加雨/雪/雾气象粒子。
  - `C6` 在 `#overlay` 投射警戒封控圈、避险疏散通道与集结点标识。
  - 地图标注与点击拾取统一仅针对建筑物（`A座教学楼`、`B座教学楼`、`C座教学楼`、`一公寓`～`五公寓`、`艺体中心`、`学生食堂`、`小食堂`），不标注或误选桥梁与露天运动场地；采用 DOM 复用池、95 个 OBB 射线遮挡消隐、近到远深度排序防重叠与 `postMessage` 同源校验。
- **Web 端 iframe 工厂（`scene/browser.dart`）**：`campus-scene` 视图工厂全局只注册一次。`HtmlElementView.creationParams` 会经 `flutter/platform_views` 通道编码，iframe 这类 JS 对象编不过去，视图创建失败后场景整块空白。每个场景实例分配一个整数编号，工厂按编号取回对应 iframe；组件销毁时从对照表里删掉该编号。

---

## 6. 本地开发、签名与分支同步命令

```bash
cd frontend

# 1. 安装依赖
flutter pub get

# 2. 静态代码分析（须保持 0 warnings / 0 errors）与测试
flutter analyze
flutter test

# 3. 构建 Web 生产产物（后端将自动托管 frontend/build/web）
flutter build web --no-web-resources-cdn

# 4. 可选：构建原生移动包（需配置对应平台 SDK）
# iOS 需要 Xcode 26+（UIGlassEffect 依赖 iOS 26 SDK；工程 objectVersion = 54），在 iosbranch 的 ios/Flutter/ 里复制 LocalSigning.xcconfig.example 为 LocalSigning.xcconfig 配置个人 Team ID（示例默认 dev Bundle ID，已 gitignore）
# 环境核对：App 启动时比对 dart-define 的 CAMPUS_ENV / --flavor 与原生壳环境（Android flavor 资源 campus_env、iOS Info.plist CampusEnv），不一致直接报错
# Android 明文：dev flavor 允许局域网 HTTP 联调；staging/prod 只允许本机 127.0.0.1 场景资源服务，后端必须 HTTPS
# Android 签名：prod release 必须有 android/key.properties；staging 本地验证可设 CAMPUS_ALLOW_DEBUG_SIGNING=1 用 debug 签名
# 场景页 scene.html 带 CSP（只允许同源脚本与资源），新增外部资源前需同步放行
# 原生壳归 androidbranch / iosbranch 所有，main 上的 frontend/android、frontend/ios 只是早期副本：
# 改原生代码、验证原生构建都在分支 worktree 里做（Android 必须带 --flavor，CAMPUS_ENV 须与 flavor 一致，否则启动即报错）：
#   androidbranch：flutter build apk --debug --flavor dev
#   iosbranch：    ./build_ios.sh dev debug
# 出包同样用分支上的脚本，它会读取 config/<env>.json（--dart-define-from-file）并检查占位地址与签名：
#   androidbranch：CAMPUS_API=https://your-domain ./build_android.sh <dev|staging|prod> <debug|profile|release|appbundle>
#   iosbranch：    CAMPUS_API=https://your-domain ./build_ios.sh <dev|staging|prod> <simulator|debug|release|ipa>
# 真机联调（iosbranch）：flutter run -d <设备ID> --dart-define-from-file=config/dev.json
# 三维场景页面加载失败或原生 WebView 进程反复崩溃（Android 渲染进程最多重建 3 次并退避，iOS 内容进程连续终止 3 次）会通过 onLoadError 通知 Dart 显示重试
# 版本与构建号：pubspec.yaml 的 version（1.2.5+125）；发布流水线的构建号 = 提交数 × 100000 + 运行序号；Flutter / .NET 版本统一在 .github/tool-versions.env
# 重新生成三维资产：python3 scripts/build_scene.py（会校验 GLB 结构与材质约定，整目录原子替换 scene-assets）；应用图标：python3 scripts/make_app_icon.py
# prod release 没有 android/key.properties 时，任何 Gradle 任务（assemble / build / assembleProd / bundleRelease）都会在 preProdReleaseBuild 被拦截
# macOS 桌面端说明：仓库当前未生成 frontend/macos/ 平台工程，桌面模式默认运行二维交互式校园平面沙盘；
# 若需打包 macOS 原生应用并接入原生 WKWebView，请在本地 macOS 环境先执行 flutter create --platforms=macos .
```

> 约定：
> 0. 提交前在 `frontend/` 跑 `flutter analyze` 和 `flutter test`；CI（`.github/workflows/ci.yml`）会再跑一遍，并跑后端测试与 Web 构建。
> 1. 修改 `frontend/web/scene.js` 后，需同步递增 `frontend/web/scene.html`、`frontend/web/scene.js`、`frontend/lib/scene/browser.dart` 与 `frontend/lib/scene/native.dart` 中的 `v=18` 版本号并重新执行 `flutter build web`，避免缓存旧脚本。
> 2. 同步代码至 `android` / `ios` 独立构建分支时，**严禁 `git merge`**，请使用仓库根目录的 `./scripts/sync_branches.sh all`（默认 dry-run）预检，再 `./scripts/sync_branches.sh --apply all` 写入 worktree，分别 analyze / 构建后各自提交。
