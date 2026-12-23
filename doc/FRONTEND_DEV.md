# 校园图景（CampusGuidenceManagementPlatform）前端开发文档

> 适用范围：Flutter Web / macOS / iOS / Android 多端前端与 WebGL 2 三维校园渲染引擎  
> 技术栈：Flutter（Dart SDK `^3.13.0`）+ `material_ui` + `http` + `pointer_interceptor` + 自研 WebGL 2 场景引擎（`scene.js`）

---

## 1. 目录结构与核心模块

```text
frontend/
├── pubspec.yaml                  # 依赖声明、字体（Campus Sans）及三维资产打包配置
├── lib/
│   ├── main.dart                 # 应用入口、Theme/Apple HIG 色板、主状态 _Campus、HUD 浮层、全局搜索、通知中心、建筑目录
│   ├── design.dart               # Apple HIG Liquid Glass 设计系统（HigTokens、CampusPalette、Glass、GlassButton、GlassSelectField、GlassSegmentedControl、GlassDialog、GlassSkeletonView、GlassEmptyState）
│   ├── resources.dart            # part of main.dart：课表页、教室资源目录、智能找房切换、预约/候补/周期预约、报修工单、校园公告、用户与班级管理、图形验证码登录弹窗
│   ├── workbench.dart            # part of main.dart：NTP 标准时钟横幅、学期与校历管理弹窗、7天×5节周课表网格、空教室智能找房与实时空闲榜、管理员全权工作台、CSV/JSON 批量注册与按周次导课分发
│   ├── time_sync.dart            # 前端独立标准授时服务（CampusTimeSync：启动校准、15s 刷新、每日 00:00 自动校准、教学周次与单双周推算）
│   ├── time_sync_native.dart     # 原生端独立 RFC 5905 UDP 123 NTPv4 客户端（失败自动回退 /api/time RTT 校准）
│   ├── time_sync_web.dart        # Web 端独立 Cristian RTT 半程延迟补偿授时器（对接 /api/time）
│   ├── navigation.dart           # 4m 精度校园道路/桥梁网格 RLE 解码 + 路径缓存 + A* 寻路与视线平滑（CampusNavigator）
│   ├── api.dart                  # 统一 API 客户端（条件导入 Web Cookie / Native 持久化 Cookie 存储）
│   ├── api_web.dart              # Web 端 BrowserClient（withCredentials）与深色偏好 localStorage 持久化
│   ├── api_native.dart           # 原生端 Cookie 持久化存储（应用数据目录，不再使用易失 temp 目录）
│   ├── build_config.dart         # 编译期配置（应用名称、默认后端地址）
│   └── scene/
│       ├── scene.dart            # 条件导出三维场景组件
│       ├── web.dart              # Web 端 HtmlElementView iframe 桥接（postMessage 双向通信）
│       └── native.dart           # 原生端本地 127.0.0.1 HTTP 资产服务 + WebView 桥接（仅允许本地回环）
└── web/
    ├── index.html                # Web 入口（仅清理自身旧版本缓存）
    ├── scene.html                # WebGL 2 三维校园承载页与纯黑白灰磨砂建筑标注样式（scene.js?v=11）
    ├── scene.js                  # WebGL 2 渲染器、95 个 OBB 遮挡消隐、首次启动上南下北→大门主楼 FPV 运镜、建筑深度排序标注、步行路线叠加
    └── scene-assets/             # scene.json / campus.bin.gz / materials.jpg / skybox.jpg / campus.webp
```

---

## 2. Apple HIG 液态磨砂玻璃设计规范（`design.dart`）

全端 UI 严格遵循 Apple Human Interface Guidelines（Materials / Liquid Glass）：
- **色板策略（`CampusPalette`）**：主体采用克制的单色体系（浅色 `#F5F5F7` / `#141416` / `#86868B`，深色 `#111114` / `#F5F5F7` / `#8E8E93`），仅在教室/业务状态胶囊中使用语义色（空闲绿 `#059669` / `#34D399`、上课或占用红 `#DC2626` / `#F87171`、维护或告警琥珀 `#D97706` / `#FBBF24`）。
- **核心组件**：
  - `Glass`：三段微光渐变 + 高斯模糊 + 高光细描边 + 柔影。
  - `GlassCircleButton`：46×46 圆形磨砂浮钮（用于竖屏左上角搜索与全端右上角带未读角标的通知铃铛）。
  - `GlassSelectField`：自绘磨砂弹出菜单，替代原生 `DropdownButton`（彻底避免 Web iframe 吞点击与色板违和）。
  - `GlassSegmentedControl<T>`：Apple 胶囊分段切换器。
  - `showGlassModal` + `GlassDialog`：统一缩放+淡入回弹磨砂弹窗（全局通知中心、表单、详情、确认框统一使用）。
  - `GlassSkeletonView` / `GlassEmptyState`：统一加载骨架屏与带行动按钮的引导式空状态。

---

## 3. 自适应布局与核心交互

| 维度 | 横屏模式（`width >= 820`） | 竖屏模式（窄屏 / 移动端） |
| :--- | :--- | :--- |
| **全局搜索** | 置顶于左侧展开导航栏最上方（收起时为顶部搜索图标），支持 `⌘K` / `Ctrl+K` 快捷键 | 左上角 46×46 磨砂圆钮，点按以弹簧动画横向弹开为长条磨砂搜索框 |
| **通知中心** | 固定右上角磨砂铃铛（带未读红点角标），点按打开 `showGlassModal` | 同横屏，固定右上角磨砂铃铛，点击同特效弹窗打开 |
| **主导航** | 左侧磨砂玻璃列表（支持折叠为 68px 紧凑图标栏）；管理员置顶「管理工作台」 | 底部 4 入口磨砂胶囊（`课表 / 导航 / 预约 / 更多`）；其余模块、账户与深浅色主题收纳进「更多」二级磨砂菜单 |
| **系统返回** | `Esc` 关闭搜索 | `PopScope` 按「收起搜索 → 关二级菜单/浮窗 → 返回 3D 场景 → 退出」顺序响应 |
| **3D 互操作** | 所有浮层与弹窗均包裹 `PointerInterceptor` 防止穿透至 WebGL iframe；动画/悬停期间自动暂停场景重绘省电 | 底部悬浮窗叠加 `SafeArea` 与 `maxHeight` 滚动约束 |

---

## 4. 前端独立标准时间校准（`time_sync*.dart`）

前端不依赖用户设备本地不准确时钟，独立维护标准时间基准（UTC+8）：
1. **启动校准**：应用初始化时立即调用 `timeSync.start(...)`：
   - 原生端（`time_sync_native.dart`）直接发起 RFC 5905 UDP 123 NTPv4 握手（`ntp.ntsc.ac.cn`、`ntp.aliyun.com`、`ntp.tencent.com`、`time.apple.com`、`pool.ntp.org`），若校园网封锁 UDP 123 则回退至 `/api/time` 半程 RTT 校准。
   - Web 端（`time_sync_web.dart`）通过无缓存请求 `/api/time` 执行 Cristian 半程 RTT 延迟补偿。
2. **每日零点自动校准**：内部 `_scheduleNextMidnightCalibration` 自动计算距次日 `00:00:01` 的精确时长并定时重新校准。
3. **教学周次与单双周计算**：依据后端下发的 `semester.startDate`（自动对齐第一周周一）向后推算任意日期所属教学周次、单双周状态，并结合 `calendarEvents` 判定法定节假日自动停课。

---

## 5. 三维场景引擎与建筑标注规范（`web/scene.js`）

- **首次启动 FPV 运镜**：仅在 `init()` 资源就绪时自动触发一次 `startIntro()`：
  1. 初始镜头定位于上南下北高空俯视图（`TOP_YAW = Math.PI, TOP_PITCH = 1.495, TOP_DIST = 760`）；
  2. 沿三维三次贝塞尔曲线（含轻微无人机侧倾 `fpvRoll`）丝滑俯冲拉平至正对北大门与 `A座教学楼` 的主视角（`HERO_YAW = 2.7624, HERO_PITCH = 0.29, HERO_DIST = 215`）；
  3. 任意鼠标/触摸操作立即平滑接管镜头，不再在侧边栏提供重复触发按钮。
- **纯净建筑渲染与标注**：
  - 建筑本体保持原生材质与光影（已移除楼体红黄绿染色与热力覆盖层）。
  - 地图标注仅针对建筑物（`A座教学楼`、`B座教学楼`、`C座教学楼`、`一公寓`～`五公寓`、`艺体中心`、`学生食堂`、`小食堂`），不标注桥梁或露天运动场地；采用 DOM 复用池、95 个 OBB 射线遮挡消隐与近到远深度排序防重叠。

---

## 6. 本地开发与构建命令

```bash
cd frontend

# 1. 安装依赖
flutter pub get

# 2. 静态代码分析（须保持 0 warnings / 0 errors）
flutter analyze

# 3. 构建 Web 生产产物（后端将自动托管 frontend/build/web）
flutter build web --no-web-resources-cdn

# 4. 可选：构建原生桌面 / 移动包（需配置对应平台 SDK）
# flutter build macos
# flutter build apk
```

> 约定：修改 `frontend/web/scene.js` 后，需同步递增 `frontend/web/scene.html` 中的 `scene.js?v=XX` 与 `scene.js` 中的 `ASSET_VER` 并重新执行 `flutter build web`，避免浏览器缓存旧脚本。
