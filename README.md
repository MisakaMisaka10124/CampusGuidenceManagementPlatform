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

浏览器打开 http://localhost:5180 。首次启动会创建 `backend/data/campus.db`，管理员账号 `admin` 及演示教师/学生账号（`teacher01`、`student01`）均会随机生成初始密码并在终端打印一次，首次登录强制要求修改密码。也可以在首次启动前设置不少于 8 位的 `CAMPUS_ADMIN_PASSWORD` 指定管理员初始密码。学生可在登录窗口自助注册；教师账号由管理员统一创建开通。

开发与验证使用 Flutter 3.x 和 .NET 10：
- 设置 `CAMPUS_DATA` 可更改数据库及会话密钥目录。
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

- 模型中的 12 处建筑与设施按坐标关联。173 间教室覆盖全部建筑的每一层，630 条每周课程时段是演示数据。
- 查询按指定日期、时间、楼层、容量及设备筛选。待审核预约保留时段，相邻时段可分别预约。审核通过前再次检查冲突。
- 管理员在建筑详情维护名称、用途与楼层，在教室详情编辑设备、容量、教室和每周课程。批量导入接口 `POST /api/admin/import` 接收 `{rooms:[...],courses:[...]}`，按单条校验规则逐条校验后写入。
- 开始处理报修时，对应教室或整栋建筑进入维护状态，工单完成后恢复。维护状态以当前未完成工单为准。
- 人流按区域用途与一天中的时间生成；人数、时间轴和趋势图使用同一组模拟值。路线使用手工录入的步行节点与两座桥，距离为模型平面估算。
- SQLite 使用外键、WAL、参数化语句和写事务。静态场景资源使用浏览器缓存。业务接口按请求读取数据库，界面每 30 秒同步一次。

## 场景与平台

原始 GLB、FBX 和 Blender 工程位于 `model/`。Web 端使用从 GLB 提取的几何、实例矩阵和纹理图集。旋转可拖动场景，滚轮缩放，Shift 拖动或方向键平移。浏览器未提供 WebGL 2 时切换到模型渲染的平面图。

`scripts/build_scene.py` 需要 Python 3 与 Pillow，可重建几何、纹理和实例文件。平面预览图随仓库提供。

- `frontend/lib/api.dart` 封装共享 API。浏览器使用同源会话，移动端通过独立 HTTP 客户端携带会话。
- `frontend/lib/scene/` 通过条件导出隔离 WebGL 视图。iOS、Android 工程已预置，原生端目前以可选择的建筑列表承接场景操作。
- 后续 iosbranch 与 androidbranch 可在各自工程接入原生渲染或 WebView。原生构建需使用 `--dart-define=CAMPUS_API=https://你的服务域名` 指向 HTTPS 后端。
- 界面以整幅三维校园为背景，侧栏、顶栏、内容面板与时间轴均为悬浮的磨砂半透明玻璃材质，侧栏可收起为图标条。内容区使用半透明表面。资料参见 [Apple 材质指南](https://developer.apple.com/design/human-interface-guidelines/materials) 与 [排版指南](https://developer.apple.com/design/human-interface-guidelines/typography)。

管理员可在账户菜单内调整用户角色。系统会保留至少一名管理员。
