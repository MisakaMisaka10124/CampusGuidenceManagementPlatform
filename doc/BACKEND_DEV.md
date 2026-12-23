# 校园图景（CampusGuidenceManagementPlatform）后端开发文档

> 适用范围：ASP.NET Core 10 Minimal API 后端服务、编译期双数据库引擎（SQLite / MySQL）与独立 NTP 授时服务  
> 技术栈：.NET 10（C#）+ ASP.NET Core Minimal APIs + Cookie Authentication + DataProtection + SQLite（P/Invoke） / MySqlConnector

---

## 1. 目录结构与核心文件

```text
backend/
├── Campus.csproj             # .NET 10 项目文件；通过 -p:DatabaseProvider=Sqlite|MySql 在编译期切换数据库驱动
├── database.props            # 可选本地数据库配置覆盖文件
├── appsettings.json          # 基础配置（不含明文密码/连接串；MySQL 连接串通过环境变量注入）
├── ICampusDatabase.cs        # 统一数据库抽象、Record 反射序列化、ConflictDataException 约束异常定义
├── SqliteDatabase.cs         # SQLite 驱动（WAL 模式、外键强约束、自动建表与 ALTER TABLE 增量迁移）
├── MySqlDatabase.cs          # MySQL 驱动（INFORMATION_SCHEMA 增量迁移、显式 ORDER BY 排序、连接池恢复）
└── Program.cs                # 全部 HTTP API 路由、安全中间件、CampusClock（NTPv4）、MidnightNtpCalibrationWorker、State 领域逻辑与 Store 事务同步
```

---

## 2. 数据库架构与编译期双驱动

### 2.1 编译期切换数据库
- **SQLite（默认）**：
  ```bash
  dotnet build backend/Campus.csproj -p:DatabaseProvider=Sqlite
  dotnet run --project backend/Campus.csproj --urls http://localhost:5180
  ```
- **MySQL**：
  ```bash
  export CAMPUS_MYSQL_CONNECTION="Server=127.0.0.1;Port=3306;Database=campus;Uid=root;Pwd=your_password;"
  dotnet build backend/Campus.csproj -p:DatabaseProvider=MySql
  dotnet run --project backend/Campus.csproj -p:DatabaseProvider=MySql --urls http://localhost:5180
  ```

### 2.2 核心数据表（单一数据源）
| 表名 | 主键 | 说明 |
| :--- | :--- | :--- |
| `Users` | `Name` | 用户账号、PBKDF2 密码哈希、`Role`（`admin`/`teacher`/`student`/`disabled`）、`RealName`、唯一 `Code`、`ClassId`、`Phone`、`SessionVersion`、`MustChangePassword` |
| `Classes` | `Id` | 班级目录（`Id` 编辑时锁定只读防分裂） |
| `Buildings` | `Id` | 校园建筑目录与三维坐标（已规范为 `A/B/C座教学楼`、`一公寓`～`五公寓`、`艺体中心`、`学生食堂`、`小食堂`、`田径场`、`篮球场`） |
| `Rooms` | `Id` | 教室/宿舍/场馆空间，外键关联 `Buildings(Id)` |
| `Courses` | `Id` | 课程表，强关联 `Room`、`ClassId`、`TeacherId`，包含 `StartWeek`、`EndWeek`、`WeekType`（`0`=每周、`1`=仅单周、`2`=仅双周） |
| `Bookings` | `Id` | 教室预约申请（支持单次与周期批量预约，待审核 24h 超时自动释放） |
| `Waitlists` | `Id` | 满员候补队列（原预约取消/拒绝/过期或报修完工时按 FIFO 自动递补并推送通知） |
| `Repairs` | `Id` | 设施报修工单（支持 `ExpectedEnd` 预计恢复时间、`Category` 故障分类、`Urgency` 紧急程度、`PhotoData` 压缩照片、`Rating`/`Feedback` 完工满意度评价） |
| `Announcements` | `Id` | 校园公告（支持 `Pinned` 置顶、`TargetScope`/`TargetValue` 全校/年级/班级定向投放、`PublishAt`/`ExpiresAt` 定时发布与过期自动下架） |
| `EvacuationPlans` | `Id` | 应急疏散演练预案（事发建筑、场景类型、安全集结点、警戒封控半径、备注与创建人） |
| `CalendarEvents` | `Id` | 校历节假日与考试周（`kind='holiday'` 自动触发当日全校停课、释放教室并通知受影响的预约人） |
| `Notifications` | `Id` | 持久化站内通知中心（按收件人保留最近 100 条，支持单条/一键已读） |
| `Meta` | `Key` | 系统元数据：`version`、`updatedAt`、`semester.name`、`semester.startDate`、`semester.totalWeeks`、`semester.examStartWeek` |

> **ORM 铁律**：`ICampusDatabase.cs` 按 C# `record` 构造参数顺序与名称映射 SQL 列。新增或修改表字段时，必须同步更新 `SqliteDatabase.cs`、`MySqlDatabase.cs` 的建表/迁移语句以及 `Program.cs` 中对应 `record` 的构造参数。  
> **外键同步顺序与大小写兼容**：`Store.Save` 采用两阶段同步——先自底向上通过 `DeleteIds<T>` 仅删除确实移除的旧主键行（字符串主键按不区分大小写规范化匹配，避免 MySQL `_ci` 排序规则下误删），再自顶向下通过 `Sync<T>` 执行父子表更新插入，避免外键报错与冗余全表覆写。

---

## 3. 后端独立 NTP 标准时间服务（`CampusClock`）

- **启动校准**：`Program.cs` 启动阶段执行 `await CampusClock.CalibrateAsync("startup")`。
- **每日零点校准**：托管后台服务 `MidnightNtpCalibrationWorker` 每日北京时间 `00:00:00` 自动唤醒并重新校准。
- **授时层级**：
  1. **主授时**：RFC 5905 UDP 123 端口 NTPv4 协议（依次尝试 `ntp.ntsc.ac.cn`、`ntp.aliyun.com`、`ntp.tencent.com`、`time.apple.com`、`pool.ntp.org`），使用 `((t2-t1)+(t3-t4))/2` 计算时钟偏移。
  2. **次级回退**：若防火墙拦截 UDP 123，自动回退 HTTPS `HEAD` 响应头 `Date` + 半程 RTT 补偿。
  3. **离线兜底**：外网均不可达时平滑维持本地时钟，不阻塞启动。
- **后台周期巡检（`WaitlistAndMaintenanceSweepWorker`）**：启动 10 秒后及此后每 5 分钟执行一次 `SweepBackground`，在无前台请求时也能自动过期失效待审预约、标记过期候补并通知用户、在报修 `ExpectedEnd` 到期后自动递补候补队列（仅在数据有变更时落盘递增版本号）。

---

## 4. 安全机制与环境变量

- **环境变量**：
  - `CAMPUS_DATA`：SQLite 数据与 DataProtection 密钥目录（默认当前工作目录下的 `./data`，推荐显式设置为 `backend/data`）。
  - `CAMPUS_ADMIN_PASSWORD`：可选指定首次初始化管理员密码；若显式传入空/纯空白字符串，服务将直接拦截拒绝启动；未设置则随机生成 12 位高熵口令并在控制台单次打印。
  - `CAMPUS_MYSQL_CONNECTION`：MySQL 模式必填连接串。
- **鉴权与防护**：
  - 首次初始化与旧库迁移自动轮换历史弱口令，标记 `MustChangePassword = 1`。
  - 自助注册（`/api/register`）仅允许 `student` 角色，阻断教师提权；登录不存在账号执行 dummy PBKDF2 防止账号枚举。
  - `SessionVersion` 写入 Cookie Claims；登出、改密、改角色或停用账号时立即递增，旧会话秒级失效。
  - 图形验证码（`/api/captcha`）绑定 IP、客户端 Cookie 与用途（`login`/`register`），刷新即作废旧码，带全局与单 IP 上限及 `RateGuard` 限流（超限返回 `429`）。
  - 统一异常处理中间件将 `BadHttpRequestException`、`InvalidDataException`、`ConflictDataException` 规范映射为 JSON `400/409/415/500`，全站注入 `X-Content-Type-Options: nosniff`、`X-Frame-Options: SAMEORIGIN` 等安全响应头。

---

## 5. 核心 REST API 速查表

### 公开 / 基础接口
| 方法 | 路径 | 权限 | 说明 |
| :--- | :--- | :--- | :--- |
| `GET` | `/api/time` | 公开 | 返回后端 NTP 校准后的 `utcNow`、`campusNow`、`epochMs`、`offsetMs`、`source`、`lastCalibratedAt` |
| `GET` | `/api/weather` | 公开 | 15 分钟缓存的 Open-Meteo 校园实时气象与昼夜阶段代理（支持 `CAMPUS_WEATHER_LAT`/`CAMPUS_WEATHER_LON`，离线自动降级） |
| `GET` | `/api/state` | 公开（登录后返回个人/管理视图） | 单一数据源全量状态（含 `version`、`timeCalibration`、`semester`、`calendarEvents`、`buildings`、`rooms`、`courses`、`classes`、`announcements`、`bookings`、`busy`、`waitlists`、`repairs`、`maintenance`、`notifications`、`evacuationPlans`） |
| `GET` | `/api/captcha?purpose=login\|register` | 公开（限流） | 获取图形验证码（BMP Base64 + `id`） |
| `POST` | `/api/login` | 公开（限流） | 账号密码 + 图形验证码登录 |
| `POST` | `/api/register` | 公开（限流） | 在校学生自助注册并登录 |

### 登录用户接口（`RequireAuthorization`）
| 方法 | 路径 | 角色 | 说明 |
| :--- | :--- | :--- | :--- |
| `POST` | `/api/logout` | 任意已登录 | 递增 `SessionVersion` 并吊销 Cookie |
| `POST` | `/api/profile` | 任意已登录 | 修改姓名/手机号（教师改名同步刷新授课显示名） |
| `POST` | `/api/password` | 任意已登录 | 校验原密码并更新密码（吊销所有旧会话） |
| `GET` | `/api/timetable/ics` | 任意已登录 | 导出标准 RFC 5545 `.ics` 完整学期课表（按起止周与单双周展开，跳过法定节假日，支持 `?classId=`/`?teacherId=`/`?roomId=`） |
| `POST` | `/api/book` | 任意已登录 | 提交单次或按周周期预约（`repeatWeeks`: 1–12） |
| `POST` | `/api/book/cancel` | 本人 / admin | 取消预约并触发 `PromoteWaitlistForRoomDate` 自动递补 |
| `POST` | `/api/waitlist` | 任意已登录 | 房间被占时加入候补队列 |
| `POST` | `/api/waitlist/cancel` | 本人 / admin | 取消候补 |
| `POST` | `/api/repair` | 任意已登录 | 提交设施报修工单（支持故障分类、紧急程度、压缩照片；同位置存在未完成工单时返回 409 `duplicate: true` 需确认 `allowDuplicate`） |
| `POST` | `/api/repair/rate` | 提交人 / admin | 对已完成报修工单提交 1–5 星满意度评价与文字反馈 |
| `POST` | `/api/notification/read` | 任意已登录 | 单条已读（`id`）或一键全读（`all: true`） |
| `POST` | `/api/announce` | teacher / admin | 发布校园公告（支持 `pinned`、`targetScope`/`targetValue` 定向投放、`publishAt`/`expiresAt` 定时上下架）并定向推送通知 |
| `POST` | `/api/announce/update` | 作者 / admin | 编辑公告（含定向与定时字段）或切换置顶（遵循置顶上限 5 条） |
| `POST` | `/api/announce/delete` | 作者 / admin | 删除公告 |
| `POST` | `/api/evacuation/plan` | teacher / admin | 新增或更新应急疏散演练预案 |
| `POST` | `/api/evacuation/delete` | teacher / admin | 删除应急疏散演练预案 |

### 管理员接口（`/api/admin/*`，仅 `admin`）
| 方法 | 路径 | 说明 |
| :--- | :--- | :--- |
| `POST` | `/api/admin/time/calibrate` | 立即触发一次后端 NTP 标准时间校准 |
| `POST` | `/api/admin/semester` | 配置学期名称、第一周开学日（自动对齐周一）、总周数与考试周 |
| `POST` | `/api/admin/calendar` / `/calendar/delete` | 新增/编辑/删除法定节假日停课与校历事件（节假日与已有预约冲突时自动告警预约人） |
| `POST` | `/api/admin/user` / `/user/delete` / `/role` / `/user/reset-password` | 创建账号、引用检查删除账号、调整角色/停用、强制重置密码 |
| `POST` | `/api/admin/import-users` | 批量注册学生/教师（最多 500 条，自动生成高熵初始密码并返回一次性导出凭证 `exportToken`） |
| `GET` | `/api/admin/import-users/export/{token}` | 凭一次性令牌（10 分钟有效、用后即焚）下载带 `Content-Disposition: attachment` 的初始密码 CSV |
| `POST` | `/api/admin/class` / `/class/delete` | 班级增改删（新建重名/重复 `Id` 返回 409；编辑锁定 `Id`；删除校验无关联学生与课程） |
| `POST` | `/api/admin/building` / `/building/delete` | 新增（`isNew: true`）/编辑建筑资料与坐标，及带引用保护的建筑删除（存在教室或未完结报修时拦截） |
| `POST` | `/api/admin/room` / `/room/delete` | 教室增改删（删除校验无课程、无生效预约、无未完结报修） |
| `POST` | `/api/admin/course` / `/course/delete` | 课程增改删（含起止周/单双周四维冲突检测 + 师生站内通知） |
| `POST` | `/api/admin/import` | 批量导入班级、教室与课程（含起止周/单双周、幂等跳过、按班级/教师名自动分发课表与通知） |
| `POST` | `/api/admin/booking` | 审核预约（`已通过` / `已拒绝`；拒绝自动触发候补递补） |
| `POST` | `/api/admin/repair` | 处理报修（设定 `expectedEnd` 预计恢复时间或标记完成） |
