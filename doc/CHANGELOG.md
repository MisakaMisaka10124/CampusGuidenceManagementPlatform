# 更新日志（CHANGELOG）

本项目按批次推进，以下记录已实施的里程碑更新。

---

## [v1.2.5 / 下一轮完整更新（Stage 0–6 全部闭环：更新推送、完整鉴权、全流程与治理补全）] 2026-12-29

> 本轮更新严格遵守「**数据来源单一性（H1）**」与「**最小改动**」原则，所有阶段均同步覆盖 SQLite / MySQL 双库、后端领域与接口、前端三端（Web / Android / iOS）闭环以及自动化单元测试（代码级验证，未做真机验证）。

### Stage 0–6 全面业务、权限与 UI 深度 Review 修复
- **AI 只读引擎与主业务口径 100% 对齐（B8 / B9 / A26 / C22）**：
  - `RoRepair` 增补 `ImpactScope` 字段，`ToReadOnlySnapshot` 改用 `IsRepairCurrentlyOrFutureActive` 覆盖全阻断工单态（已接单/处理中/已挂起/已重开）；
  - `ReadOnlyKnowledgeService.IsRoomUnderMaintenance` 对齐主库 `IsRoomInMaintenanceOverlap`：`ImpactScope == "none"` 不阻断推荐/排课，`ImpactScope == "building"` 封锁整栋所有房间，超期工单按 B8 不静默解封；
  - `RecurringBookingClash` 与 `room-schedule` 补全 `需补充说明 / 待确认递补` 占用态，`RecurringMaintenanceClash` 传入完整 `[start, end]` 时段；
  - 考试周内按座自习室（`!IsExamReservedRoom`）不再误报“教学教室统一用于考场”，访客课程副标题无教师名时不再出现尾部多余分隔点 ` · `。
- **后端权限与公告催读兜底加固**：
  - `POST /api/waitlist/confirm`、`POST /api/repair/rate`、`POST /api/announce` 显式加注 `observer` 只读拦截，防止角色降级或直调绕过；
  - `POST /api/announce/action` 的 `remind` 动作补齐旧公告无 `AnnouncementAudiences` 时的 `ResolveAnnouncementAudience` 回退，与 `readStats` 口径完全一致。
- **前端 UI 交互、异步竞态与窄屏布局修复**：
  - 离线天气 `condition == "unknown"` 时 3D 场景安全回落为 `'clear'`，且手动同步提示清晰显示「气象服务离线（暂无法获取实时温度）」；
  - `openNotificationsModal` 与 `_openAnnouncementEditor` 补齐递增请求序号（`fetchSeq` / `previewSeq`）与 `modalContext.mounted` 保护，避免快速切换标签/受众竞态及关闭弹窗后 `setState` 异常；通知中心点击 `targetPage == 'profile'` 可直接展开个人资料卡；
  - 修复窄屏下操作日志弹窗（`openAuditLogsModal`）与开放密钥签发弹窗（`openOpenSyncSsoModal`）可能发生的水平溢出；批量导入课表「差异预览」同步支持 JSON 数组 `[...]` 并在修改开学日期确认后校验 `c.mounted`；
  - **第二轮深查补强**：
    - `POST /api/admin/import-users` 存量更新（`updateExisting`）补齐教师改名同步 `ApplyUserRealNameProjection`、仅变更院系归属时更新 `AccountDepartments` 并重算 `SyncPresetPermissionGrants`、以及同批次学工号重号防碰撞校验；
    - 预约原地改期转自动通过（`BookUpdate`）与学期归档清空/结算（`AdminSemesterArchive`）同事务消解旧预约/候补待办红点，MySQL 模式归档响应与审计正确回显逻辑备份文件名；
    - 报修重开（`RepairAction` `reopen`）清空旧 `CompletedAt / ConfirmedAt / ConfirmedBy` 状态并向原处理人/负责维修专员生成待办通知；
    - `/api/open/sync/snapshot` 每次成功调用准确累计 `UseCount`（5 分钟频控审计日志），对有效密钥遭 IP 白名单/过期拦截补记 `apikey.sync_denied` 安全审计；
    - 前端 `isMaintenanceActiveDuring` 对齐后端 B8 超期不静默解封，导航目的楼整栋封控提醒改读全员可见的 `maintenance` 通道，按座自习室详情页在维护/上课态正确显示「维护暂停 / 课程占用」而非误报「已满」；
  - 新增回归单测 `ReviewFix_AiReadOnlySnapshotMatchesRepairImpactScopeOverdueAndExamStudyRoom`，后端单测 **183/183**、前端单测 **54/54**、SQLite/MySQL `-warnaserror`、三端 `flutter analyze` 与 Web 编译及本地隔离 HTTP 联调冒烟检查全通过。

### Stage 6：导入治理、审计归档、AI 安全边界与体验收尾（C12–C28）
- **批量导入差异预览、原子模式与幽灵课清理（C12–C14）**：`POST /api/admin/import` 新增 `previewOnly`（只读差异预览，不写库、不建快照、不发通知）、`atomic`（整批原子校验，任一行失败即中止）、`fullSyncCourses`（全表同步清理覆盖班级中缺失的幽灵课程并入审计与通知），批量课表通知走 10 分钟窗口聚合；`POST /api/admin/import-users` 新增 `previewOnly` 差异预览与 `updateExisting` 存量学生/教师资料更新（沿用原密码，不破坏激活凭证）。
- **快照元数据与 MySQL 逻辑备份保护（C15–C16）**：SQLite 快照改为独立 `snapshot-meta.json` 元数据标记 `manual/auto` 分类保留（不再仅靠文件名猜测）；MySQL 模式执行批量导入与学期归档前自动导出 `snapshots/mysql-pre-*.json` 逻辑备份，导出失败直接中止高危操作。
- **真·学期归档与考试周配置（C17）**：`SemesterArchives.SummaryJson` 完整封存课表快照、校历事件、考试周起始周与统计指标；归档弹窗补齐「考试周起始周」输入框与校验。
- **分层审计保留与分页查阅（C18）**：`RecordAudit` 实施分层保留（高危安全/管理审计独立保留 5,000 条、业务 3,000 条、AI 问答 1,500 条），杜绝常规查询冲掉关键安全审计；`GET /api/admin/audit` 支持 `page/pageSize` 服务端分页，前端日志弹窗接入总条数与「加载更多」分页浏览。
- **运营规则乐观锁（C19）**：`Meta["ops.configVersion"]` 跟踪配置版本，`POST /api/admin/config` 校验 `expectedConfigVersion`，多管理员并发修改时返回 `409 Conflict` 防止静默覆盖。
- **AI 答案事实核验、来源标注与外发披露（C20–C21）**：`ReadOnlyKnowledgeService` 新增 `ValidateLlmAnswerAgainstFacts`（拦截安全违禁词或与本地规则条目矛盾的幻觉结论并自动回退）、返回 `answerSource / outboundLlmUsed / outboundDisclosure / validated`；新增 `localOnly` 开关允许用户强制仅用本地只读规则引擎，启用外部大模型时前端显式披露外发端点。
- **严格访客隐私边界（C22）**：`GET /api/state` 与 `ToReadOnlySnapshot` 对未登录访客彻底剥离教师清单与课程教师姓名（保留教室占用与课程时段），杜绝通过公开状态重构教师个人课表。
- **开放同步 API 密钥治理（C26）**：SQLite / MySQL `ApiKeys` 表增量新增 `ExpiresAt / AllowedIps / UseCount`；默认最小权限收窄为 `read:facilities`（有效期默认 90 天，支持 IP 白名单）；`/api/open/sync/snapshot` 强校验过期（`401`）与 IP 白名单（`403`），累计调用次数并记入 `apikey.sync` 审计。
- **目录删除影响预览（C27）**：`AdminClassDelete / AdminBuildingDelete / AdminRoomDelete` 支持 `previewOnly: true` 返回关联依赖明细与停用替代建议，前端删除确认框实时展示影响计数并在有阻断依赖时提前提示。
- **前端体验与安全透明度（C23–C25 / C28）**：
  - 全局搜索新增「班级」检索入口、显示总匹配数、类别筛选胶囊与「展开剩余结果」；
  - 应急疏散评估合并当日已通过预约 `attendeeCount`、明确标注「非实时传感器理论估算」，并展示集结点额定容量、负载百分比与超 85% 分流预警；
  - 离线天气无历史实时读数时诚实返回无温度离线态（不再伪造晴朗 22°C）；手动覆盖昼夜/气象增加 30 分钟自动到期计时与一键恢复按钮；
  - 校园步行导航新增「无障碍优先」选项、室外入口至室内电梯引导文案，以及目的地建筑整栋级维修封控提醒。
- **单测**：新增 `Stage6GovernanceAndClosureTests.cs`，全量后端单测 182/182 通过，前端单测 54/54 通过。

### Stage 5：公告受众合一与统一通知中心（§8.6–§8.9 / B14–B25 / A27）
- **双库表与迁移**：SQLite / MySQL `Announcements` 增量扩展 `TargetsJson / Status / AudienceCount / NotifiedAt / PinScope / PinExpiresAt / RequireConfirm / Version`；`Notifications` 增量扩展 `RefType / RefId / DedupKey / IsTodo / ResolvedAt / ReadAt / ExpiresAt / Priority`；新增 `AnnouncementAudiences`、`AnnouncementReads`、`NotificationPreferences` 三张表。迁移前自动生成 SQLite 快照与 JSON 逻辑备份；存量 `all` 公告迁为 `allLoggedIn`（未登录访客仅可见 `public`），补建受众快照并回填历史通知终态 `ResolvedAt`。
- **公告可见性 = 通知受众唯一口径**：后端统一收口至 `MatchesAnnouncementTargets` / `CanViewAnnouncement` / `ResolveAnnouncementAudience`，删除“非学生一律可见定向公告”旧逻辑——维修专员、观察员、外院教师及外院管理员不再看到无关班级/院系公告（列表隐藏、直链详情返回 `404`）；班主任恒在班级/年级/院系受众集合内，保证「可见受众 = 预览人数 = 实际发送人数」。
- **发布校验、置顶分池与已读回执**：年级目标改为严格校验在册 `SchoolClass.Grade` 去重值（禁止自由文本）；发布前强制受众预览并拦截零受众目标；定时公告到点复核受众非零（显式 `scheduled` 停机超 1 天亦不漏发）；置顶分池（`global` 上限 5 / `department` 上限 3 / `class` 上限 2，默认 7 天最长 30 天到期自动取消）；详情已读与「确认收到」独立于通知已读存储，支持按班级分组未读统计与 2 小时限频催读；编辑支持变更说明通知原受众，下架/删除同步将未读通知改文案为「该公告已撤回」并清除未读角标。
- **统一通知入口与待办自动消红点**：新增唯一生成入口 `Notify(...)`，取消“每人 100 条截断删最旧”（150+ 条未读/未解决通知永久保留，仅清已读且已解决超 90 天历史）；普通报修新单 10 分钟窗口聚合、`critical`（紧急）立即单独到达；预约审核/取消/过期、候补确认/放弃/取消/过期、他人认领/派单/完工/确认/取消/驳回报修、公告撤回/下架均同事务自动写 `ResolvedAt` 消红点；新增个人 5 类别×渠道偏好与免打扰设置（`critical` 不可屏蔽，未接外部推送前诚实表述为「站内通知」）；`GET /api/notification/list` 严格仅返本人通知。
- **新增接口与前端 UI**：新增 `POST /api/announce/action`、`GET /api/notification/list`、`GET/POST /api/notification/preference`；公告页升级范围徽标、详情弹窗、确认收到、已读统计与催读、下架操作、年级下拉、实时受众预览与 `public` 二次确认；通知中心弹窗升级「待办 / 全部」分页与类别筛选及偏好设置弹窗。
- **单测**：新增 `Stage5AnnouncementAndNotificationTests.cs`（覆盖 §8.9 ①–⑩ 全部断言），后端单测总计 178/178 通过，前端单测 54/54 通过。

### Stage 4：报修专员范围路由、原子认领锁单、9 态状态机与评价闭环（§8.4 / D3 / B1–B13）
- **双库表与迁移**：`Repairs` 增量扩展 `AssigneeId / AcceptedAt / StartedAt / CompletedAt / ConfirmedAt / ConfirmedBy / ImpactScope / StatusReason / RatingSource / RatingReply / RatingReplyBy / RatingReplyAt / Version` 13 列；新增 `RepairEvents`、`RepairMessages`、`RepairFollowers`、`RepairPhotos` 四张表；迁移前自动快照与 JSON 备份，存量未完结工单不静默认领。
- **工种 ∪ 楼栋范围隔离与原子锁单**：`CanManageRepair` 按 `repairCategory ∪ building` 判定（配置范围授权后自动撤除 `preset@global`）；`accept` 认领原子锁单，并发抢单返回 `409` 并提示当前处理人；严格禁止自报自修（B4）；支持管理员派单（`dispatch`）、转派（`transfer`）与退回工单池（`return_pool`，重新触发范围路由）；无匹配专员时升级通知系统管理员并标【未路由】。
- **9 态状态机、影响粒度与超期升级**：落地 `待处理 / 已接单 / 处理中 / 已挂起 / 待验收 / 已完成 / 已驳回 / 已取消 / 已重开` 完整状态机与事件时间线；`ImpactScope` 支持 `none / room / building` 三档精准封锁；超预计恢复时间不静默解封，提醒处理人并在超期 4 小时后升级通知管理员；待验收满 72 小时自动确认验收。
- **分级可见、防刷单与评价闭环**：报修人手机号在接单前隐藏、仅锁定处理人与管理员在终态 7 天内可见；支持同位置重复报修一键关注联动（B11）与 5 次/小时提交频控（B13）；评价仅限报修人本人（7 天内可改，取消默认 5 星预选，禁止管理员代评），支持处理人回应与管理员作废重评；新增 `POST /api/repair/action` 与范围校验 `GET /api/repair/photo`。
- **前端工作台**：报修页升级维修专员三视图工作台（「待认领 / 我的工单 / 全部」）、个人维修绩效统计弹窗、全链路操作弹窗（接单/开工/延期/挂起/恢复/完工/转派/退单/验收/重开/评价与回应）以及留言板、附加现场照片与状态时间线弹窗。
- **单测**：新增 `Stage4RepairWorkflowTests.cs`（173/173 通过）。

### Stage 3：预约按座/独占容量模型、审核闭环与候补确认窗口（A1–A30 / H3 / H4）
- **双库表与迁移**：`Rooms` 增量新增 `BookingMode`（图书馆 `west101` 200 座与全部自习室为 `seat` 按座并发，教室/多媒体教室/研讨室为 `exclusive` 独占包场）；`Bookings` 新增 `AttendeeCount / ReviewReason / ReviewedBy / ReviewedAt / CheckedInAt`；`Waitlists` 新增 `AttendeeCount / OfferedUntil / SkipReason`；新增 `BookingEvents`（统一状态机事件表，H4）与 `BookingTemplates`（服务端个人预约模板持久化，A25）。迁移前自动快照并豁免存量已通过预约的爽约追溯。
- **统一可用性引擎（H3）**：后端 `EvaluateRoomAvailability` 与只读知识库 `ReadOnlyKnowledgeService.cs` 严格共口径；考试周收归独占教学教室作考场，同时保持按座图书馆与全部自习室开放（A21）。
- **动态 TTL、多维配额、签到爽约与审核闭环**：待审有效期按开场距离动态计算（A1/A2）；落地未来预约数、待审单元数、周累计时长与单日房间数配额及 30 天爽约冷却阶梯（A3/A7）；新增 `POST /api/book/update` 支持原地改期、签到、提前结束释放与催审；审核拒绝/退回补充/撤销已通过均要求理由并记录审计与事件（A10–A12）；排课/校历/维修优先权自动退回冲突待审预约（A18/A19）；`.ics` 导出合并个人有效预约与候补（A30）。
- **候补确认窗口与非阻塞顺延**：新增 `POST /api/waitlist/confirm`，空位释放进入限时「待确认递补」窗口，队首超配额或冲突时保留排位并透明顺延下一位（A14–A16），确认后自动取消同时间其他房间重叠候补。
- **前端 UI**：预约/找房接入按座剩余座位数与独占徽标、人数填写、状态筛选胶囊、预约全生命周期事件时间线弹窗、原地改期/签到/提前结束/催审、候补确认与放弃、服务端模板管理与完整运营规则参数配置。
- **单测**：新增 `Stage3BookingCapacityTests.cs`（169/169 通过）。

### Stage 2：四参 PermissionGrant 鉴权、院系范围隔离、双人确认与账号全生命周期（§2 / §8.2–§8.3 / C1–C11 / D1）
- **双库表与迁移**：新增 `PermissionGrants`（18 项权限注册表，支持 `global / department / class / building / repairCategory` 范围、`Deny` 优先、到期时间与提前 3 天续期提醒）、`PendingAdminActions`（高危操作双人确认单）、`StudentRosters`（新生学籍花名册）、`RegistrationReviews`（注册身份核验审核）、`CredentialIssues`（临时口令发放台账）、`UserSessions`（多设备会话台账）、`ProfileChangeRequests`（姓名更正申请）。`Users.Permissions` 彻底退役并物化迁移至 `PermissionGrants`（迁移前快照 + 逐账号有效权限比对）。
- **四参鉴权与职责边界**：全链路切换为 `HasPermission(account, permission, scopeType, scopeId, now)`；两院系管理员在课表、预约、账号、公告、导入跨院拦截上严格隔离；无院系 `dept_admin` 强制只读待分配提示；`observer` 真只读拦截全部写接口；自助注册接入学籍比对自动通过或进入 `pending` 核验队列；支持单设备踢下线与全端登出、两级删除（先停用/归档，管理员二次确认物理删除）与姓名更正审批。
- **单测**：新增 `Stage2PermissionGrantsTests.cs`。

### Stage 1：院系建制、账号状态与角色解耦、班主任职责关系（C5 / D1 / D2 / §8.5）
- **双库表与迁移**：新增 `Departments` 与 `AccountDepartments`；`Classes` 新增 `DepartmentId / HeadTeacherId / Active`；`Users` 新增 `Status`（`pending / active / disabled / rejected / archived`）与 `DisableReason / DisabledAt`，彻底与 `Role` 解耦（停用不再覆盖角色或清空班级）。自由文本院系执行九步归一化迁移，未确认项归入 `unassigned` 并入治理报告。
- **班主任职责推导**：新增 `IsHeadTeacherOf(account, classId)` 与 `GET /api/teacher/my-classes`；班主任不进角色列表，由任命关系直接获得查看本班学生名单与联系方式（入审计）、发布本班公告、接收本班定向公告与协助核验权限，与任课关系解耦；改角色为非教师前拦截提示先解除任命。
- **新增接口与前端 UI**：新增 `POST /api/admin/department`、`POST /api/admin/user/status`（带影响预览）、教师「我的班级」页、班级编辑班主任选择器与院系管理弹窗。
- **单测**：新增 `Stage1OrgAndStatusTests.cs`。

### Stage 0：快照回滚安全域隔离与 App 版本更新推送（§1 / C15）
- **快照安全域隔离（C15）**：SQLite 快照回滚严格仅恢复业务数据表，强制保留当前运行库的安全域状态（账号密码哈希、`Status`、`SessionVersion`、`PermissionGrants`、`UserSessions`、`ApiKeys`、`AuditLogs` 与 LLM 加密密钥），并明示回滚影响说明。
- **App 版本更新推送（§1）**：`GET /api/session` 新增 `latestAppVersion` 与账号启动状态；Android / iOS 原生壳在 `cn.campusatlas/build` 通道暴露 `appVersion`；前端新增 [app_update.dart](file:///Users/misaka/vsproject/CampusGuidenceManagementPlatform/frontend/lib/app_update.dart) 语义化版本比对、忽略本版策略与磨砂更新提示弹窗（Android 直链 Release APK、iOS 跳转 Releases 页）；修复登出后页面索引越界问题。
- **单测**：新增 `Stage0SnapshotAndVersionTests.cs` 与前端 `app_update_test.dart`。

---

## [v1.2.1 / 弹窗输入与布局修复] 2026-12-26

### 前端问题修复
- 弹窗输入：iOS、Android 与 Web 上弹窗里的输入框点不动、点后键盘抽搐收起的问题。原因有三：键盘弹起时 `GlassDialog` 换了滚动子节点，输入框被重建而丢焦点，现在内容始终是第一个子节点，键盘升降只追加或移走尾部按钮；手机上的三维场景视图（iOS `UiKitView`、Android `AndroidView`）与 iOS 原生玻璃层被点到时会抢走焦点，现在都包在 `ExcludeFocus` 里；`PointerInterceptor` 在 iOS 上会在子树下铺一层全屏原生视图，点输入框时触摸落到它身上，现在只在 Web 上启用（`interceptScenePointers`）。
- 弹窗玻璃：弹窗与选项弹层不再在其下垫 iOS 原生玻璃视图（`nativeIosGlass: false`）。
- 面板标题栏：「发布公告」「找空教室」「新增建筑」等按钮不再悬在标题栏中间而是贴右边缘（标题占剩余宽度，按钮最宽占 60%）；窄屏（面板宽度小于 560）时按钮移到标题下方。新增公共组件 `SectionHeading`。
- 预约模板：「常用预约模板」改为纵向整行卡片，「一键发起」与删除按钮始终在卡片内，标题与副标题单行省略，不再溢出。新增公共组件 `BookingTemplateTile`。

### 测试
- 新增键盘弹起时输入框不被重建、焦点与已输入文字保留的组件测试；新增 `section_layout_test.dart`，覆盖宽屏按钮贴右、窄屏按钮在标题下方、320 与 375 宽度下模板卡片不溢出。

## [v1.2.0 / 三轮残留修复与账号资料规范] 2026-12-25
- 天气：本机代理把 Open-Meteo 解析到 `198.18.0.0/15` 时不再被当成内网拦截；出站连接跳过内网地址、优先 IPv4，单个地址最多等 3 秒，避免服务器上 IPv6 不通时整次请求超时后落到离线默认。请求总超时改为 8 秒；刷新失败时继续显示上次实时温度。应答里没有温度字段时不再用 22°C 冒充实时值。
- 账号资料：姓名只能是中文或英文字母；手机号须为大陆 11 位号码；密码须同时包含英文字母和数字，其余字符不限制。注册、改密、改资料、创建账号与批量导入同一口径。

### 前端问题修复
- 会话：Web 端登录先等在途的待吊销登出结束，旧登出响应不再清掉新会话。
- 三维场景：收起或清空全局搜索时复位悬停暂停；登出时撤下疏散推演覆盖层。
- 预约：找房和教室目录按后端口径排除考试周的教学教室（图书馆照常，管理员豁免），日期选择与提交按提前天数上限拦截；默认时段随时间滚到下一个半点；预约、创建账号、教室与课程表单被拒后带着已填内容重开；候补用途上限 260。
- 预约模板：按房间、时段与用途去重，标题按字符截断，可逐个删除；管理员也能看到并使用。
- 授时：已校准时后端时间漂移改为带往返补偿的重新校准，不再把传输延迟写进偏移。
- 扫码与报修照片：相册扫码让系统先缩小图片，HEIC 识别失败给出提示；报修选图读取或压缩失败时提示原因。
- 其他：分享路线走不通时提示失效；点公告通知定位到该公告；校历事件名称上限统一 100；运营配置清空天气经纬度后回到默认坐标。

- 残留修复：待吊销登出先等在途登录结束；搜索词删空时复位悬停暂停；教室日程弹窗与搜索徽标接入考试周和提前天数规则；候补表单被拒后带着用途重开；会话失效或换号时也撤下疏散覆盖层。
- 第二轮残留：Web 多窗口下登录与待吊销登出互相避让，旧登出不再清掉另一窗口的新会话；搜索结果层因只剩空格或窗口变窄被移除时复位悬停暂停；预约/候补因时段状态变化被拦下时保留用途草稿；疏散推演激活前复检账号与权限，被收回权限时撤下覆盖层。
- 第三轮残留：跨窗口登录/登出标记按请求分键、只清自己的，等待和发送前续期，新鲜期长于请求超时，多窗口并发登录或慢网络下旧登出不再清掉新会话。

### 后端问题修复
- 通知：预约审批和报修待办同时通知管理员与对应权限持有者；候补过期通知可跳转到该候补；编辑公告只给新增受众补发；报修转为处理中时提醒受影响的预约人和候补人；改学期（含导入改学期起点）复检后通知预约人，导入响应带上复检提示。
- 预约规则：非管理员审核人不能审核自己的预约；房间因改类型、建筑或建筑用途不再可预约时，仍有待审或已生效预约就拒绝修改，候补随之失效并通知。
- 公告置顶：未下架的定时置顶计入 5 条上限，到点时置顶已满则按普通公告发布。
- 快照与导入：快照列表显示 60 份；课表/教室导入有变更才建快照，SQLite 快照失败则中止导入；回滚保留当前 LLM 密钥状态，并在写入前补跑数据迁移。
- 账号：只调整学生班级不再踢下线。
- 授时：启动和零点校准失败后按 5、15、60 分钟退避重试。
- 智能问答：班级「下周」课表按目标周过滤；本周/下周课表跳过假期当天；排课替代方案不排进考试周；考试周空教室推荐保留图书馆；超出预约提前天数的推荐返回空并说明最晚日期。
- 残留修复：账号导入先预检、有新增才建快照，SQLite 快照失败则中止；学期/校历复检发现预约与课程冲突时通知预约人；排课替代方案不传结束周时也截至考试周前一周，起始周已在考试周内时明确提示；批量导入把教室改成不开放预约时同样检查占用并让候补失效，有占用则该行回退并记为失败。
- 第二轮残留：删除校历事件后复检同样通知课程冲突的预约人；替代方案带上收窄后的起止周，采纳时按方案周次排课；导入前试跑的教室行与正式导入同走占用保护，不再白建快照或整批误中止。
- 第三轮残留：替代方案收窄后的周次内没有匹配的单/双周时不再生成方案，改为在冲突里说明原因，避免采纳时才报错。

### 原生与发布流水线修复
- 发布流水线：`key.properties` 把非 ASCII 写成 `\uXXXX`；Release 已存在时先更新标题、说明和草稿状态并清掉旧资产再上传；并发组加 `queue: max`；构建号改为提交数 × 100000 + 运行序号。
- 残留修复：`key.properties` 不再去掉密码首尾空白，空格写成 `\u0020` 原样保留；最近的发布 tag 不在本次提交历史里时拒绝发布，防止从旧提交补发导致构建号倒退。
- 第二轮残留：构建号检查改为逐个比对全部已发布 tag 并跳过本次 tag，用注释 tag 从旧提交补发同样会被拒绝。
- 图标脚本：分支 worktree 存在时同时写入两个分支的原生图标目录，找不到时提示手动同步。
- iOS 分支：场景 WebView 主框架 HTTP 状态码不低于 400 时报加载失败；Xcode 构建未传入 `CAMPUS_ENV` 且不是 dev 配置时拒绝构建。
- iOS 与 Android 分支：场景发出 ready 并稳定 30 秒后才清零崩溃重载计数。

## [v1.1.4 / 报修照片与网页三维场景] 2026-12-25
- 报修照片：App 端（iOS / Android）支持拍照或从相册选图，压缩规则与网页端一致（长边 800 起逐档缩小，JPEG 质量 72 / 50，不超过 300000 字符）；相机或相册权限被拒时提示去系统设置打开。新增 `photo_compress.dart` 与单元测试。
- `iosbranch` 相机与相册权限说明补上报修用途。
- 网页三维场景：iframe 改为经整数编号交给视图工厂，修复 `creationParams` 无法编码导致的场景整块空白。

## [v1.1.3 / 实测问题与 186 条小问题修复] 2026-12-24

### 实测问题
- 预约范围：只有教学楼里的教室、自习室、研讨室和图书馆可以预约，笔记本实验室按教室处理（老库一次性迁移只改类型）；教室目录不可预约的房间标「不开放预约」。
- 键盘：弹窗在键盘弹起时贴着键盘上沿并按剩余高度收缩，底部按钮随内容滚动；窄屏浮层与小窗扣掉键盘高度。
- 文案：去掉说明性小字和 AI 腔确认语，小字统一为 footnote 字号；问答回答不再出现内部编号、命令和查询过程。

### 扫码与分享
- 分享二维码改为带路径的完整链接；手机「更多」加扫描二维码（拍照与相册），电脑左侧栏加上传图片识别，扫到本系统分享链接直接在应用内打开。
- `iosbranch` 加相机与相册权限说明，`androidbranch` 加 `CAMERA` 权限。

### 后端
- 预约与候补、审批递补、只读查询、公告与审计、报修、快照与归档、验证码与登录限流等一批边界问题（详见提交记录）。

### 前端
- 会话与授时：登录登出以服务端应答为准，登出按访客白名单重建视图；午夜校准、并发校准与后端未校准时的处理。
- 组件、玻璃、二维码、导航与三维场景：选项定位、同值不回调、长文字省略；路线与疏散签名、手势与片头、资源请求超时；场景资源版本 `v=18`。
- 主界面：格式化函数容错、默认时段按校园时间、全局搜索排序与定位、浮层与页面切换、维护状态口径、建筑目录与通知中心。
- 资源页：预约审核、报修、课表、公告、课程编辑按权限显示；表单范围校验与失败后带着已填内容重开；用户、班级、教室按 id 读最新数据。
- 工作台：删除前确认；学期、导入、运营配置、接口密钥逐项校验；有统计或日志权限的账号也能进入工作台；排课冲突补周次控件并标记过期结果；备份回滚后按登出清理；学期归档默认值按当前学期推导。

### 原生壳、流水线与脚本
- 三维场景：原生 WebView 加载失败、渲染进程反复崩溃时回报 Dart 显示重试，25 秒未就绪也提示；Android 渲染进程重建设上限并退避，`loadUrl` 可换端口与 iOS 一致；iOS 加载成功后清零重载计数；两端通道每次调用都回复。
- iOS 玻璃组：同 key 换类型移除旧视图、按钮样式不变不重设、命中测试按层级逆序并检查范围；`RunnerTests` 补真实测试；`LocalSigning.xcconfig.example` 改为 dev Bundle ID，`build_ios.sh` 清理残留的 `ActiveEnv.xcconfig`。
- Android Gradle：多 flavor 一起打包时跳过环境检查并提示、profile 纳入检查、重复 define 取最后一个；干净克隆缺 `local.properties` 时给出提示；堆降到 4G，wrapper 带 SHA-256 校验和；`gradlew` 加可执行位。
- 发布流水线：所选环境缺后端地址直接拒绝（prod 不再退回 staging）；发布前自己跑前端与后端测试；签名 secret 校验齐全并转义；产物缺失报错，重跑覆盖上传；冒烟测试更稳；Flutter / .NET 版本统一在 `.github/tool-versions.env`；构建号改为「提交数 × 100 + 运行序号末两位」。
- 同步与校验脚本：不再把 main 上被忽略的构建产物同步到分支；多目标参数报错，dry-run 遇脏工作区告警；校验比对符号链接与空目录并报告误提交的 `.DS_Store`。
- 资源脚本：`build_scene.py` 校验 GLB 结构与着色器材质约定、天空盒缺失报错、整目录原子替换；`make_app_icon.py` 按 `Contents.json` 补齐并清理图标。
- 仓库：忽略 iOS 签名材料，`data/` 只忽略仓库根与后端旁，新增 `.gitattributes` 固定脚本换行。
- 版本号改为 `1.1.3+113`；文档补扫码、角色权限、原生壳在分支改与验证等说明。

### 文档与仓库
- 更新前端、后端开发文档：补 `share_link` / `announcement_scope` / `booking_template_store` / `cookie_merge` / `glass_shapes` 模块与 `test/` 目录；键盘弹窗、工作台入口、分享与扫码、场景加载失败重试、版本与构建号、测试命令；后端补 `CampusRooms.cs`、测试项目、可预约范围与房间迁移键、代理与 HTTPS 等环境变量、通知 `expired` 字段。
- 按项目所有者决定删除 `doc/TODO.md`，文档中不再引用。

### 说明
- 以上只做代码级验证（analyze / 单测 / 构建；iOS RunnerTests 只编译通过，本机没有模拟器运行时未实际运行），未做真机验证。
- Web 端摄像头扫码用到的识别库从 CDN 加载；Android 拒绝相机权限后没有跳转系统设置的按钮。
- 后端不接受未知权限标识，权限弹窗遇到旧标识只提示，不能原样保留。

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
