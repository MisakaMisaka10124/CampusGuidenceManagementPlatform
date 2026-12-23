# 校园平台交接文档（给 Gemini / 编程 Agent）

> 用法：把本文件整份发给 Gemini。先读完再开工，严格按阶段顺序做，**每个阶段做完停下来汇报自测结果，等确认后再进下一阶段，不要一次全做**。

## 0. 项目背景与硬约束

- 项目：校园数字孪生可视化管理平台 CampusGuidenceManagementPlatform
- 仓库：MisakaMisaka10124/CampusGuidenceManagementPlatform，当前基线（2026-12-23 18:08 三分支 review）：main `753172f`、androidbranch `b04c143`、iosbranch `3ff2d13`。两客户端分支已同步 Batch1-3 的 `lib/`、`web/`、`pubspec.yaml/lock`（与 main `frontend/` 逐文件哈希一致），但**原生壳未同步**（见 F-42~F-48）。
- 技术栈：Flutter 多端（Web/Android/iOS/macOS）+ ASP.NET Core 后端 + SQLite/MySQL 双库 + WebView/iframe 内 3D 场景（scene.js）。
- 已完成：Batch1 安全地基/单一数据源/双库迁移，Batch2 液态磨砂 UI/全局搜索/通知/竖屏四入口，Batch3 双 NTP/单双周课表/智能找房/候补/周期预约/管理员工作台/批量注册/删除与公告闭环，02d941f 移除热力图与建筑染色，0ee63d6 文档与 `doc/TODO.md`。
- 当前状态：上一轮 18 项 P1 **0 项完全修好、8 项部分修、10 项未修**；Batch3 又引入一批高危问题。`doc/TODO.md` 的 Batch4/5 共 20 项确实都没做。

### 核心原则（违反即返工）

1. **单一数据源，禁止数据复制**：全校课表只存后端一份。管理员上传/修改一次，教师端「我教什么」、学生端「我上什么」、教室安排、空教室判定、3D 场景占用、智能查询全部读同一份。前端禁止硬编码课程/教室/班级副本；派生状态（空闲/占用/维护）实时计算，不落库存结论；关联一律用账号/记录 ID，禁止按姓名匹配。
2. **UI 规格是验收标准**：半透明磨砂玻璃/液态玻璃材质（能透出背后 3D 场景）、黑白灰冷色调，**禁止米黄色**。交付附截图（首页/教室/课表/预约/公告/弹窗/移动端至少 7 张）。
3. **不许削弱模型绕报错**：不许改必填字段为可空、不许删校验、不许吞异常假装成功来过关。报错要找根因给完整解法。
4. **每阶段停下汇报**：汇报含改了哪些文件、每条修复的自测方法与结果、未解决项。没自测的不许写「已完成」。
5. **提交规范**：一阶段一提交（或一逻辑一组），提交信息写清范围，如 `fix(batch4-0): NTP校验与改密竞态`；不提交 `data/`、`.env*`、`appsettings.*.json`、构建产物；不把密钥写进代码或提交信息。
6. 行号以 main `0ee63d6` 代码为准（`753172f` 仅改 iOS 工程文件），改动后行号漂移属正常，按函数/符号定位。

---

## 第一部分：修复清单（先修这些，再做新功能）

### P0 级（安全与数据可信度，阶段 0 必清）

| # | 问题 | 位置 | 修复方法 | 验收 |
|---|---|---|---|---|
| F-1 | NTP 双端不校验来源，任意 UDP 包即采信、偏移无上限，伪造应答可拨偏全站时钟数年，教学周/单双周/预约/候补全错 | 后端 `Program.cs:1212-1230`（HTTPS 回退接受 <3650 天偏移 `:1174`，启动同步阻塞最坏约 11.6 秒 `:24`，手动校准锁占时误报成功 `:616-624,1144`）；前端 `time_sync_native.dart:49-83`，成功后永不接受后端纠偏 `time_sync.dart:145-157` | 校验源端点 + originate 回显 + 偏移阈值（>5 分钟拒绝并回退后端时间）；启动同步改异步不阻塞；校准失败如实报错 | 伪造 NTP 应答被拒；断网/错源时回退后端时间且界面提示；启动不卡 10 秒 |
| F-2 | P1-2 改密竞态：锁外快照整行覆盖，可撤销管理员刚做的禁用/降级，账号恢复原角色并拿新会话 | `Program.cs:264-279` | 锁内重读，只改 Salt/Hash/MustChange/SessionVersion 四字段 | 并发改密+禁用后账号仍禁用、旧会话失效 |
| F-3 | P1-3 启动迁移静默改派课程：禁用有课教师后重启，课程被自动改派到别的教师/班级，无通知无日志；占用判定不看单双周，合法单/双周课重启被改派；角色变更不校验名下课程不清 ClassId | `Program.cs:2149-2203`、`:805-812` | 只修复无效课本身并写日志报告，不自动改派；占用判定复用 WeeksOverlap（含 WeekType/起止周）；角色变更时校验并处理关联 | 禁用教师重启后课程不被改派，有明确报告；单双周课重启不变 |
| F-4 | B8「恰好 630 门」迁移改写真实课表：630 门全默认周次时自动改写约四成课程，真实导入也中招 | `Program.cs:2129-2142` | 删除按数量触发的启发式迁移，或只对种子标记数据生效 | 导入 630 门真实课重启后逐条不变 |
| F-5 | P1-7 Android 回环白名单 userinfo 绕过：`http://127.0.0.1:123@evil.example/` 通过前缀判断，原生桥与 config 落入外部页面 | `MainActivity.kt:50-53` | Uri.parse 严格校验 scheme/host/userInfo/port，host 必须恰为 127.0.0.1 且无 userInfo | 上述 URL 被拒；正常回环场景加载不受影响 |
| F-6 | P1-1 历史 MySQL root 口令仍在 git 历史可公开检出；连接串回退仍在；.gitignore 不挡 appsettings.*.json | `Program.cs:1906`、`.gitignore` | 连接串只认环境变量，删回退；gitignore 加 `appsettings.*.json`（保留 example 模板）；**提醒用户轮换历史口令**（Agent 做不了，在汇报中明示） | 代码无连接串回退；新建 appsettings.Production.json 不会被 git 跟踪 |
| F-7 | 批量导入弹窗预填样本数据，误点执行即创建假账号/假课程；导入中关弹窗初始密码报告丢失 | `workbench.dart:1757-1764` 及课程/班级/教室导入弹窗 | 弹窗默认空，样本只作占位提示/模板下载；导入中禁止关闭或关闭前确认，报告可重新查看/导出 | 打开弹窗无预填数据；误点不产生数据；导入后报告可找回 |

### P1 级（核心路径，阶段 1 必清）

| # | 问题 | 位置 | 修复方法 | 验收 |
|---|---|---|---|---|
| F-8 | B2 批量导入 version 永不递增：`bumpVersion: succeeded > 0` 在 lambda 前求值恒 false，各端看不出数据更新 | `Program.cs:769,988-989` | Change 内 TouchVersion，成功行>0 时递增 | 导入后 version/updatedAt 变化，各端显示新版本 |
| F-9 | P1-4 导入显式新 ID 失败（部分修）：无 ID 已幂等，带显式新 ID 的教室/课程仍报错，「管理员上传一份课表」核心路径被卡 | 教室 `Program.cs:1664-1667`、课程 `:1791-1793`（幂等段 `:1654-1659,1733-1748`） | upsert 语义：显式 ID 不存在则新建，存在则更新；重导入幂等 | 带确定性 ID 导入整学期课表成功；同一文件重导入不重复不报错 |
| F-10 | B3 候补递补触发面缺失且不复检：课程删除/改走、节假日、维修到期都不递补；递补不查时段是否已开始、账号禁用、配额；递补生成待审核 24h 过期且名额已消耗 | `Program.cs:516,637-655,846,867-909,1563-1593` | 所有释放时段的路径统一触发递补；递补前复检时段/账号/配额；递补结果与过期规则明确并通知 | 删课/维修完成/节假日后候补自动递补；过期时段不递补 |
| F-11 | P1-5 teacher02-26 共 25 名种子教师随机密码不打印、无重置接口永久锁定，删后重启迁移复活 | `Program.cs:1984-1992`、`:2075-2083` | 管理员重置密码接口；种子一次性标记，删除后不复活 | admin 可重置任一教师密码并登录；删种子教师重启不复活 |
| F-12 | P1-14 强制改密弹窗可被返回键绕过且不再弹（部分修：遮罩已堵无 PopScope） | `resources.dart:171-199` | PopScope(canPop:false)，未改密前写操作前端门控 | 返回键/Esc 关不掉；改密后正常进入 |
| F-13 | B4 删除孤儿+同名继承公告权：删用户不清 Announcements.Author，公告判权按作者名字符串；删教室已完成报修成孤儿；删班级误数教师残留 ClassId | `Program.cs:782-803,580,592,884-897,816-827` | 公告作者改存账号 ID 判权；删除时按规则处理关联（拦截/级联/保留并标注），三处统一 | 删用户后同名新账号无旧公告权限；删教室/班级无孤儿或明确拦截 |
| F-14 | B5 校历/学期变更不复检、删空重启复活，exam/event 类型无作用 | `Program.cs:625-655,1961-1973,2067-2083,2123-2127` | 校历变更复检受影响预约/课程并报告；空校历不自动复活种子；exam/event 给出实际作用或移除 | 改节假日后已有预约有明确处理；删空重启仍为空 |
| F-15 | B6 周期预约矛盾：repeat 允许 12 但配额 8；无 seriesId；用途拼接超 300 字 MySQL 整单失败；日期无上限可 500 | `Program.cs:466-487`、`MySqlDatabase.cs:117` | repeat 与配额口径统一；加 seriesId 支持整组取消；长度/日期范围校验并逐周报告 | 周期预约逐周结果可见；超限输入被拒不 500 |
| F-16 | B7 周次超学期/解析歧义：允许 21-30 周永不生效；非法 WeekType 不修复；教师/班级/教室解析歧义静默取首个 | `Program.cs:1701-1705,1445-1457,1718-1730` | 周次范围按学期校验；歧义解析报错列候选，不静默取首个 | 超学期周次被拒；同名教师导入报告歧义 |
| F-17 | B9 批量注册密码熵低（32 位）、明文回显、500 行串行 PBKDF2 拖垮请求、可批量建 admin | `Program.cs:706-708,767,710` | 初始密码熵提升、报告不回显明文（一次性导出文件）、批量建号限角色、性能可接受 | 报告无明文密码列表；批量建 admin 被拒；500 行导入不超时 |
| F-18 | B10/B11 幂等重导入刷通知、全失败仍改学期；/api/state 匿名可读教师工号/班级人数/busy | `Program.cs:922-925,960-988,312,339-345` | 无变化不发通知；全失败不改任何状态；匿名 state 只给访客必需字段，工号等脱敏/需登录 | 重导入无新通知；匿名接口看不到工号 |
| F-19 | P1-6 反向代理下限流/验证码/HTTPS 失真：无 UseForwardedHeaders，ClientIp 直取 RemoteIp | `Program.cs:89-143,1298-1299` | 可信代理配置下启用 ForwardedHeaders，文档写明部署方式 | 反代部署下各用户独立限流，HTTPS 不打转、cookie Secure 正常 |
| F-20 | P1-17 角色改 student 不分配班级，空 ClassId 串孤儿课表；建号班级可空 | `resources.dart:319-358` | student 强制选班级（前端+后端双校验），空 ClassId 不匹配任何课程 | 改学生必须选班；无班级账号课表为空不串课 |
| F-41 | **登录态持久化（用户新增需求）**：外部 Web 访问与手机端（iOS/Android）登录后要保留 cookie/session，不用重复登录，只要识别到有登录状态就直接进入已登录态 | 后端 cookie/session 配置、前端 api/session 存储层（Web 与原生端分别核查） | Web：登录 cookie 设合理有效期（如 30 天）+ HttpOnly + Secure（HTTPS 下）+ SameSite 合理设置（同源 Lax、跨站场景按需 None+Secure），启动时先调会话校验接口识别登录态再决定进登录页还是主页；移动端：cookie/token 存入系统安全存储（iOS Keychain / Android Keystore，如 flutter_secure_storage），请求自动携带，App 冷启动自动恢复登录态；过期与刷新策略：临近过期自动续期（滑动过期）或 refresh token 轮换，真正过期/失效才要求重登并给出提示；登出才清除本地 cookie/token 与服务端会话；与安全机制不冲突：改密、管理员禁用/降级后服务端会话撤销必须立即生效（持久化不能绕过撤销，见阶段 0 会话撤销项），强制改密状态重启后仍要拦截（与 F-12 一致） | 登录后杀掉 App/关闭浏览器重开，直接进入已登录状态不要求重登；cookie/token 过期后才要求重登；主动登出后重开为未登录态；改密/被禁用后旧设备重启不能凭旧 cookie 进入 |

### P2 级（前端假成功链与体验，阶段 2 清）

| # | 问题 | 位置 | 修复方法 | 验收 |
|---|---|---|---|---|
| F-21 | P1-9 假成功/退出残留：refresh 吞异常 submit 无条件 true，退出后刷新失败仍显示已登录数据；登录同理 | `main.dart:570-595`、`resources.dart:2416-2419` | 错误传播，区分「写成功同步失败」并提示，退出清本地数据 | 断网退出后界面为访客态；失败操作不报成功 |
| F-22 | 校准/操作失败报成功 | `workbench.dart:108-121` 等 | 同 F-21，统一错误处理 | 失败有明确提示 |
| F-23 | P1-18 登录提交竞态（部分修）：取消/切模式/换验证码仍可用 | `resources.dart:2453-2620` | 提交中锁定相关操作或请求序号校验 | 提交中取消/切模式不产生登录态不一致 |
| F-24 | P1-8 全局搜索点空白收不起（有 query 时 backdrop 不清） | `main.dart:1204-1224` | backdrop 点击直接清文本并收起 | 点空白搜索关闭、场景可点 |
| F-25 | P1-11 搜索点课程/教师不定位时段（部分修） | `main.dart:725-775` | 按课程算最近上课日期写入 date/start/end 与 viewingWeek | 点周一的课打开周一时段且该课可见 |
| F-26 | P1-12 筛选未重置/文字残留（部分修：漏 capacity/roomDevice/date，搜索框无 controller） | `main.dart:686-697,3495-3504`、`resources.dart:1605-1614` | 统一 resetRoomFilters + controller 同步 | 跳转目标教室必在列表；重置后框内清空 |
| F-27 | P1-13「当前占用」口径（部分修）：建筑目录/搜索徽标仍用预约筛选时段，初始本地时间 | `main.dart:189-193,985-1000` | 当前类状态统一 campusNow（NTP 校准后） | 改筛选时段不影响「当前」徽标；跨午夜自动推进 |
| F-28 | P1-10 弹窗不随同步刷新：通知/教室及 Batch3 新弹窗无监听 | `main.dart:3118-3128`、`resources.dart:1196-1205` | dataVersion ValueNotifier，弹窗监听刷新 | 开着通知弹窗另一端发通知，本端自动出现 |
| F-29 | P1-15 深拷贝性能（部分修局部恶化）：rows() 整表拷贝、status 每房拷三表、15 秒 tick 整页 setState | `main.dart:318-324,951-983` | 缓存解析+索引，tick 只更新时间相关部分 | 搜索打字/拖动不卡，帧率实测记录 |
| F-30 | P1-16 添加班级同 ID 静默覆盖（部分修：传 isEdit 无查重） | `resources.dart:406-449` | 前端查重拦截 + 后端 409 | 同 ID 添加被拒并提示，原班级不变 |
| F-31 | 智能找房用过去时段算「现在可用」，一键预约必被拒；推荐宿舍/场地、维护过期房永久排除、排序与注释相反 | `workbench.dart:1217-1255` | 用 campusNow 当前时段判定；排除非教室空间；维护到期自动恢复；排序与说明一致 | 找房结果点预约能成功；结果全是可用教室 |
| F-32 | 候补对上课/维护也开放；候补取消无归属校验无确认 | `resources.dart:1145-1162,1204-1205` | 候补只对可候补状态开放；取消验归属+确认 | 上课时段无候补入口；他人候补不可取消 |
| F-33 | 周期预约前端无结束日期/逐周结果，提交用全局状态非快照，跨午夜日期漂移 | `resources.dart:1086-1160` | 提交时快照参数，逐周结果展示 | 跨午夜提交日期正确；每周围结果可见 |
| F-34 | 周课表网格丢信息：跨带长课只出现一次、不显示起止、管理员视图教师被吞、假期停课计入生效数、viewingWeek 跨周不跟随 | `workbench.dart:481-541` | 网格完整呈现起止/教师，停课不计生效，跨周自动跟随 | 长课/假期/管理员视图逐项核对正确 |
| F-35 | 工作台巡检名不副实：只查 classId/teacherId 不查 room，文案写 100% 闭环；利用率分母含宿舍场地 | `workbench.dart:1533-1570` | 巡检补 room 引用，文案与实际一致，利用率只算教室 | 造一条坏 room 引用巡检能报出 |
| F-36 | CSV 朴素 split 不支持引号、范围校验缺失（24:30 可过）；导入全失败逐行报告丢失（api 只抛 error 字符串）；无文件上传入口 | `workbench.dart` 解析段、api 层 | 正规 CSV 解析（引号/逗号转义）、字段范围校验、逐行报告完整返回、文件上传入口 | 带引号逗号的 CSV 导入正确；错误行逐行报告 |
| F-37 | 搜索配额饿死+教师本周节数造假；管理员选中项失效不自愈、build 改状态 | `main.dart:631-790` | 分类配额独立、本周节数按真实课表算、选中失效自愈、不在 build 改状态 | 搜「教学」各分类都有结果；节数与课表一致 |
| F-38 | 场景残留：intro 打断跳变、上下文恢复重跑 intro；硬编码 main103/arts102 等 id；点选拾取不排除 bridge/track/courts；scene 版本号 Dart/HTML 不一致（v=10 vs v=11）；scene.js postMessage 目标 `*` 不验 origin | `scene/native.dart:8`、`scene/browser.dart:8`、scene.js | intro 可中断平滑衔接；去硬编码 id 改数据驱动；拾取排除非建筑；版本号统一；postMessage 校验 origin | 打断开屏不跳变；改建筑数据场景跟随；版本一致 |
| F-39 | 预约模板硬编码不持久化；多处写操作无防连点 | `main.dart` bookingTemplates 等 | 模板落库/本地持久化；写操作统一防连点 | 重启模板还在；双击不重复提交 |
| F-40 | B12/B14 及文档：Store.Save PruneDeleted 顺带 UPDATE 保留行；ID 大小写 MySQL ci 合并丢数据；公告置顶语义不一致（创建认 ==1、更新认非 0，无上限）；README/CHANGELOG/FRONTEND_DEV/BACKEND_DEV 过期夸大（173 间实际 196 间、13 处建筑非 12、macOS 无三维场景、数据目录相对 cwd 的 data/） | `Program.cs:2250-2282,1665,1792,565,587`、各文档 | 逐项修正语义；文档按实际更新，程度词（独立/自动/100%）与实现对齐 | 文档与代码逐项对得上；置顶语义统一 |

### 三分支 review 新增（2026-12-23，基线 main `753172f` / androidbranch `b04c143` / iosbranch `3ff2d13`）

> 结论先行：main 新提交 `753172f` 只改 `frontend/ios/Runner.xcodeproj/project.pbxproj`（objectVersion 54→60、Release 加 DEVELOPMENT_TEAM），**F-1~F-41 一项都没修**。android/ios 两分支同步了 Batch1-3 的 Dart/web 代码（与 main 逐文件一致），但原生壳停留在 12-22 旧版，同步提交信息「同步 Batch1-3」名不副实。以下 F-42~F-48 为新增。

| # | 级别 | 问题 | 位置 | 修复方法 | 验收 |
|---|---|---|---|---|---|
| F-42 | P0 | androidbranch 原生 WebView **完全没有回环白名单**（比 main 的 F-5 前缀判断更差）：任意 URL 可 loadUrl、任意页面可调 CampusBridge、sendConfig 不验当前页、dispose 不移除桥 | androidbranch `android/.../MainActivity.kt`（对照 main `frontend/android/.../MainActivity.kt`） | 把 main 的白名单逻辑同步过来并按 F-5 做严格 Uri 校验（scheme/host/userInfo/port）；dispose 移除桥与 stopLoading | 外部 URL 被拒；外部页调桥无效；正常回环场景可用 |
| F-43 | P0 | iosbranch 原生 WKWebView **完全没有回环白名单**：任意 URL 可加载、无 navigationDelegate 拦截、桥脚本注入所有 frame（forMainFrameOnly:false）、消息不验 mainFrame 与 origin | iosbranch `ios/Runner/AppDelegate.swift`（对照 main `frontend/ios/Runner/AppDelegate.swift`） | 同步 main 的 isAllowedLoopback + navigationDelegate + 主帧/origin 校验，桥只注入主帧 | 外部 URL/子帧消息被拒；正常场景可用 |
| F-44 | P1 | androidbranch staging/prod `usesCleartext=false` 且无 networkSecurityConfig 回环例外，本地回环 HTTP 3D 场景在正式版大概率被系统拦截；dev 则全域明文放行 | androidbranch `AndroidManifest.xml`、`build.gradle.kts` flavor；main 有 `res/xml/network_security_config.xml` 而分支缺失 | 同步 main 的 network_security_config（仅 127.0.0.1/localhost/10.0.2.2 明文），flavor 只控制 API 地址不控制全局明文 | prod 包场景能加载；非回环 HTTP 被拒 |
| F-45 | P1 | F-41 只做了一半：移动端 cookie 明文存普通文件（非 Keychain/Keystore）；Android 上 HOME/APPDATA/XDG 通常为空，最终落 `Directory.systemTemp`（缓存目录），清缓存/系统回收即丢登录态；深色模式标记同理 | 三分支一致 `lib/session_native.dart` resolveCampusStorageDir/MobileSession、`lib/glass_native.dart` | 用 flutter_secure_storage 或平台安全存储存 cookie；普通文件改用应用文档目录（path_provider），禁止 temp 兜底存会话 | Android 杀进程/清缓存后仍免登录；cookie 不在明文文件里 |
| F-46 | P1 | iosbranch 多环境名不副实：Dev/Staging xcconfig 的 PRODUCT_BUNDLE_IDENTIFIER 被 pbxproj 目标级同名设置覆盖，三环境实际同一 Bundle ID 不能共存；xcconfig 部署目标 13.0 与 pbxproj 15.0 冲突 | iosbranch `ios/Flutter/{Dev,Staging,Prod}.xcconfig`、`ios/Runner.xcodeproj/project.pbxproj` | pbxproj 删目标级 Bundle ID 或改用变量引用 xcconfig；部署目标统一（液态玻璃需新系统，定版后三处一致） | dev/staging/prod 三包可同机共存，Bundle ID 各异 |
| F-47 | P2 | main `753172f` 把个人 DEVELOPMENT_TEAM 硬编码进公开仓库且只加在 Release 配置（Debug/Profile 无），他人克隆签名行为不一致；objectVersion 60 要求新版 Xcode，旧版打不开工程 | main `frontend/ios/Runner.xcodeproj/project.pbxproj:583` | Team 改本地 xcconfig/环境注入不入仓，或三配置统一并在 README 说明；注明最低 Xcode 版本 | 克隆后按 README 能签名构建；三配置行为一致 |
| F-48 | P2 | 分支结构分叉不可直接 merge：两客户端分支是根目录 Flutter 工程、main 是 frontend/+backend/，共同祖先停在 `99c5493`，merge 会大面积冲突/复活已删文件。同步只能按文件映射手工拷贝（lib↔frontend/lib、web↔frontend/web、原生壳逐文件对照），且本次同步漏了原生壳与 network_security_config | 三分支整体 | 定同步清单脚本/文档：每次同步逐项核对 lib、web、pubspec、android 原生、ios 原生、config；禁止直接 merge 分支 | 同步后三分支 lib/web 哈希一致且原生安全逻辑一致，有核对记录 |

---

## 第二部分：TODO 功能（修复清完再做）

### 来源与口径

- `doc/TODO.md` Batch4/5 共 20 项（编号含 C4-C6、A3、A8、B7、B8、大模型只读、D1、D4、D6、E1-E7、全端验收）：**以仓库 doc/TODO.md 原文为准逐项实现**，本文件不复述其条文以免抄错；开工前先读原文，汇报时逐编号对照。
- 已有地基不要重做：D1 已有三类冲突检测（`Program.cs` 约 1720-1745）只缺设备冲突+调课方案；D4 工作台已有计数；E1 已有利用率展示。在地基上补齐。
- TODO 遗漏项（review 发现，必须补入）：macOS 原生三维场景；预约模板持久化（与 F-39 合并）；候补过期后台扫描；节假日已有预约处理+校历前端编辑入口；建筑新增/删除闭环；工作台巡检补 room（与 F-35 合并）。
- 133 条功能验收清单未达成项与论文 68 功能（11 主类）为最终验收口径，见第四部分；其中智能化单列如下。

### 智能化（核心新增，必须做）

| # | 功能 | 设计要求 | 验收 |
|---|---|---|---|
| T-AI1 | 自然语言智能查询（核心） | 用户自然语言提问（如「明天下午哪间教室有投影且空闲」「张老师这周几节课」），大模型经**受控只读接口**查库：只读账号/白名单视图/参数化工具调用，**禁止拼接执行原始 SQL、禁止任何写操作**；结果以自然语言+结构化列表+3D 场景高亮定位呈现；个人数据与提问者权限绑定 | 典型问题集（空教室/教师课表/教室安排等）准确率 ≥90%，响应 ≤5 秒；注入尝试被拦截；敏感字段（密码哈希、手机号等）不可见 |
| T-AI2 | AI 安全与降级 | 行数/超时/频率限制、查询审计日志、敏感字段脱敏；AI 不可用/超时降级回传统查询并明确提示 | 断开 AI 服务传统查询照常可用；审计能查到每次查询 |
| T-AI3 | 智能空教室推荐（核心） | 按人数、设备、距离、时段、历史偏好对空闲教室排序推荐（在智能找房 F-31 修好基础上） | 推荐结果全部当前可用，排序理由可解释 |
| T-AI4 | 排课冲突智能检测与调课建议（拓展） | 导入/调课时识别教室/教师/班级/设备冲突并给替代时间/教室方案，人工确认后才落库 | 造冲突导入能给出可行方案，不自动改数据 |
| T-AI5 | 智能提醒/利用率分析/报修分类派单/公告摘要定向推送/热力预测（拓展） | 只读分析、人工确认；热力由课表+班级人数估算替代纯模拟值并标注 | 每项有开关与数据来源标注，不误导为真实监测 |

### 其余 TODO 排序原则

Batch4 先于 Batch5；每项实现时同步补：后端权限校验、单一数据源、错误提示、空状态、移动端适配。做完一项在 doc/TODO.md 勾选并注明提交号，不许预勾。

---

## 第三部分：阶段划分（严格按序，每阶段停下汇报）

| 阶段 | 范围 | 完成标志 |
|---|---|---|
| 阶段 0 安全与数据 | F-1 ~ F-7、F-42、F-43 | P0 全清，汇报含历史口令轮换提醒 |
| 阶段 1 核心路径 | F-8 ~ F-20、F-41、F-44 ~ F-46 | 上传课表/导入/候补/重置/权限闭环可用；外部与手机端登录态持久化免重复登录 |
| 阶段 2 前端假成功链与体验 | F-21 ~ F-40、F-47、F-48 | 无假成功、搜索/弹窗/找房/课表网格正确，附 7 张截图 |
| 阶段 3 TODO Batch4 | doc/TODO.md Batch4 全部编号 + 遗漏项中与 Batch4 相关者 | 逐编号对照汇报 |
| 阶段 4 TODO Batch5 + 智能化 | Batch5 全部编号 + T-AI1 ~ T-AI3（T-AI4/5 视进度） | 自然语言查询通过典型问题集与只读安全验证 |
| 阶段 5 全量验收与文档 | 第四部分全量验收；README/CHANGELOG/TODO/开发文档更新；同步 androidbranch/iosbranch 或说明 | 验收表逐项勾选，未过项书面说明 |

每阶段汇报模板：阶段名 / 改动文件清单 / 每条编号的自测方法与结果 / 未解决与原因 / 下一阶段计划。**自测必须真跑**：后端接口用真实请求验，前端用真机/浏览器验并附截图；跑不了的明确写「未验证」及原因，不许写成已完成。

---

## 第四部分：最终验收标准

1. **133 条功能验收清单**（campus-platform-feature-checklist.md v2）逐项勾选：账号权限、3D 场景、教室课表、预约审核、公告、报修、管理后台、热力统计、导航、系统多端、数据流通单一数据源、批量与多端联动、UI 视觉、Bug 专项。致命/严重清零才算可交付。
2. **论文 68 功能**（11 主类：用户权限 6、数字孪生 7、教学资源课表 8、空教室预约 8、信息发布 4、报修维护 5、批量导入数据治理 7、热力统计 5、导航 4、多端安全运维 6、智能化 8；核心 48、拓展 20）：核心 48 全部实现并逐项验收，拓展 20 按进度完成并说明取舍。
3. **数据一致性**：admin 改一节课，教师端、学生端、教室安排、空教室、3D 场景、智能查询六处同步周期内一致；前端无硬编码数据副本（代码审查确认）。
4. **预约正确性**：冲突（上课/已预约/维护/过去时间）拦截率 100%，相邻时段可约，审核复检，候补递补正确。
5. **批量导入**：整班学生、整学期课表一次导入成功，错误行逐行报告，重复导入幂等，显式 ID 可导入。
6. **安全性**：无种子弱口令、教师不可自助冒用、限流验证码生效、改密旧会话失效、敏感配置不入仓、AI 通道只读。
7. **智能化**：自然语言查询准确率 ≥90%、响应 ≤5 秒、只读安全验证通过、降级可用。
8. **可用性与视觉**：新环境按 README 可构建启动；磨砂玻璃透出场景、无米黄，7 张截图确认；Web/Android/iOS 同账号数据一致，macOS 场景状态明确（实现或书面说明兜底）。

---

## 附：材料索引

- 最新 review：campus-platform-review-0ee63d6.md（上轮 18 项 P1 核实 + Batch3 新 bug + TODO 一致性）
- 上轮 review：campus-platform-review-016fd59.md（P1-1 ~ P1-18 原始定义与已修核实）
- 功能验收清单：campus-platform-feature-checklist.md（133 条）
- 论文功能体系：campus-platform-thesis-features.md（11 主类 68 功能）
- 仓库内：doc/TODO.md（Batch4/5 原文，开工先读）
