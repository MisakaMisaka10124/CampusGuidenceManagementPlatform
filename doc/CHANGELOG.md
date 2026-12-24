# 更新日志（CHANGELOG）

本项目按批次推进，以下记录已实施的里程碑更新。

---

## [v1.1.2 / 登录验证码修复] 2026-12-24
- 修复挂 CDN（Cloudflare）后一直提示验证码错误：验证码不再要求取码与提交时 IP 一致，有 `campus.cid` Cookie 时只按 Cookie 绑定，没有 Cookie 时才退回比对 IP；每个客户端未使用验证码的上限也改按 Cookie 统计，同一出口 IP 下多人同时打开登录页不再互相挤掉。
- 新增后端测试 `CaptchaBankTests`：换 IP 仍可通过、共用 IP 不互相挤掉、换 Cookie 被拒、无 Cookie 时仍比对 IP。
- 部署提示：CDN 后面需让 nginx 把真实访客 IP 传给后端（`CF-Connecting-IP`），并设置 `CAMPUS_TRUST_PROXY=true`，否则按 IP 的登录 / 验证码 / 注册限流对所有访客形同虚设。

## [Stage 15 / 手机实测问题修复与教学楼数据] 2026-12-24
- 小屏布局：窄屏时分区标题单独一行、按钮换到下一行；空教室行的状态标签移到标题下方，长门牌（如「101-103」）自动缩放，不再被压成竖排。
- 次要按钮的高光描边改为包住整个按钮，修复 iOS 上文字外面出现小框。
- 课表页：表格课表放在最上面，同步状态、时间学期卡片和导出 / 排课冲突 / 批量导入等按钮移到页面底部；「更多」菜单和管理工作台第一项为课表。
- 打开「更多」、问答、天气或个人资料面板时，隐藏左上角搜索和右上角通知铃，不再压在面板上。
- 返回改为逐层：二级页之间维护页面历史，返回按钮、左缘右滑和系统返回都回到上一页；用户管理里取消编辑回到用户列表。
- 天气：坐标优先取运营规则里管理员设置的值（Meta `ops.weatherLat/Lon/City`），其次环境变量，默认哈尔滨（45.757, 126.642）；天气面板显示城市名。
- 预约：新增 `POST /api/admin/booking/batch`，审核页可勾选后批量通过或拒绝，逐条套用单条审批的校验并返回每条结果；已结束的预约不能再取消（后端拒绝，前端隐藏按钮），整组取消只取消未结束的。
- 用户管理加搜索（姓名、账号、学号工号、手机号、班级）和角色筛选。
- 通知分「当前 / 历史」：`/api/state` 的通知带 `expired` 字段，预约已结束、审批人视角下已被处理或对应记录已不存在的预约通知转入历史，不计入未读。
- 预约范围：只有教学楼里的教室、研讨室、自习室可以预约（`POST /api/book` 与候补都校验）；教学用房（排课、利用率、考试周规则）统一为教室 / 多媒体教室 / 研讨室 / 自习室；宿舍、场地、艺体中心不再出现预约入口，非管理员的建筑卡片只对教学楼显示「查看教室」和占用。
- 措辞：功能名只写功能本身（管理工作台、教务与运维、问答助手、排课冲突、统计报表、操作日志、数据备份、接口密钥与单点登录、运营规则与大模型、全校课表、找空教室、用户管理、天气等），去掉按钮里的英文和括号说明，删掉空教室推荐的说明小字和问答结果的模式 / 耗时标签，同步条改为「已同步 · 更新于 …」。
- 教学楼数据：新增 `backend/CampusRooms.cs`，按实际门牌录入 A 座（10 层）、B 座（7 层）、C 座（7 层）每一间房，相邻奇数门或偶数门合为一间（如「101-103」，id 取第一个门牌）。后端启动时一次性迁移（Meta `migration.teachingRoomsV2`）：先自动快照（SQLite），并把将被删除的旧房间、课程、预约、候补、报修另存为 `snapshots/rooms-v2-removed-*.json`；然后替换三座楼的房间、更新层数，在新教室上重新生成演示课表（班级、教师同一时段不重复，并避开艺体中心原有课程）。新数据库初始化直接使用同一张表。
- 新增后端测试：天气坐标优先级、批量审批、取消已结束预约、通知归档、预约范围、房间表与迁移（只执行一次、课程不指向不存在的教室、无班级 / 教师撞课）。
- 以上均只做代码级验证（analyze / 单测 / 构建 / 本机启动迁移），未做真机验证。

## [Stage 14 / 收尾：阶段 3 余项] 2026-12-24
- F-78：建筑入口与应急集结点改为数据驱动。后端存于 Meta `map.navigation`（JSON，坐标须在步行网格内，否则整份回退内置默认值），经 `/api/state.navigation` 下发；保存疏散预案时校验集结点存在。前端 `CampusNavigator.applyNavigationData` 校验后替换，数据变化即清空路线缓存并重算进行中的推演，当前集结点不在新列表时回退第一个。
- 写接口 `send()`：只有 logout / register / password 按约定返回空 200，其余写接口返回空体视为「结果未知」报错，不再当成功。
- 疏散预案保存加忙标志：提交期间按钮禁用，改了名称也不会再发第二份。
- 利用率公式统一：AI 洞察的教学楼利用率改用与分析报表/CSV 相同的 `TeachingUtilization`（只按教学教室周课时，预约不计入）。
- 新增测试：后端导航数据解析、利用率公式；前端导航数据替换。
- X-10 LLM 查库：新增只读「校园命令行」（`backend/CampusCli.cs`），大模型输出 `$ 命令` 行，后端按白名单解析（出现 `| ; & $ > <`、反引号等任何非白名单字符、未知命令或参数一律拒绝），只在按调用者权限裁剪的只读快照上执行，每条输出截断 1500 字；每轮最多 3 条、最多 3 轮、总时长 12 秒。OpenAI 兼容与 Gemini 两种接口共用同一协议。成功时 `mode = llm-cli`，执行的命令进入 `citations` 与审计；失败先退回原「规则结论 + 润色」，再退回规则引擎。新增 16 个测试（注入拒绝、权限裁剪、截断、多轮与降级，用假模型不联网）。工作台 AI 卡片显示「模式：大模型经只读命令查询」。
- iOS 玻璃合并容器：新增 `GlassGroup`，组内的玻璃块与圆形按钮共用一个原生容器（iOS 26 `UIGlassContainerEffect`，低版本模糊材质），形状在绘制时上报位置；右上角「导航胶囊 + 通知铃」合并为一组。铃铛改为原生 glass `UIButton`（SF Symbol `bell` / `bell.badge`），只在按钮区域接收触摸，点击经 MethodChannel 回 Dart；角标与无障碍语义仍由 Flutter 提供；开启「降低透明度」时改为实色。撤回阶段 4 主按钮逐个 PlatformView 的着色玻璃，恢复实色主按钮。Web / Android 不受影响。
- 按压反馈：玻璃按钮触摸按下时给一次系统轻触感（`HapticFeedback.selectionClick`，iOS / Android；鼠标与 Web 无）；禁用的按钮不再按压收缩。
- 复查修复（Bugbot + 人工）：模型输出只有引号的命令（如 `$ ""`）不再导致 AI 查询 500，命令执行中的意外异常统一转成 `error:`；`rooms free --building` 改为真正只列该楼教室（原来只按距离排序）；`map.navigation` 里出现 null 集结点时整份回退默认值，不再让 `/api/state` 报错；iOS 26 以下玻璃组面板在应用内切换深浅色时同步更换模糊材质。分支 README 与构建脚本对齐（prod 仅 arm64、无正式签名时的拒绝规则）。新增 5 个后端测试。
- Android（androidbranch）：新增 Android 12+ 系统启动页样式（`values-v31` / `values-night-v31`），浅色白底、深色黑底，中间为自适应图标前景配品牌绿圆底，与桌面图标一致。

## [Stage 13 / 任务单阶段 6：移动端适配与二级页返回] 2026-12-24
- 二级页新增「从屏幕左缘向右滑」返回（`EdgeSwipeBack`，仅触摸、起点在左缘 24px 内、水平为主；用 Listener 旁观，不影响列表滚动与按钮点击）。Android 的系统返回 / 预测性返回早已由 `PopScope` + `enableOnBackInvokedCallback` 接入，本次未改。新增 4 个组件测试。
- 移动端适配（Dart，三端共用）：系统字体放大封顶 1.3 倍（下限 0.85），避免固定高度的卡片溢出；状态栏/导航栏透明（Android 15+ 强制边到边），图标明暗跟随应用深浅色。
- iOS：UI 玻璃由 `UIGlassEffect` 原生渲染（阶段 4 已带 tint/interactive 参数）；`Info.plist` 未设置 `UIDesignRequiresCompatibility`，所以在 iOS 26 下系统控件（键盘、系统弹窗等）自动采用 Liquid Glass。没有新增独立的原生 UIKit 控件：现有 Flutter 控件整体换成原生控件会改变全部交互与布局，不在「只修现有功能」范围内。
- Android：`targetSdk 36`、预测性返回、自适应/主题图标、仅 arm64 的 prod 包均已就绪；没有新增原生改动。
- 以上均只做代码级验证（analyze / 单测 / 构建），未做真机验证。

## [Stage 12 / 任务单阶段 5：分支同步与原生壳归属] 2026-12-24
- 最后一次把 main 的原生壳（阶段 1–4 的签名/flavor/64 位/图标/玻璃修复）连同共享 Dart 一并同步到 `androidbranch` / `iosbranch`，逐文件哈希比对一致，两分支 `flutter analyze` 0 问题、Android dev debug 与 iOS no-codesign debug 构建通过。
- `sync_branches.sh` / `verify_branch_sync.sh` 不再读取、覆盖、清理原生壳；此后原生改动直接在各自分支上做，共享 Dart 仍在 main 改后同步。

## [Stage 11 / 任务单阶段 4：液态玻璃与应用图标] 2026-12-24

### 玻璃（Web / Android / iOS 共用 `design.dart`）
- 非原生路径（Web、Android）：玻璃底色不透明度回到半透明区间；用「左上亮、右下暗」的高光渐变描边取代整圈同色描边；卡片 `panel()` 顶部加一层高光渐变，与玻璃同一套语言。
- 按钮：`GlassButton` / `GlassCircleButton` 加按压收缩回弹（所有平台一致）；次要按钮使用玻璃高光描边。
- iOS：`Glass` / `AppleNativeGlassLayer` 新增 `interactive`、`tint` 参数并传给原生 `UIGlassEffect`（iOS 26 以下仍是 `UIBlurEffect` 回退）；主按钮在 iOS 上使用着色原生玻璃。该原生层不接收触摸（交给 Flutter 手势），所以系统自带的按压形变由 Dart 侧 `_PressScale` 提供，`isInteractive` 仅作保留。
- 内容页底色终值透明度 0.90 → 0.76，三维场景可隐约透出；正文都在自带底色的卡片内，对比度不依赖该层。
- 如实说明的限制：Web 的 iframe / 移动端 WebView 里的三维场景无法被 Flutter 的 `BackdropFilter` 采样，压在场景上的玻璃只有半透明 + 高光近似，没有真实背景模糊；多个独立 PlatformView 之间也无法像系统 `UIGlassContainerEffect` 那样融合（F-92 的「每卡片一个 PlatformView」开销未合并）。

### 应用图标
- 三个平台图标统一为与 `web/favicon.svg` 同源的「叠层」图形（`scripts/make_app_icon.py` 生成）。
- iOS 26：新增分层图标 `Runner/AppIcon.icon`（渐变背景 + 前景层，系统渲染 Liquid Glass 高光）；iOS 15–25 保留 `AppIcon.appiconset` 平面 PNG 回退（构建产物里两者都在）。
- Android：自适应图标（`mipmap-anydpi-v26`，含 Android 13 主题图标 monochrome 层）+ 24/25 旧版 PNG；TODO 中「Android 自适应图标」已勾选。

## [Stage 10 / 任务单阶段 3：现有功能补全与假成功链] 2026-12-24

### 后端（AI 规则引擎，F-68/F-69）
- 教师：账号 id 只取最长命中（`t1` 不再误中 `t12`）；「老师」前按复姓（欧阳老师）再单姓匹配；同姓多人继续反问列出候选。
- 查教室当天排课时，没课没预约不再一律说「全天空闲」：已过去的日期、考试周、假期、处理中的维修都会如实写明。
- 找空教室无结果且时段本身不可用（考试周/已过去）时，直接给出原因，不再建议「放宽座位数」。
- 排课冲突检测：调用方明确给出的结束周落入考试周时报「考试周」冲突；前端提示改为教室/教师/班级/设备/预约/维护均无冲突。
- F-35/F-39：分析报表与 CSV 的教学周利用率统一为一个公式（`TeachingUtilizationPct`）：分子分母都只含教学教室，单/双周课按半周计，周末课不计入。
- 新增 7 个单测（同姓反问、复姓、id 前缀、同名教室反问、假期/维修不称空闲、考试周冲突）。

### 前端
- F-25~F-38：搜索跳转教室、「重置筛选」与「放宽找房条件」都回到当前时段；找房列表点开房间时用与列表一致的时段；教学楼利用率只统计教学教室。
- F-78：建筑数据变化时清空疏散通道缓存并重算进行中的推演；天气请求加序号，慢响应不覆盖新数据。
- F-21/F-22/F-57/F-74/F-76：待吊销登出失败不再挡住数据刷新；备份、归档、API 密钥弹窗的加载加序号，旧响应不覆盖新数据。
- F-63：scene.js 自身为 opaque origin 时不再接收任何消息；场景资源版本升至 `v=17`。

### 文档、脚本与 CI
- F-40：README/CHANGELOG/TODO 去掉与代码不符的表述（周期预约上限是 8 周；不再写 macOS 会话持久化；表结构一致性不再写「100%」；构建回归不再标为已自动验证）。
- F-80：`scripts/build_scene.py` 增加模型存在与 GLB 文件头校验，先写临时目录、成功后才替换正式资源，并提醒同步升级 `v=N`。
- F-84：新增 `.github/workflows/ci.yml`（main 推送与 PR：analyze、flutter test、Web 构建；后端 SQLite/MySQL `-warnaserror` 构建与 dotnet test；actions 钉 SHA）。

### 未做（如实说明）
- F-78 的「建筑对 / 集结点 / 入口读数据源」：集结点与入口目前只在 `navigation.dart` 里，可步行网格是内置栅格数据；要数据驱动需要新增后端字段与数据格式，属于新功能，保持现状并在此说明。
- F-77 与 F-21/F-22/F-57/F-74/F-76 其余项复核后代码已满足，无需改动。

---

## [Stage 9 / 任务单阶段 2：安全与数据残余] 2026-12-24

### 后端
- **F-1/F-64**：「已校准」只在最近一次校准成功时为真（`CampusClock.IsCalibrated`），`/api/time` 与 `/api/state.timeCalibration` 都带 `calibrated`；前端在后端自身未校准时不再把它的时间标成已校准授时。
- **F-10/F-59 / F-60**：候补失效、暂缓递补通知这类不计入递补数的变更也会让后台清扫落库并升版本；管理员停用账号时，其未来的预约与候补自动取消并触发递补。
- **F-13/F-55**：学期归档若改了起止/总周数/考试周，会复检现有预约、通知相关人并重新递补；清空日历时同时置位「日历已初始化」，重启不再补回默认日历。
- **F-14**：删除账号时清空其名下疏散预案的创建人（防止同名新账号继承权限），并拒绝删除仍有「处理中」报修的账号。
- **F-17/F-18**：匿名与非管理员的 `/api/state.opsConfig` 只含预约与公告规则；限流阈值、LLM 是否配置、数据库类型仅管理员可见。
- **F-52/F-54**：SQLite 同步时，仅大小写不同、但在新数据里仍存在的主键行不再被当作陈旧变体删除。
- **F-66**：智能问答空/超长问题先于读库拒绝，登录用户也有按账号的硬上限；房间推荐按 IP 与账号限流并限制字段长度；登录用户的问答审计每分钟最多 30 条（被安全策略拦截的始终记录）。
- **F-67**：旧「白桥」清理与旧建筑名改标准名都只在首次迁移时执行一次（`migration.*` 标志），之后管理员的修改不会在重启时被还原。
- **F-72/F-73**：快照回滚保留当前的开放同步密钥，已吊销/停用的旧密钥不会随回滚复活（SSO 占位不在范围内）。
- **F-79/F-81**：批量注册的初始密码不得以 `= + - @` 开头，自动生成的口令首字符也避开这些字符（导出 CSV 在 Excel 中不会被当作公式）。

### 前端 / 脚本 / 配置
- **F-83/F-86**：考试周起始周次允许取「总周数+1」（表示无考试周），不再被钳回最后一周。
- **A1**：离线登出时（请求没到服务端）先保留旧 Cookie 待联网吊销，再清本地会话。
- **A2**：账号切换/登出后，仍在飞行中的「初始密码 CSV」与批量导入结果不再写入新使用者的缓存与剪贴板（`_authEpoch`）。
- **A3/A6**：会话删除失败时重试并写入空值墓碑；启动时丢弃没有来源绑定的旧版 Cookie（需重新登录一次）。
- 发布包若原生端读取构建环境失败则拒绝启动。
- **F-48/F-50/F-83/F-102**：`sync_branches.sh` 先 `git fetch`，要求 main 与 origin/main 一致、目标分支不落后于远端、worktree HEAD 与分支一致；原生目录按整棵子树清理孤立文件；`--apply` 后自动调用 `verify_branch_sync.sh`（它也会把分支多出的同平台文件算作不一致）。
- Android：dart-defines 中的 `CAMPUS_ENV` 与 flavor 不一致时在 Gradle 阶段拦截；`gradlew`、`gradlew.bat`、`gradle-wrapper.jar` 入库；根 `.gitignore` 补充 `*.jks`、`*.keystore`、`**/key.properties`。
- `.env.example` 补充 `CAMPUS_WEB_ROOT`。

### 发布包 ABI（紧急修复）
- v1.0.0 的 Android 正式 APK 用 `--split-per-abi` 拆成 arm64-v8a / armeabi-v7a（32 位）/ x86_64 三个文件，容易下错 32 位包。现在 prod 的 APK 与 AAB 只出 64 位 arm64-v8a，文件名不带 ABI；`build_android.sh` 传 `--target-platform android-arm64`，prod 变体打包时排除插件残留的 32 位/x86 库（`libdartjni.so`），避免 32 位设备装上后缺 `libflutter.so` 崩溃。dev/staging 不受影响。已发布的 v1.0.0 需要重新发布才能替换。

---

## [Stage 8 / 任务单阶段 1：未修项清零] 2026-12-24

### 后端
- **F-94**：天气接口的 `HttpClient` 改用 `SocketsHttpHandler`，建连时校验解析出的地址不是内网或本机（`ConnectPublicOnlyAsync`），并且不跟随重定向。
- **F-96**：`/api/state` 的 `classSizes` 只有管理员与 `analytics:read` 能看全校；只有 `evac:run` 的教师只拿本人授课班级的人数，其余教室由前端按容量估算。
- **F-100**：DataProtection 固定应用名 `CampusAtlas`，不再随启动目录变化；会话密钥文件损坏时启动直接报错并指出文件，不再静默跳过；启动时清理写入中断留下的 `key-*.tmp`。过期密钥不删除（已保存的 LLM Key 密文可能仍需它解密）。**升级影响**：应用名变化后，旧登录会话需要重新登录，管理端已保存的 LLM Key 需要重新填写一次。
- **F-104**：单文件包的 Web 根目录与数据目录不再依赖启动目录：`CAMPUS_WEB_ROOT` / `CAMPUS_DATA` 优先，否则以可执行文件所在目录为准；`dotnet run` 开发方式保持原样。启动时打印实际路径。后端不会读取 `.env`，运行说明已如实写明。
- **F-109（后端）**：编辑公告时只有投放范围或目标变化才按教师授课班级重新校验，只改正文、置顶或时间不再被拦。

### 前端与原生
- **F-95**：旧版不分账号的预约模板数组迁移到第一个登录账号名下，不丢数据；删空模板后不再自动补回默认模板。
- **F-97**：原生会话按请求发出顺序合并 Set-Cookie，后发请求先返回时，先发请求的旧会话不会覆盖新会话；签发方判定改在响应返回后进行。
- **F-109**：教师编辑旧公告时保持原投放范围；原目标班级不在授课列表里时保留为选项并选中。
- **F-110**：通知铃铛、搜索按钮与搜索条在 iOS 上改走原生玻璃。
- **F-112**：`Glass` 的 alpha 作为 iOS 原生玻璃着色层透明度生效；sigma 无法传给 `UIGlassEffect`，debug 下明确提示。
- **F-98（iOS）**：Dart 通过 `loadUrl` 加载新端口的场景页时重新钉定端口；WebContent 进程被杀且页面地址为空时按上次地址重载，每次加载最多自动重试 3 次。
- **F-99**：Android 场景桥改用 `WebMessageListener`，只接受场景页主框架、钉定端口来源的消息（旧版 WebView 回退到原接口，依赖 CSP `frame-src 'none'`）；Android 与 iOS 的 `sendConfig` 在页面未就绪时返回错误，不再假报成功。
- **F-113（iOS）**：原生玻璃在「降低透明度」时改为不透明实底，「减弱动态效果」时切换不做动画，并监听两项设置的变化。深浅色以应用内明暗设置为准。
- **F-93**：Android 签名闸门改为按任务图中实际要打包的 variant 判定，`assemble`、`build`、`assembleProd`、`bundleRelease`、缩写任务名构建 prod/staging release 时都会在执行前被拦截。
- **二级页返回按钮**：改为左上角无边框的「‹ 返回」。

### 流水线与文档
- **F-103**：新增 `scripts/verify_branch_sync.sh`，Android 构建在注入签名前校验提交属于 `androidbranch` 且与发布用的 main 提交逐文件哈希一致。
- **F-105 / F-106**：prod tag 为 `vX.Y.Z`、staging tag 为 `vX.Y.Z-beta.N`；并发组改为全仓库唯一；Web 构建注入 `CAMPUS_ENV`；staging 产物文件名带 `-staging`。
- **F-107**：新增冒烟 job，在无关目录启动 Linux SQLite 单文件包并检查首页与 `/api/time`；文案改为「无需安装 .NET」，写明 Linux 需要 `libsqlite3`。
- **F-108**：所有 action 钉到 commit SHA；prod 的 Android 构建与 Release 绑定 `production` 环境。
- **F-101**：`FRONTEND_DEV.md` 的构建示例改为带 flavor 的实际可用命令，并指向分支构建脚本。
- 新增测试：`tests/Campus.Tests`（xUnit）与 `frontend/test`（flutter_test）。

## [Stage 7.1 / 界面反馈修正] 2026-12-24

- **锚定小窗**：天气、智能问答、疏散从左侧栏（竖屏底栏「问答」与「更多」）点开时，改为像校园导航一样从入口旁弹出的磨砂小窗，不再居中弹窗；这些小窗与导航、个人信息、「更多」浮层互斥，打开一个会自动关闭其他的。再次点同一入口、按 Esc 或系统返回键会收起。工作台里的同名按钮仍用居中弹窗。
- **疏散入口**：首页右下角疏散按钮移入左侧栏和竖屏「更多」（仍需 `evac:run` 权限，推演进行中显示「疏散中」并高亮）。
- **天气小窗**：时段与气象选项改用分段控件，修复文字下移被裁切。
- **通知**：公告类通知点开进入公告页；初始化欢迎通知的跳转目标改为公告页（原为课表）。
- **时钟横幅**：去掉「前端授时」来源与偏移小字，只在授时异常时显示提示。
- **教师公告范围**：教师只能把公告投放到本人授课的班级（后端 `/api/announce` 与 `/update` 校验，前端编辑器只列出授课班级并隐藏投放范围选择）；管理员不受限。
- **密码可见切换**：登录、改密与新建账号的密码框右侧加眼睛按钮，可显示或隐藏密码；登录框去掉注册说明小字。
- **静态资源缓存**：Flutter Web 产物文件名不带哈希，除带 `?v=` 的场景资源外统一改为 `no-cache`（ETag 协商），避免升级后浏览器继续用旧的 `main.dart.js` 或图标字体。

## [Stage 7 / 外部审查报告修复与界面精简] 2026-12-24

### 界面调整（按用户决定）
- **取消人流功能**：删除三维场景道路人流粒子、前端开关与路线推导，场景资源版本升至 `v=16`。
- **修复手动天气几秒后消失**：场景暂停（全屏页、动画或鼠标悬停在界面上）时不再清空气象层，保留当前天气的静止画面，恢复后继续动画。
- **明暗切换与通知收敛**：二级页面标题栏和个人信息浮层不再放明暗切换与通知铃铛；铃铛只在首页右上角显示。横屏明暗切换保留在侧边栏，竖屏保留在「更多」。
- **入口重排**：横屏侧边栏新增「天气」「智能问答」；竖屏底栏「预约」换成「问答」，「预约管理」与「天气」移入「更多」。首页右下角只保留疏散（有 `evac:run` 权限才显示）。
- **文字精简**：去掉界面里的括号说明、解释性小字和数据副标题（CSV 格式说明保留）；问答全名改为「校园智能问答助手」。运行时提示消息与确认对话框正文未改。

### 后端
- **P0**：登录按账号限流并记录失败次数，验证码绑定客户端 Cookie；强制改密闸门覆盖所有 `/api` 方法；开放同步接口加 IP 限流；访客只读快照中教师账号改为别名；快照回滚先复制到临时文件再迁移加载，不改动原快照。
- **P1**：删除公告、修改权限按 RBAC 校验且禁止改自己的权限；仍有课程的教师不能改为其他角色；候补与提醒使用运营配置的天数/小时；补齐取消预约、疏散预案、学期、校历、班级、建筑、教室的审计日志；`IsPrivateAddress` 补齐 NAT64、组播与保留网段（当时只有 LLM 出站调用经过该校验，天气接口未接入，见 Stage 8）。
- **P2**：用户校验只读 Users 表并按请求缓存；授时外呼复用 `HttpClient`；天气缓存与时段分离；批量导入先查重再计算 PBKDF2；问答的维护判断、「下周X」、闰日与调课候选设备要求修正。
- **MySQL**：学工号唯一改为生成列 `CodeKey` + 唯一索引（空值不冲突）；每表 `RowSeq` 保证读取顺序；事务统一 RepeatableRead；Upsert 改用行别名语法（需 MySQL 8.0.19+）；只改大小写的主键改名走 `UPDATE`。
- **学期归档**：不再递进年级（`Grade` 为入学年份），前端移除对应勾选项，接口返回 `gradeNote` 说明。

### 前端与原生
- 原生 Cookie 过期判断解析 `Max-Age` / `Expires`；离线登出在原生端也会保存旧会话，联网后补发 `/api/logout` 吊销服务端会话。
- 弹窗关闭后延迟释放输入控制器；审计日志筛选只采纳最后一次请求；智能问答与推荐的忙碌状态分开；维护结束时间不带时区时按校园时间（UTC+8）理解；原生端备份下载提示「仅支持在 Web 管理端下载」。
- Android：渲染进程崩溃后重建 WebView；签名闸门按任务名判断 dev/staging/prod。
- iOS：Profile 配置改用 Dev 环境；非 dev 构建在打包时去掉局域网明文与 `NSLocalNetworkUsageDescription`；Podfile 打开 `platform :ios, '15.0'`。Runner 代码未直接使用 `UserDefaults`，不额外声明。
- 同步脚本：dry-run 临时目录用 `trap` 清理；受管原生文件所在目录中 main 已删除的文件会在分支中一并删除。

---

## [Stage 6 / 问题清单 2 修复] 2026-12-24 (`F-81 ~ F-92`，「部分修」残余)

### 功能取舍
- **取消夜间窗灯**：按用户决定删除三维场景夜间窗户发光（预设、着色器与 uniform 一并移除），场景资源版本升至 `v=15`。
- **管理员初始化提示**：设置 `CAMPUS_ADMIN_PASSWORD` 首次建库时也打印 admin 提示（只说明使用环境变量密码，不回显明文）；修复 DataProtection 密钥文件缺 `.xml` 后缀导致每次重启都换密钥、登录全部失效。

### 构建与分支
- **F-81**：`BuildConfig.env` 优先取 `--dart-define CAMPUS_ENV`，否则取 `--flavor`（`appFlavor`）；启动时与原生壳上报的环境（Android flavor 资源 / iOS Info.plist `CampusEnv`）核对，不一致直接报错。
- **F-83**：同步脚本按 `git ls-files` 生成原生清单，`lib/web/fonts` 全部带 `--delete` 镜像，写入前校验 worktree 分支，缺文件即失败。
- **F-85 / F-86 / F-88（Android）**：网络安全配置按 flavor 拆分（dev 放开局域网，staging/prod 仅 127.0.0.1）；场景桥钉死首个回环端口与 `/scene.html` 并拒绝子框架导航；prod release 无正式签名拒绝构建，staging 需显式 `CAMPUS_ALLOW_DEBUG_SIGNING=1`。
- **F-86 / F-88 / F-90 / F-92（iOS）**：场景桥钉端口与路径、WebContent 进程被杀后自动重载；`scene.html` 增加 CSP；`ipa` 模式预检 `DEVELOPMENT_TEAM`；隐私清单补 Required Reason API（SystemBootTime 35F9.1、FileTimestamp C617.1）与「其他用户内容」，Info.plist 补 `NSLocalNetworkUsageDescription`；`build_ios.sh` 加并发锁并清理强杀残留；注明需 Xcode 26。
- **F-89 核实**：`path_provider_foundation` 2.6 起为纯 Dart FFI 实现（不产生 Pod），`pod install` 重新生成的 `Podfile.lock` 与仓库一致，不需要改动。

### 后端
- **F-84**：天气外呼逐个尝试全部公网地址，单个地址不可达不再直接失败。
- **F-10**：考试周判定统一为「学期考试周范围 + 校历考试事件」，后端 `ExamOn` 与前端 `isExamWeek` 口径一致。
- **F-52**：旧库缺少种子标记时，只在班级/教师为空时补种子，不再复活管理员删掉的数据。
- **F-55**：可发起疏散演练的用户也下发班级人数，疏散估算不再退回教室容量。
- **F-60**：下载数据库快照写审计日志。
- **F-68**：智能问答中不带上午/下午的「3点」按下午理解；班级名同时匹配多个时反问而不是取第一个。
- **F-36**：批量导入错误报告使用 CSV 物理行号（含注释、表头、空行）；前端生成的报告 CSV 与后端同样做公式注入防护。

### 前端
- **F-82**：周期预约逐周结果显示后端返回的原因。
- **F-87 / F-91**：会话 Cookie 绑定签发 origin，只持久化 `campus.session` / `campus.cid`；登出删除排入写队列，不会被在途写入复活；存储损坏时自愈。
- **F-64 / F-1**：授时失败不再记录「上次校准时间」；后端处于离线回退时钟时不覆盖前端直连 NTP 的结果。
- **F-63**：预约模板按账号分别保存，同一设备多账号互不可见。

---

## [Stage 5 / 全量问题清单修复] 2026-12-24 (`F-49 ~ F-80, X-11, X-12`；`F-6` 历史口令轮换由仓库所有者自行处理)

### 工程与配置
- **恢复可构建**：修复前端分析错误与后端编译错误，`flutter analyze` 0 issues，SQLite / MySQL 两种编译均 0 warning 0 error（MySqlConnector 升级至 2.6.2 消除 NU1902）。
- **API 集中管理**：后端新增 `backend/ApiRoutes.cs`（`NetworkConfig` + `ApiRoutes`），前端新增 `frontend/lib/api_config.dart`（`ApiHost` + `ApiPaths`），全部主机位与接口路径各自只在一处维护；支持 `CAMPUS_URLS`、`CAMPUS_DEV_HOST`。
- **MySQL 首次启动自动建库**：连接串中的库不存在时自动 `CREATE DATABASE IF NOT EXISTS ... utf8mb4`；SQLite 继续自动创建 `campus.db`。
- **仓库卫生**：`backend/appsettings.json` 改为不入库（提供 `appsettings.Example.json`），签名文件与本地 xcconfig 全部 gitignore。
- **三分支同步脚本**：默认 dry-run，`--apply` 才写入；复用已存在的 worktree；修复 bash 3.2 下变量后紧跟全角字符被误判变量名导致脚本中途退出（此前 `all` 模式会跳过 iOS 分支）。

### 后端口径与安全
- 候补递补在待审额度已满时只在时段确实空闲时暂留并去重通知；后台巡检的变更即使不递增版本也会在下次写入时补递增。
- 审核通过前校验申请人存在且未禁用、教学教室校验考试周；周期预约 SeriesId 改为随机 GUID，按系列取消限定本人。
- 课表导入拒绝空载荷与超过 5000 条，仅在确有变更时更新学期；CSV 导出加公式注入防护（初始密码列除外）；一次性导出限总量与单人数量。
- 密码重置限流、拒绝禁用账号并写审计；角色变更禁止改自己、有课教师不可改角色、转学生需显式班级；用户与教室删除写审计；回滚快照后吊销全部会话。
- 注册时班级解析不泄露候选列表；教师解析严格匹配，重名报错；非管理员编辑公告需 `announce:write`。
- `/api/state` 不再下发报修照片，新增 `GET /api/repair/photo` 按权限按需读取；`/api/time` 增加 `calibrated`，校准失败不再伪造校准时间。
- SSO 如实返回未实现（status `implemented=false`，callback 501）。

### 前端
- 所有弹窗首次加载移出 `build`，异步回调统一经 `guardSetter` 防止关闭后 `setState`；智能问答、冲突检测、统计报表弹窗修复竞态与重复请求。
- 强制改密弹窗提供「退出登录」出口；CSV 解析支持引号字段与 BOM；`.ics` 内容校验；原生端无文件上传/下载能力时如实提示，不再假装成功。
- 天气每 15 分钟刷新，昼夜阶段统一使用有效值；人流通道按建筑类型数据驱动生成（上限 12 条）；疏散人数按课程班级规模估算。
- 三维场景 `postMessage` 不再向 `'*'` 发送，资源版本升至 `v=14`。

### 原生壳
- Android：`compileSdk` / `targetSdk` 36、`minSdk` 24、NDK 钉版，启用预测性返回，`allowBackup=false`；R8 staging release 构建验证通过。
- iOS：新增 `PrivacyInfo.xcprivacy` 隐私清单并接入工程；模拟器构建验证产物内含清单。

---

## [Stage 4 / Batch 4 智能化只读知识库与 Batch 5 企业级运营保障] 2026-12-23 (`D1, D4, D5, D6, T-AI1 ~ T-AI5, E1 ~ E7`)

### 物理隔离纯只读 AI 知识库与教务智能助手（`D1, D4, D5, D6`）
- **物理隔离只读引擎（`backend/ReadOnlyKnowledgeService.cs`）**：彻底与 `Store` / `ICampusDatabase` 解耦，仅消费经脱敏投影的 `CampusReadOnlySnapshot`（严格剥离 `Salt`、`Hash`、`Phone`、`SessionVersion`、`ApiKeys`、`PhotoData`），内置危险 SQL/提示词注入拦截、本地规则引擎及可选 OpenAI 兼容/Gemini HTTP 润色（4.5s 超时自动降级，API Key 经 `IDataProtector` 加密存储且永不回传前端）。
- **自然语言查询与可解释找房推荐（`D5, T-AI1 ~ T-AI3`）**：新增 `POST /api/ai/query`（每次调用写入审计日志并受动态频率限制）与 `POST /api/ai/recommend-rooms`，支持自然语言找空教室/查教师授课并联动 3D 定位与一键预约，推荐结果附带多因子打分依据。
- **排课四类冲突检测与调课助手（`D1, T-AI4`）**：新增 `POST /api/ai/course-conflicts`，检测教室/教师/班级/设备四类冲突并自动生成最多 3 套零冲突换教室或换时段方案，在冲突检查弹窗内可采纳方案并排课。
- **异常预警与学期利用率洞察（`D4, D6, T-AI5`）**：新增 `GET /api/ai/insights`，自动识别连续零使用教室、高峰空房告急与超期未完工工单，输出空间利用率优化建议与基于课表估算的日活参考（显式标注非硬件传感器采集）。

### 企业级运营保障与治理中心（`E1 ~ E7`）
- **双库 Schema 同步扩展**：SQLite 与 MySQL 同步新增 `Users.Permissions`、`AuditLogs`（含时间索引）、`SemesterArchives`、`ApiKeys` 表，并将 MySQL `Meta.Value` 拓宽为 `TEXT` 以承载加密配置。
- **统计报表与 CSV 导出（`E1`）**：新增 `GET /api/admin/analytics` 与 `GET /api/admin/analytics/export`（UTF-8 BOM CSV），覆盖各建筑教学周利用率、预约通过率、报修分类统计与满意度均分。
- **全链路操作与问答审计（`E2`）**：新增 `GET /api/admin/audit`（支持关键词/动作/操作人检索，保留最近 2000 条），在写接口与智能问答接口统一埋点记录 NTP 时间与变更前后快照。
- **细粒度 RBAC 权限矩阵（`E3`）**：扩展 `dept_admin`（院系管理员）、`maintainer`（维修专员）、`observer`（只读观察员）预设角色与 10 项可叠加权限令牌，新增 `POST /api/admin/user/permissions` 并联动 `/api/admin/booking`、`/api/admin/repair`、`/api/admin/course` 与管理工作台视图。
- **SQLite WAL 安全在线快照与事务回滚（`E4`）**：`ICampusDatabase` / `SqliteDatabase` 实现 `VACUUM INTO` 在线热快照，新增 `/api/admin/backups`、`/api/admin/backup`、`/api/admin/backup/download/{name}`（路径穿越防护）与 `/api/admin/backup/restore`；批量导入课表/用户、学期归档与回滚前均自动创建保护快照。
- **学期归档与新学期初始化（`E5`）**：新增 `GET /api/admin/archives` 与 `POST /api/admin/semester/archive`（强制二次确认 + 自动前置快照），封存学期汇总并支持初始化新学期参数、可选清空课表预约与班级年级自动递进。
- **开放同步接口与 SSO 占位（`E6`）**：新增 `/api/admin/api-keys`、`/api/admin/api-key`、`/api/admin/api-key/delete` 与 `GET /api/open/sync/snapshot`（`X-API-Key` 经 SHA-256 哈希 + `CryptographicOperations.FixedTimeEquals` 校验，按 `read:all`/`read:schedule`/`read:facilities` 授权），并提供 `GET /api/sso/status` 与 `POST /api/sso/callback` 标准占位接口。
- **动态运营配置中心（`E7`）**：新增 `GET/POST /api/admin/config`，支持动态调整预约提前天数、单人待审配额、待审超时释放时长、公告字数上限、AI 问答每分钟限流与外部 LLM 开关/模型/加密密钥。
- **前端 Liquid Glass 工作台升级**：HUD 顶栏新增「智能问答」入口（三标签页：智能问答 / 可解释找房推荐 / 异常预警与优化建议）；管理员课表页新增「冲突检测与调课」弹窗；管理工作台新增「智能教务与企业级运维中心」，涵盖全部 `E1–E7` 磨砂弹窗。

---

## [Stage 3 / Batch 4 非 AI 增强与遗留闭环] 2026-12-23 (`C4, C5, C6, A3, A8, B7, B8`)

### 三维数字孪生场景增强（`v=13`）
- **下课/上课道路人流粒子（`C4`）**：`CampusNavigator.buildCampusFlowPaths` 基于真实 4m 路网生成教学楼与食堂/公寓主通道，WebGL 2 上层 `<canvas id="fx">` 渲染黑白银辉流动粒子并支持「下课人流 / 上课人流 / 关闭」一键切换，严格不染色建筑本体。
- **昼夜光影与实时气象氛围（`C5`）**：后端新增 `GET /api/weather`（15 分钟缓存 Open-Meteo 代理 + 离线降级）；`scene.js` 扩展太阳光/环境光/雾效着色器参数及黄昏/夜间建筑窗格暖光，支持晨曦/正午/黄昏/夜间与晴/雨/雪/雾粒子及手动覆盖。
- **应急疏散与封控推演（`C6`）**：后端 SQLite/MySQL 同步新增 `EvacuationPlans` 表与 `/api/evacuation/plan`、`/api/evacuation/delete`；`CampusNavigator.buildEvacuationRoutes` 基于警戒半径惩罚计算避险通道；三维场景叠加警戒圈、疏散路径与集结点标识，弹窗实时评估受影响课程与人数并支持预案持久化。

### 个人导出、二维码分享与业务闭环增强
- **`.ics` 标准日历导出（`A3`）**：后端新增 `GET /api/timetable/ics`（RFC 5545 `VCALENDAR`，按起止周与单双周展开并自动跳过法定节假日）；前端课表页（管理员/教师/学生）一键下载或复制 `.ics` 日历文件。
- **零依赖纯 Dart 二维码与深链分享（`A8`）**：新增 `frontend/lib/qr_code.dart`（ISO/IEC 18004 QR 编码器 + Liquid Glass 分享弹窗），支持建筑详情、教室详情及步行路线一键生成二维码与只读深链（`?share=building|room|route`），打开即自动定位还原。
- **报修闭环增强（`B7`）**：SQLite/MySQL `Repairs` 表扩展 `Category / Urgency / PhotoData / Rating / Feedback`，新增重复报修 409 拦截确认（`allowDuplicate`）、浏览器端画布压缩现场图片上传预览及 `POST /api/repair/rate` 1–5 星满意度评价。
- **公告分级定向与定时上下架（`B8`）**：SQLite/MySQL `Announcements` 表扩展 `TargetScope / TargetValue / PublishAt / ExpiresAt`，支持全校/指定年级/指定班级定向投放与通知、定时发布与到期自动下架。
- **架构遗留项收口**：补齐建筑新增（`isNew`）与带引用拦截删除（`POST /api/admin/building/delete`）；新增 `WaitlistAndMaintenanceSweepWorker` 每 5 分钟后台清理过期候补与到期维护；校历弹窗补齐单条事件编辑按钮，节假日冲突同步告警已预约用户；桌面非移动平台升级为二维交互式校园平面沙盘并诚实说明 macOS 原生 WebView 现状。

---

## [Stage 2 / P2 体验、性能、3D 与工程收口] 2026-12-23 (`F-21 ~ F-40, F-47, F-48`)

### 前端体验与性能
- **消除假成功链路与离线登出卡死（`F-21, F-22, F-23`）**：`ApiException` 保留 HTTP 状态码与 `results` 明细；`refresh()` 返回 `Future<bool>`，写成功但刷新失败显式告警；离线登出仍清空本地认证态；验证码登录弹窗提交期间锁定所有输入、模式切换与关闭操作。
- **索引缓存与时钟局部刷新（`F-28, F-29`）**：`_Campus` 新增 `dataRevision` / `clockRevision` 与 `O(1)` 内存索引缓存，每秒时钟仅局部刷新时钟横幅；通知中心、建筑详情、教室详情与学期校历弹窗接入 `ValueListenableBuilder` 实时同步最新数据。
- **搜索、筛选与周课表修正（`F-24 ~ F-27, F-34, F-37`）**：全局搜索分类型独立限流且教师周课次按当前教学周扣除停课假期实时统计；3D 建筑卡片实时状态统一采用 NTP 校准时钟；周课表网格支持跨节长课在所跨越的每一节次行渲染并展示起止时间，管理员教室视图同时显示班级与教师；统计文案剔除假期停课节次。
- **智能找房、预约候补与工作台修正（`F-31 ~ F-33, F-35, F-36, F-39`）**：空教室找房排除宿舍与运动场地、尊重维护预计恢复时间并屏蔽今日已过时段；预约/候补提交快照锁定参数与防重锁，周期预约展示逐周结果弹窗，常用模板基于真实教室动态派生并跨端持久化；管理工作台利用率剔除非教学空间且数据巡检补全教室外键校验；批量导入升级 RFC 4180 CSV 解析、时间/周次范围校验、本地文件导入与 HTTP 400 逐行错误展示。

### 后端、三维场景与工程规范
- **后端数据库与约束收口（`F-30, F-40`）**：`ICampusDatabase` 新增 `DeleteIds<T>`，`Store.Save` 阶段一仅删不改；SQLite/MySQL `Sync<T>` 对字符串主键不区分大小写归一化，消除 MySQL `_ci` 排序规则误删隐患；统一公告置顶上限（5 条）；新建重复班级 ID 返回 409。
- **三维场景打磨（`F-38`）**：统一缓存版本号至 `v=12`；打断开屏运镜改为 260ms 平滑落位插值；`webglcontextrestored` 恢复跳过开屏运镜；点击拾取同步过滤非建筑设施；`postMessage` 校验同源 origin。
- **iOS 签名与三分支同步脚本（`F-47, F-48`）**：移除 `project.pbxproj` 中个人 `DEVELOPMENT_TEAM`，提供 `LocalSigning.xcconfig.example`；新增 `scripts/sync_branches.sh`（支持 `--dry-run` 与 SHA-256 校验，严禁 `git merge`）；同步对齐全部项目文档。

---

## [Stage 0–1 / P0 安全地基与 P1 核心闭环] 2026-12-23 (`F-1 ~ F-20, F-41 ~ F-46`)
- 完成高危安全加固：一次性 CSV 凭证导出批量注册初始密码、强口令复杂度与密码重置闭环、反代可信头限流防伪造、同源防 CSRF、清空批量导入默认值防误提交。
- 完成后端原子化写入、数据删除引用保护、多平台持久化会话存储（App 私有目录 + 过期清理）、Android/iOS 配置对齐与跨端真机调试闭环。

---

## [Batch 3.1] 2026-12-23 — 三维场景纯净度优化与校园建筑规范命名 (`02d941f`)

### 变更与优化
- **取消热力显示与楼体染色**：移除 WebGL 片段着色器中楼体泛红/泛黄/泛绿染色与热力椭圆叠加，移除侧边栏与竖屏「更多」菜单中的热力入口与浮层，三维建筑恢复纯净自然建筑质感。
- **精简侧边栏航拍运镜**：移除横屏左侧栏及竖屏二级菜单中的「俯视导览运镜」按钮，仅保留首次打开 App / Web 时自动展示一次 FPV 开屏运镜。
- **规范全校建筑命名与标注策略**：
  - 教学楼统一命名为：`A座教学楼`（中）、`B座教学楼`（东）、`C座教学楼`（西）。
  - 公寓统一命名为：`一公寓`、`二公寓`（新增并补齐房间与道路入口）、`三公寓`、`四公寓`（新增并补齐房间与道路入口）、`五公寓`。
  - 彻底移除 `白桥`（`bridge`），三维场景标签严格仅标注建筑物（按镜头由近及远深度排序防重叠，不再标注桥梁与露天运动场地）。
- **修复多表级联删除外键顺序**：重构 `Store.Save` 为「子表自底向上删除 + 父子表自顶向下写入」两阶段事务同步，彻底避免跨表迁移或删除触发 SQLite/MySQL 外键约束冲突。

---

## [Batch 3] 2026-12-23 — 双端独立 NTP 授时、周次单双周课表、智能找房与全权工作台 (`107023c`)

### 新增功能
- **前后端双端独立 NTP 标准时间校准**：
  - 后端实现 `CampusClock`（RFC 5905 UDP 123 NTPv4 + HTTPS `Date` 回退）与 `MidnightNtpCalibrationWorker`（启动校准 + 每日 `00:00:00` 自动校准），暴露 `/api/time` 与 `/api/admin/time/calibrate`。
  - 前端新增原生端 UDP 123 NTP 客户端（`time_sync_native.dart`）与 Web 端 RTT 补偿校准器（`time_sync_web.dart`），启动与每日零点自动校准并实时推算当前教学周次与单双周。
- **学期校历模型与按课程起止/单双周排课导入分发（B1 + B6）**：
  - `Courses` 新增 `StartWeek / EndWeek / WeekType`（每周/单周/双周），单双周同教室同时段互不冲突；新增 `CalendarEvents` 法定节假日自动停课与教室释放机制。
  - 升级课表为经典「7 天 × 5 节」周课表网格 + 列表双视图，支持第 `1..N` 周切换与一键回本周；管理员支持按班级/按教师/按教室三维切换与 CSV/JSON 批量导入后按名单自动分发至学生与教师。
- **空教室智能「找房」与实时空闲榜（B2）**：按起始时间、连续可用时长（45–240 分钟）、人数容量、投影/白板与建筑筛选，精准计算每间教室「空闲至 HH:mm」并支持一键预约。
- **满员候补自动递补、周期预约与常用模板（A5 + B3）**：新增 `Waitlists` 表与 `/api/waitlist`、`/api/book/cancel`，支持连续 `2/4/8` 周周期预约、自助取消释放即自动递补候补人、一键再次预约与常用模板复用。
- **管理员全权工作台与删除闭环（B9）**：新增「管理工作台」仪表盘（全校运行态势 + 外键完整性巡检）、CSV 批量注册师生（自动生成初始密码与逐行报告）、带引用拦截的用户/班级/教室/课程删除闭环及公告置顶/编辑/删除闭环。

---

## [Batch 2] 2026-12-23 — Apple HIG 液态磨砂设计系统与开屏 FPV 运镜 (`016fd59`)

### 新增与重构
- **统一 Apple HIG Liquid Glass 设计语言**：建立 `HigTokens`、统一 `GlassCircleButton`、`GlassSegmentedControl`、`GlassSkeletonView` 与 `GlassEmptyState`。
- **自适应全局搜索（A2）**：横屏置顶于左侧列表最上方（支持 `⌘K`/`Ctrl+K`），竖屏左上角磨砂圆钮点按横向弹开为长条磨砂搜索框，实时跨建筑/教室/课程/教师/公告检索。
- **持久化站内通知中心（A6 + D3）**：后端新增 `Notifications` 表并打通预约审核、排课调课、校园公告与报修工单全链路通知；前端横竖屏统一固定右上角磨砂铃铛，点按以统一 `showGlassModal` 特效弹出。
- **竖屏精简四入口与二级菜单**：竖屏底栏精简为「课表 / 导航 / 预约 / 更多」，其余功能与设置收纳至磨砂二级菜单。
- **开屏三维 FPV 运镜动画**：打开 Web / App 自动呈现上南下北高空俯视图，随即执行曲线俯冲 FPV 运镜至正对北大门与主楼。

---

## [Batch 1] 2026-12-23 — 安全地基、单一数据源闭环与跨端 Bug 清零 (`ec780a5`)

### 安全修复（P0）
- 清除种子弱口令 `Pass12345`，改为随机强口令 + 首次登录强制改密；拦截空 `CAMPUS_ADMIN_PASSWORD` 环境变量。
- 收紧自助注册仅开放学生角色；登录/注册/验证码/改密全量接入限流（`429`）；验证码绑定 IP/Cookie/用途并刷新即作废。
- 新增 `SessionVersion` 会话级吊销机制与安全响应头；清理 `appsettings.json` 明文连接串并完善 `.gitignore`。

### 数据闭环与跨端修复（P1 + P3）
- 课程强关联教师账号 `TeacherId` 并补齐全部 630 节种子课程关联；学号/工号唯一校验；编辑班级锁定 `Id` 只读。
- 统一预约时段过去时间拦截、待审核 24h 超时自动释放与报修预计恢复时间；规范全局 JSON 异常映射（`400/409/415/500`）。
- 自绘磨砂选择器替代原生 `DropdownButton`；接入 `PopScope` 返回键、A* 路径缓存、173 间教室虚拟列表、DOM 标注复用池、SPA 路由回退与分级静态缓存。

---

## [Initial] 2026-12-22 — 基础架构与三维校园原型 (`efa3246` ~ `99542aa`)
- 搭建 Flutter Web / 原生客户端 + ASP.NET Core 10 + SQLite/MySQL 编译期双数据库架构。
- 完成 WebGL 2 校园三维模型加载、95 个 OBB 遮挡消隐、4m 精度道路网 A* 步行寻路与基础教务管理功能。
