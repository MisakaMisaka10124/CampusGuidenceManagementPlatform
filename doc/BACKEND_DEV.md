# 校园数字孪生管理系统（CampusGuidenceManagementPlatform）后端开发文档

> 适用范围：ASP.NET Core 10 Minimal API 后端服务、编译期双数据库引擎（SQLite / MySQL）与独立 NTP 授时服务  
> 技术栈：.NET 10（C#）+ ASP.NET Core Minimal APIs + Cookie Authentication + DataProtection + SQLite（P/Invoke） / MySqlConnector

---

## 1. 目录结构与核心文件

```text
backend/
├── Campus.csproj             # .NET 10 项目文件；通过 -p:DatabaseProvider=Sqlite|MySql 在编译期切换数据库驱动
├── database.props            # 可选本地数据库配置覆盖文件
├── appsettings.Example.json  # 基础配置模板（appsettings.json 不入库，按需复制；禁止写入密码/连接串）
├── ApiRoutes.cs              # 唯一的网络/路由配置：NetworkConfig（默认监听 http://localhost:5180、CAMPUS_URLS、CORS 本机主机、天气接口）与 ApiRoutes（全部 /api/* 路由常量）
├── ICampusDatabase.cs           # 统一数据库抽象（含 SupportsFileSnapshot / CreateSnapshot）、Record 反射序列化、ConflictDataException 约束异常定义
├── SqliteDatabase.cs            # SQLite 驱动（WAL 模式、外键强约束、VACUUM INTO 在线热快照、自动建表与增量迁移）
├── MySqlDatabase.cs             # MySQL 驱动（库不存在时自动 CREATE DATABASE utf8mb4、INFORMATION_SCHEMA 增量迁移、Meta.Value TEXT、显式 ORDER BY 排序、连接池恢复）
├── CampusRooms.cs               # A / B / C 座教学楼真实房间表（相邻奇数门或偶数门合为一间，如「101-103」）、演示课表生成与房间迁移键
├── ReadOnlyKnowledgeService.cs  # 物理隔离纯只读 AI 知识库与教务智能分析引擎（零写库依赖、敏感字段脱敏、可选 LLM 润色自动降级）
├── CampusCli.cs                 # 给大模型用的只读「校园命令行」：白名单解析 + 在只读快照上执行 + 多轮协议（非 shell、无进程、无 SQL）
└── Program.cs                   # 全部 HTTP API 路由、安全中间件、CampusClock（NTPv4）、后台巡检、State 领域逻辑与 Store 事务同步

tests/Campus.Tests/           # xUnit 测试（预约审核、问答与只读命令、验证码、教学楼房间、网络与路径配置、利用率、公告通知等），运行：dotnet test tests/Campus.Tests/Campus.Tests.csproj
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
- **MySQL 版本要求**：需 MySQL 8.0.19 及以上（Upsert 使用 `INSERT ... AS new_row ON DUPLICATE KEY UPDATE` 行别名语法；`Users.CodeKey` 生成列 + 唯一索引保证非空学工号唯一）。所有事务使用 RepeatableRead 隔离级别，每张表带自增 `RowSeq` 列以保证读取顺序稳定。
- **切换逻辑**：`database.props` 给出默认值 `Sqlite`，`Campus.csproj` 依 `DatabaseProvider` 定义 `DB_SQLITE` / `DB_MYSQL` 编译符号并 `Compile Remove` 另一个驱动文件，非法值直接编译失败。运行期不存在双库切换或回退。
- **首次启动建库**：SQLite 在 `CAMPUS_DATA` 下自动创建 `campus.db`；MySQL 先用原连接串探测，若返回 `UnknownDatabase` 则以去掉 `Database` 的连接执行 `CREATE DATABASE IF NOT EXISTS ... utf8mb4_unicode_ci`（账号需有建库权限），之后两者都自动建表、迁移并写入种子数据。两库数据互不迁移；`VACUUM INTO` 热快照与回滚仅 SQLite（`SupportsFileSnapshot`）。

### 2.2 核心数据表（单一数据源，SQLite / MySQL 16 表同名同结构，各自由 `EnsureSchema` 建立）
| 表名 | 主键 | 说明 |
| :--- | :--- | :--- |
| `Users` | `Name` | 用户账号、PBKDF2 密码哈希、`Role`（`admin`/`dept_admin`/`maintainer`/`observer`/`teacher`/`student`/`disabled`）、`RealName`、唯一 `Code`、`ClassId`、`Phone`、`SessionVersion`、`MustChangePassword`、细粒度 `Permissions` 令牌串 |
| `Classes` | `Id` | 班级目录（`Id` 编辑时锁定只读防分裂） |
| `Buildings` | `Id` | 校园建筑目录与三维坐标（已规范为 `A/B/C座教学楼`、`一公寓`～`五公寓`、`艺体中心`、`学生食堂`、`小食堂`、`田径场`、`篮球场`） |
| `Rooms` | `Id` | 教室/宿舍/场馆空间，外键关联 `Buildings(Id)`。**教学用房**（排课、利用率、考试周规则）= 教室 / 多媒体教室 / 研讨室 / 自习室；**可预约**（`State.IsBookableRoom`）= 教学楼里的教室 / 多媒体教室 / 研讨室 / 自习室 / 图书馆，笔记本实验室按教室处理，宿舍、场地、艺体中心不可预约。预约、候补、审批通过与候补递补都校验这一口径 |
| `Courses` | `Id` | 课程表，强关联 `Room`、`ClassId`、`TeacherId`，包含 `StartWeek`、`EndWeek`、`WeekType`（`0`=每周、`1`=仅单周、`2`=仅双周） |
| `Bookings` | `Id` | 教室预约申请（支持单次与周期批量预约，待审核超时时长按动态运营配置自动释放） |
| `Waitlists` | `Id` | 满员候补队列（原预约取消/拒绝/过期或报修完工时按 FIFO 自动递补并推送通知） |
| `Repairs` | `Id` | 设施报修工单（支持 `ExpectedEnd` 预计恢复时间、`Category` 故障分类、`Urgency` 紧急程度、`PhotoData` 压缩照片、`Rating`/`Feedback` 完工满意度评价） |
| `Announcements` | `Id` | 校园公告（支持 `Pinned` 置顶、`TargetScope`/`TargetValue` 全校/年级/班级定向投放、`PublishAt`/`ExpiresAt` 定时发布与过期自动下架） |
| `EvacuationPlans` | `Id` | 应急疏散演练预案（事发建筑、场景类型、安全集结点、警戒封控半径、备注与创建人） |
| `CalendarEvents` | `Id` | 校历节假日与考试周（`kind='holiday'` 自动触发当日全校停课、释放教室并通知受影响的预约人；考试日 = `kind='exam'` 事件 ∪ 学期 `examStartWeek` 至末周，前后端同一口径） |
| `Notifications` | `Id` | 持久化站内通知中心（按收件人保留最近 100 条，支持单条/一键已读） |
| `AuditLogs` | `Id` | 关键写操作与智能问答审计日志（记录操作人、角色、动作、目标、摘要、变更前后 JSON 快照与 NTP 时间，保留最近 2000 条） |
| `SemesterArchives` | `Id` | 学期只读归档记录（归档学期名、开学日、总周数、课表/预约/报修计数、JSON 汇总与前序保护快照名） |
| `ApiKeys` | `Id` | 开放数据同步 API 密钥（仅保存前缀与 SHA-256 哈希、权限范围 `read:all`/`read:schedule`/`read:facilities`、启用状态与最近使用时间） |
| `Meta` | `Key` | 系统元数据（`Value` 均为 `TEXT`）：`version`、`updatedAt`、学期参数、动态运营配置（`ops.*`）及 `IDataProtector` 加密后的 LLM 密钥（`ops.llmApiKeyEnc`） |

> **一次性迁移键（`Meta`）**：`migration.teachingRoomsV2`（三座教学楼房间表替换，先自动快照并把被删除的旧数据另存为 `snapshots/rooms-v2-removed-*.json`）、`migration.notebookLabsAsClassroom`（笔记本实验室改为教室类型，只改类型）、`migration.announcementAuthorIdBackfilled`（公告作者 id 回填）。新库初始化直接写入新数据并标记迁移已完成。
>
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

## 4. 安全机制、只读 AI 隔离与环境变量

- **环境变量**：
  - `CAMPUS_DATA`：SQLite 数据、在线快照目录（`snapshots/`）与 DataProtection 密钥目录（默认 `./data`，推荐设置为 `backend/data`）。
  - `CAMPUS_ADMIN_PASSWORD`：可选指定首次初始化管理员密码，须同时包含英文字母和数字、不超过 128 位；若显式传入空/纯空白或不满足该规则，服务将直接拦截拒绝启动；未设置则随机生成 12 位高熵口令并在控制台单次打印。
  - `CAMPUS_MYSQL_CONNECTION`：MySQL 模式必填连接串。
  - `CAMPUS_LLM_ENDPOINT` / `CAMPUS_LLM_MODEL` / `CAMPUS_LLM_API_KEY`：可选外部大模型只读润色配置（亦可在管理员运营配置中心动态配置，经 `IDataProtector` 加密存储，接口绝不向前端回传明文密钥；未配置或超时自动降级本地规则引擎）。
  - `CAMPUS_SSO_ISSUER` / `CAMPUS_SSO_PROVIDER`：仅作为元数据回显；统一身份认证尚未实现。
  - `CAMPUS_WEB_ROOT`：Web 产物目录；未设置时依次在内容根目录和程序目录下找 `frontend/build/web`（以其中有 `index.html` 为准）。
  - `CAMPUS_REQUIRE_HTTPS` / `CAMPUS_ALLOW_HTTP`：Production 环境默认要求 HTTPS，设 `CAMPUS_ALLOW_HTTP=true` 才允许明文；`CAMPUS_REQUIRE_HTTPS=true` 强制要求。
  - `CAMPUS_CROSS_SITE_COOKIES`：前端与后端不同站点时设为 `true`（Cookie 改 `SameSite=None`）；`CAMPUS_SESSION_DAYS`：登录会话天数，默认 30，范围 1–90。
  - `CAMPUS_CORS_ORIGINS`：逗号分隔的允许来源；Development 未设置时放行 `localhost` / `127.0.0.1`。
  - `CAMPUS_TRUST_PROXY` / `CAMPUS_KNOWN_PROXIES` / `CAMPUS_KNOWN_NETWORKS`：挂在 CDN / 反向代理后面时必须设置，后端才会采信转发的真实访客 IP（Cloudflare 需让 nginx 传 `CF-Connecting-IP`）；只设 `CAMPUS_TRUST_PROXY` 时只信任本机代理。不设置则按 IP 的登录、验证码、注册限流对所有访客形同虚设。
  - `CAMPUS_URLS`：未传 `--urls` / `ASPNETCORE_URLS` 时的监听地址（默认 `http://localhost:5180`）。
  - `CAMPUS_WEATHER_LAT` / `CAMPUS_WEATHER_LON` / `CAMPUS_WEATHER_CITY`：天气坐标与城市名；管理员在「运营规则」里设置的值优先，都没有时默认哈尔滨。
- **鉴权与物理隔离**：
  - `ReadOnlyKnowledgeService` 不持有 `Store` 或 `ICampusDatabase` 引用，仅接收脱敏后的 `CampusReadOnlySnapshot`（剥离密码盐/哈希、手机号、`SessionVersion`、`ApiKeys`、`PhotoData`），并对危险 SQL/写库指令实施前置拦截与全量审计。
  - 首次初始化与旧库迁移自动轮换历史弱口令，标记 `MustChangePassword = 1`；自助注册仅允许 `student` 角色；`SessionVersion` 实现会话级即时吊销；图形验证码绑定 IP/Cookie/用途并全量限流；登录先按 IP 限流、再校验验证码，同一账号 60 秒内失败 6 次返回 429；`MustChangePassword` 账号在改密前只能访问会话、状态、授时、验证码、天气等白名单接口（覆盖所有 HTTP 方法）。
  - 用户鉴权（Cookie 校验、权限判断、改密闸门）只读取 Users 表，并在单次请求内缓存，不再整库加载。
  - 访客只读快照中教师账号替换为别名，教师姓名为空时显示「任课教师」；问答对访客不做账号匹配。
  - 天气外呼、LLM 端点等出站地址统一经 `IsPrivateAddress` 拦截内网、回环、链路本地、NAT64、组播与文档保留网段。解析结果里的内网地址会被跳过，公网地址优先走 IPv4，单个地址最多等 3 秒。`198.18.0.0/15` 不拦截，以便本机 Clash 等代理的 fake-ip 仍能访问 Open-Meteo。天气请求超时 8 秒；刷新失败时若已有上次实时读数则继续显示该读数，否则才回退离线默认。
  - 开放同步接口 `/api/open/sync/snapshot` 使用 `X-API-Key` 请求头经 SHA-256 哈希与 `CryptographicOperations.FixedTimeEquals` 常量时间比对校验，并按 IP 限流（60 秒 30 次），`LastUsed` 每 5 分钟最多写回一次。
  - 统一异常处理中间件将异常规范映射为 JSON `400/409/415/500`，全站注入安全响应头。

---

## 5. 核心 REST API 速查表

### 公开 / 基础接口
| 方法 | 路径 | 权限 | 说明 |
| :--- | :--- | :--- | :--- |
| `GET` | `/api/time` | 公开 | 返回后端 NTP 校准后的标准时间与偏差信息（`calibrated` 标明是否曾成功校准） |
| `GET` | `/api/weather` | 公开 | 15 分钟缓存的 Open-Meteo 校园实时气象与昼夜阶段代理；刷新失败时优先沿用上次实时读数，否则离线降级 |
| `GET` | `/api/state` | 公开（登录后返回个人/管理视图） | 单一数据源全量状态（通知带 `expired` 字段：预约已结束、审批人视角下已处理或记录已不存在的预约通知转入历史，不计入未读；含 `version`、`timeCalibration`、`semester`、`calendarEvents`、`buildings`、`rooms`、`courses`、`classes`、`announcements`、`bookings`、`busy`、`waitlists`、`repairs`、`maintenance`、`notifications`、`evacuationPlans`、`permissions`、`opsConfig`） |
| `GET` | `/api/captcha?purpose=login\|register` | 公开（限流） | 获取图形验证码（BMP Base64 + `id`） |
| `POST` | `/api/login` / `/api/register` | 公开（限流） | 登录与在校学生自助注册。注册姓名只能是中文或英文字母，手机号须为大陆 11 位号码，密码须同时包含英文字母和数字 |
| `GET` | `/api/open/sync/snapshot` | `X-API-Key` | 外部教务/BI 只读同步快照（按密钥 `scope` 返回教学楼/教室/班级/课表/校历） |
| `GET` / `POST` | `/api/sso/status` / `/api/sso/callback` | 公开 | 统一身份认证未实现：status 返回 `implemented=false` 与说明，callback 固定返回 501 |

### 智能问答与纯只读教务分析接口（`ReadOnlyKnowledgeService`）
| 方法 | 路径 | 权限 | 说明 |
| :--- | :--- | :--- | :--- |
| `POST` | `/api/ai/query` | 公开（按动态配置限流 + 审计） | 自然语言只读检索（空教室、教师授课、建筑设施、公告统计），配置外部 LLM 时由模型经只读白名单命令（`CampusCli.cs`）自行查询快照后作答（`mode = llm-cli`，执行的命令写入 `citations` 与审计），失败依次降级为润色、规则引擎 |
| `POST` | `/api/ai/recommend-rooms` | 公开 | 可解释多因子空教室智能推荐（容量匹配、设备齐全、连续空闲时长与楼层打分依据） |
| `POST` | `/api/ai/course-conflicts` | `admin` / `teacher` / `dept_admin` / `course:write` | 排课四类冲突（教室/教师/班级/设备）检测，自动生成最多 3 套零冲突调课方案 |
| `GET` | `/api/ai/insights` | `admin` / `teacher` / `dept_admin` / `maintainer` / `observer` / `analytics:read` | 异常预警（连续零使用教室、高峰告急、超期工单）与学期利用率优化建议（含非传感器估算声明） |

### 登录用户业务接口（`RequireAuthorization`）
| 方法 | 路径 | 角色 / 权限 | 说明 |
| :--- | :--- | :--- | :--- |
| `POST` | `/api/logout` / `/api/profile` / `/api/password` | 任意已登录 | 会话吊销、个人资料维护与强口令修改 |
| `GET` | `/api/timetable/ics` | 任意已登录 | 导出标准 RFC 5545 `.ics` 完整学期课表（自动跳过法定节假日） |
| `POST` | `/api/book` / `/api/book/cancel` | 任意已登录 / 本人或管理员 | 单次与周期预约（受动态运营规则约束，房间须在可预约范围内，否则返回「只有教室、自习室、研讨室和图书馆可以预约」）、取消预约并自动递补候补队列；已结束的预约不能再取消 |
| `POST` | `/api/waitlist` / `/api/waitlist/cancel` | 任意已登录 / 本人或管理员 | 满员候补登记与取消 |
| `POST` | `/api/repair` / `/api/repair/rate` | 任意已登录 / 提交人或管理员 | 设施报修（分类/紧急度/压缩照片/重复提醒）与完工 1–5 星满意度评价 |
| `GET` | `/api/repair/photo?id=` | 提交人 / `repair:manage` / `analytics:read` | 按需读取报修现场照片（`/api/state` 只下发 `hasPhoto`，不再携带 `PhotoData`；无权或不存在均返回 404） |
| `POST` | `/api/notification/read` | 任意已登录 | 站内通知单条/一键已读 |
| `POST` | `/api/announce` / `/update` / `/delete` | teacher / admin（或作者） | 校园公告分级定向投放、定时上下架、置顶编辑与删除；教师只能投放到本人授课的班级 |
| `POST` | `/api/evacuation/plan` / `/delete` | teacher / admin | 应急疏散演练预案增改删 |

### 管理与企业级运维接口（`/api/admin/*`）
| 方法 | 路径 | 权限 | 说明 |
| :--- | :--- | :--- | :--- |
| `POST` | `/api/admin/time/calibrate` | `admin` | 立即触发后端 NTP 标准时间校准 |
| `POST` | `/api/admin/semester` / `/calendar` / `/calendar/delete` | `admin` | 学期配置、节假日停课与校历事件增改删 |
| `POST` | `/api/admin/user` / `/user/delete` / `/role` / `/user/reset-password` / `/user/permissions` | `admin` | 账号维护、引用保护删除、密码重置与 E3 细粒度 RBAC 权限配置 |
| `POST` / `GET` | `/api/admin/import-users` / `/import-users/export/{token}` | `admin` | 批量注册师生（导入前自动创建快照、用后即焚初始密码 CSV 导出） |
| `POST` | `/api/admin/class` / `/building` / `/room` 及对应 `/delete` | `admin` | 班级、建筑与教室全权增改删（均含引用保护） |
| `POST` | `/api/admin/course` / `/course/delete` / `/import` | `admin` / `course:write`（导入仅 `admin`） | 排课增改删与批量导入分发（批量导入前自动生成快照） |
| `POST` | `/api/admin/booking` / `/api/admin/booking/batch` / `/api/admin/repair` | `admin` / `booking:approve` 或 `repair:handle` | 预约审核（拒绝自动递补候补）与报修处置 |
| `GET` | `/api/admin/analytics` / `/analytics/export` | `admin` / `analytics:read` | E1 多维统计报表 JSON 与 UTF-8 CSV 导出 |
| `GET` | `/api/admin/audit` | `admin` / `audit:read` | E2 全链路操作与智能问答审计日志检索 |
| `GET` / `POST` | `/api/admin/backups` / `/backup` / `/backup/download/{name}` / `/backup/restore` | `admin` | E4 SQLite 在线 WAL 安全热快照列表、创建、下载与事务级回滚（回滚前自动生成 `pre-restore` 保护快照；快照先复制为临时文件再迁移加载，原快照文件不被改动） |
| `GET` / `POST` | `/api/admin/archives` / `/semester/archive` | `admin` | E5 历史学期归档列表与一键封存/新学期初始化 |
| `GET` / `POST` | `/api/admin/api-keys` / `/api-key` / `/api-key/delete` | `admin` | E6 开放同步只读 API 密钥管理（明文仅签发时返回一次） |
| `GET` / `POST` | `/api/admin/config` | `admin` | E7 动态运营规则与只读 LLM 加密配置中心 |
