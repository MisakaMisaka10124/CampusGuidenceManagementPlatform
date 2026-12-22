using System.Collections.Concurrent;
using System.Security.Claims;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Xml.Linq;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.AspNetCore.DataProtection.KeyManagement;
using Microsoft.AspNetCore.DataProtection.Repositories;
using Microsoft.Extensions.FileProviders;

var builder = WebApplication.CreateBuilder(args);
var directory = Path.GetFullPath(Environment.GetEnvironmentVariable("CAMPUS_DATA") ?? "data");
Directory.CreateDirectory(directory);
builder.Services.AddDataProtection().AddKeyManagementOptions(o=>o.XmlRepository=new CampusKeyRepository(Path.Combine(directory,"keys")));
var db = new Store(directory, builder.Configuration);
builder.Services.AddAuthentication("campus").AddCookie("campus", o => {
    o.Cookie.Name = "campus.session";
    o.Cookie.SameSite = SameSiteMode.Lax;
    o.Cookie.HttpOnly = true;
    o.ExpireTimeSpan = TimeSpan.FromDays(30);
    o.SlidingExpiration = true;
    o.Events.OnValidatePrincipal=c=>{
        var name=c.Principal?.Identity?.Name;
        var role=db.Read(s=>s.Users.FirstOrDefault(u=>u.Name==name)?.Role);
        if(role==null)c.RejectPrincipal();
        else if(c.Principal?.IsInRole(role)!=true){
            c.ReplacePrincipal(new ClaimsPrincipal(new ClaimsIdentity([new(ClaimTypes.Name,name!),new(ClaimTypes.Role,role)],"campus")));
            c.ShouldRenew=true;
        }
        return Task.CompletedTask;
    };
    o.Events.OnRedirectToLogin = c => { c.Response.StatusCode=401; return Task.CompletedTask; };
    o.Events.OnRedirectToAccessDenied = c => { c.Response.StatusCode=403; return Task.CompletedTask; };
});
builder.Services.AddAuthorization();
var app = builder.Build();
app.Lifetime.ApplicationStopped.Register(db.Dispose);
app.UseAuthentication(); app.UseAuthorization();
app.Use(async (c,next) => {
    if(c.Request.Path.StartsWithSegments("/api")) {
        c.Response.Headers.CacheControl="no-store";
        if(c.Request.Method=="POST" && !c.Request.HasJsonContentType()) {c.Response.StatusCode=415;return;}
    }
    try { await next(); } catch (InvalidDataException e) {c.Response.StatusCode=400; await c.Response.WriteAsJsonAsync(new {error=e.Message});}
});
app.MapGet("/api/captcha", () => {
    var (id, bmpBase64) = CaptchaBank.Issue();
    return Results.Ok(new { id, image = bmpBase64 });
});
app.MapPost("/api/login", async (Credentials f,HttpContext c) => {
    if(!CaptchaBank.VerifyAndConsume(f.CaptchaId, f.CaptchaCode))
        return Results.Json(new {error="图形验证码错误或已过期，请点击验证码刷新"},statusCode:400);
    var u=db.Read(s=>s.Users.FirstOrDefault(x=>x.Name==f.Name));
    if(u==null || !u.Verify(f.Password)) return Results.Json(new {error="账号或密码有误"},statusCode:401);
    await c.SignInAsync(
        "campus",
        new ClaimsPrincipal(new ClaimsIdentity([new(ClaimTypes.Name,u.Name),new(ClaimTypes.Role,u.Role)],"campus")),
        new AuthenticationProperties { IsPersistent = true, AllowRefresh = true, ExpiresUtc = DateTimeOffset.UtcNow.AddDays(30) }
    );
    return Results.Ok();
});
app.MapPost("/api/register", async (RegisterInput f, HttpContext c) => {
    var res = db.Change(s=>{
        Store.Check(CaptchaBank.VerifyAndConsume(f.CaptchaId, f.CaptchaCode),"图形验证码错误或已过期，请点击验证码刷新");
        Store.Check(f.Name is {Length:>=2 and <=32} && f.Password is {Length:>=8 and <=128},"账号需 2 至 32 字，密码需 8 至 128 位");
        Store.Check(f.Role is "teacher" or "student","角色无效");
        Store.Text(f.RealName);
        Store.Text(f.Code);
        var phone = (f.Phone ?? "").Trim();
        Store.Check(phone.Length is >=7 and <=20, "请填写有效的手机号");
        Store.Check(!s.Users.Any(u=>u.Name==f.Name),"账号已存在");
        Store.Check(f.Role!="student" || s.Classes.Any(cl=>cl.Id==f.ClassId),"班级不存在");
        s.Users.Add(Account.Create(f.Name,f.Password,f.Role,f.RealName.Trim(),f.Code.Trim(),f.Role=="student"?f.ClassId:"",phone));
    });
    await c.SignInAsync(
        "campus",
        new ClaimsPrincipal(new ClaimsIdentity([new(ClaimTypes.Name,f.Name),new(ClaimTypes.Role,f.Role)],"campus")),
        new AuthenticationProperties { IsPersistent = true, AllowRefresh = true, ExpiresUtc = DateTimeOffset.UtcNow.AddDays(30) }
    );
    return res;
});
app.MapPost("/api/password",(PasswordChange f,HttpContext c)=>db.Change(s=>{
    var i=s.Users.FindIndex(u=>u.Name==c.User.Identity?.Name);
    Store.Check(i>=0,"账号不存在");
    Store.Check(s.Users[i].Verify(f.OldPassword ?? ""),"原密码不正确");
    Store.Check(f.NewPassword is {Length:>=8 and <=128},"新密码需 8 至 128 位");
    Store.Check(f.NewPassword!=f.OldPassword,"新密码不能与原密码相同");
    var cur=s.Users[i];
    var rehashed=Account.Create(cur.Name,f.NewPassword!,cur.Role,cur.RealName,cur.Code,cur.ClassId,cur.Phone);
    s.Users[i]=rehashed;
})).RequireAuthorization();
app.MapPost("/api/profile",(ProfileInput f,HttpContext c)=>db.Change(s=>{
    var i=s.Users.FindIndex(u=>u.Name==c.User.Identity?.Name);
    Store.Check(i>=0,"账号不存在");
    var phone=(f.Phone??"").Trim();
    Store.Check(phone.Length==0 || phone.Length is >=7 and <=20,"手机号格式无效");
    var real=string.IsNullOrWhiteSpace(f.RealName)?s.Users[i].RealName:f.RealName.Trim();
    s.Users[i]=s.Users[i] with {RealName=real, Phone=phone};
})).RequireAuthorization();
app.MapPost("/api/logout",async(HttpContext c)=>{await c.SignOutAsync("campus"); return Results.Ok();});
app.MapGet("/api/state",(HttpContext c)=> db.Read(s=>{
    var u=s.Users.FirstOrDefault(x=>x.Name==c.User.Identity?.Name);
    return new {
        accounts=c.User.IsInRole("admin")?s.Users.Select(x=>new {x.Name,x.Role,x.RealName,x.Code,x.Phone}).ToArray():[],
        user=c.User.Identity?.Name,admin=c.User.IsInRole("admin"),teacher=c.User.IsInRole("teacher"),
        role=u?.Role??"",realName=u?.RealName??"",code=u?.Code??"",classId=u?.ClassId??"",phone=u?.Phone??"",
        s.Buildings,s.Rooms,s.Courses,classes=s.Classes,
        announcements=s.Announcements.OrderByDescending(a=>a.Created).ToArray(),
        bookings=s.Bookings.Where(b=>c.User.IsInRole("admin")||b.Owner==c.User.Identity?.Name).ToArray(),
        busy=s.Bookings.Where(b=>b.Status is "待审核" or "已通过").Select(b=>new {b.Room,b.Date,b.Start,b.End,b.Status}).ToArray(),
        repairs=s.Repairs.Where(b=>c.User.IsInRole("admin")||b.Owner==c.User.Identity?.Name).ToArray(),
        maintenance=s.Repairs.Where(r=>r.Status=="处理中").Select(r=>new {r.Room,r.Building}).ToArray()
    };
}));
app.MapPost("/api/book",(BookingInput f,HttpContext c)=>db.Change(s=>{
    Store.Check(s.Rooms.Any(r=>r.Id==f.Room),"教室不存在");Store.Check(f.Date>=DateOnly.FromDateTime(DateTime.Now),"请选择今天或以后的日期");
    Store.Slot(f.Start,f.End);Store.Text(f.Purpose);
    Store.Check(!s.Conflict(f.Room,f.Date,f.Start,f.End),"该时段已占用");
    s.Bookings.Add(new(Guid.NewGuid(),f.Room,f.Date,f.Start,f.End,f.Purpose,c.User.Identity!.Name!,"待审核"));
})).RequireAuthorization();
app.MapPost("/api/repair",(RepairInput f,HttpContext c)=>db.Change(s=>{
    Store.Text(f.Note); Store.Check(s.Buildings.Any(b=>b.Id==f.Building) && (f.Room==""||s.Rooms.Any(r=>r.Id==f.Room&&r.Building==f.Building)),"位置无效");
    s.Repairs.Add(new(Guid.NewGuid(),f.Building,f.Room,f.Note,c.User.Identity!.Name!,DateTimeOffset.Now,"待处理"));
})).RequireAuthorization();
app.MapPost("/api/announce",(AnnounceInput f,HttpContext c)=>db.Change(s=>{
    Store.Text(f.Title);Store.Text(f.Body);
    s.Announcements.Add(new(Guid.NewGuid(),f.Title,f.Body,c.User.Identity!.Name!,DateTimeOffset.Now));
})).RequireAuthorization(p=>p.RequireRole("admin","teacher"));
var management=app.MapGroup("/api/admin").RequireAuthorization(p=>p.RequireRole("admin"));
management.MapPost("/role",(RoleChange f)=>db.Change(s=>{
    var i=s.Users.FindIndex(u=>u.Name==f.Name);
    Store.Check(i>=0 && f.Role is "admin" or "teacher" or "student","角色无效");
    Store.Check(f.Role=="admin" || s.Users.Any(u=>u.Role=="admin" && u.Name!=f.Name),"至少保留一名管理员");
    s.Users[i]=s.Users[i] with {Role=f.Role};
}));
management.MapPost("/class",(SchoolClass c)=>db.Change(s=>{
    Store.Check(c.Id is {Length:>=2 and <=32},"班级编号需 2 至 32 字");
    Store.Text(c.Name);Store.Text(c.Grade);Store.Text(c.Department);
    var i=s.Classes.FindIndex(x=>x.Id==c.Id);
    if(i<0)s.Classes.Add(c);else s.Classes[i]=c;
}));
management.MapPost("/booking",(Decision d)=>db.Change(s=>{
    var i=s.Bookings.FindIndex(b=>b.Id==d.Id);Store.Check(i>=0 && s.Bookings[i].Status=="待审核" && d.Status is "已通过" or "已拒绝","申请状态已变化");
    var b=s.Bookings[i]; if(d.Status=="已通过")Store.Check(!s.Conflict(b.Room,b.Date,b.Start,b.End,b.Id),"时段冲突"); s.Bookings[i]=b with {Status=d.Status};
}));
management.MapPost("/repair",(Decision d)=>db.Change(s=>{
    var i=s.Repairs.FindIndex(b=>b.Id==d.Id);Store.Check(i>=0 && ((s.Repairs[i].Status=="待处理" && d.Status=="处理中") || (s.Repairs[i].Status=="处理中"&&d.Status=="已完成")),"工单状态已变化");
    s.Repairs[i]=s.Repairs[i] with {Status=d.Status};
}));
management.MapPost("/building",(Building b)=>db.Change(s=>{
    Store.Text(b.Name);Store.Text(b.Kind);Store.Check(b.Floors is >=1 and <=99 && s.Buildings.Any(x=>x.Id==b.Id) && !s.Rooms.Any(r=>r.Building==b.Id && r.Floor>b.Floors),"请检查建筑与楼层");
    var i=s.Buildings.FindIndex(x=>x.Id==b.Id); s.Buildings[i]=s.Buildings[i] with {Name=b.Name,Kind=b.Kind,Floors=b.Floors};
}));
management.MapPost("/room",(Room r)=>db.Change(s=>{
    Store.Text(r.Name);Store.Text(r.Kind);Store.Check(r.Capacity is >0 and <=2000 && s.Buildings.Any(b=>b.Id==r.Building&&r.Floor>=1&&r.Floor<=b.Floors),"容量或楼层无效");
    Store.Check(!s.Rooms.Any(x=>x.Id!=r.Id&&x.Building==r.Building&&x.Name==r.Name),"教室编号重复");
    if(r.Id=="") s.Rooms.Add(r with {Id=Guid.NewGuid().ToString()});else {var i=s.Rooms.FindIndex(x=>x.Id==r.Id);Store.Check(i>=0,"教室不存在");s.Rooms[i]=r;}
}));
management.MapPost("/course",(Course f)=>db.Change(s=>{
    var id=f.Id??"";
    Store.Check(!string.IsNullOrWhiteSpace(f.Name)&&f.Name.Length<=300,"缺少或无效字段：课程名称 (name)");
    Store.Check(!string.IsNullOrWhiteSpace(f.Room)&&s.Rooms.Any(r=>r.Id==f.Room),"缺少或无效字段：教室 (room)");
    Store.Check(f.Day is >=1 and <=7,"缺少或无效字段：星期 (day 需为 1 至 7)");
    Store.Slot(f.Start,f.End);
    Store.Check(!string.IsNullOrWhiteSpace(f.ClassId),"缺少必填字段：班级 (classId)");
    Store.Check(s.Classes.Any(c=>c.Id==f.ClassId),$"班级不存在：{f.ClassId} (classId)");
    Store.Check(!string.IsNullOrWhiteSpace(f.Teacher)&&f.Teacher.Length<=300,"缺少必填字段：任课教师 (teacher)");
    Store.Check(!s.Courses.Any(x=>x.Id!=id && x.Room==f.Room && x.Day==f.Day && x.Start<f.End && x.End>f.Start)
     && !s.Bookings.Any(x=>x.Room==f.Room && State.Day(x.Date)==f.Day && x.Date>=DateOnly.FromDateTime(DateTime.Now) && x.Start<f.End && x.End>f.Start && x.Status is "待审核" or "已通过"),"课程时段冲突");
    var normalized=f with {Id=id==""?Guid.NewGuid().ToString():id, Name=f.Name.Trim(), ClassId=f.ClassId.Trim(), Teacher=f.Teacher.Trim()};
    if(id=="")s.Courses.Add(normalized);else {var i=s.Courses.FindIndex(x=>x.Id==id);Store.Check(i>=0,"课程不存在");s.Courses[i]=normalized;}
}));
management.MapPost("/import",(ImportInput f)=>db.Change(s=>{
 foreach(var r in f.Rooms??[]){
  Store.Text(r.Name);Store.Text(r.Kind);Store.Check(r.Capacity is >0 and <=2000 && s.Buildings.Any(b=>b.Id==r.Building&&r.Floor>=1&&r.Floor<=b.Floors),"容量或楼层无效");
  Store.Check(!s.Rooms.Any(x=>x.Id!=r.Id&&x.Building==r.Building&&x.Name==r.Name),"教室编号重复");
  if(r.Id=="") s.Rooms.Add(r with {Id=Guid.NewGuid().ToString()});else {var i=s.Rooms.FindIndex(x=>x.Id==r.Id);Store.Check(i>=0,"教室不存在");s.Rooms[i]=r;}
 }
 foreach(var c in f.Courses??[]){
  Store.Text(c.Name);Store.Slot(c.Start,c.End);Store.Check(s.Rooms.Any(r=>r.Id==c.Room)&&c.Day is >=1 and <=7,"课程信息无效");
  Store.Check(!s.Courses.Any(x=>x.Id!=c.Id && x.Room==c.Room && x.Day==c.Day && x.Start<c.End && x.End>c.Start)
   && !s.Bookings.Any(x=>x.Room==c.Room && State.Day(x.Date)==c.Day && x.Date>=DateOnly.FromDateTime(DateTime.Now) && x.Start<c.End && x.End>c.Start && x.Status is "待审核" or "已通过"),"课程时段冲突");
  if(c.Id=="")s.Courses.Add(c with {Id=Guid.NewGuid().ToString()});else {var i=s.Courses.FindIndex(x=>x.Id==c.Id);Store.Check(i>=0,"课程不存在");s.Courses[i]=c;}
 }
 foreach(var cl in f.Classes??[]){
  Store.Check(cl.Id is {Length:>=2 and <=32},"班级编号需 2 至 32 字");
  Store.Text(cl.Name);Store.Text(cl.Grade);Store.Text(cl.Department);
  var i=s.Classes.FindIndex(x=>x.Id==cl.Id);
  if(i<0)s.Classes.Add(cl);else s.Classes[i]=cl;
 }
}));
var web = Path.GetFullPath(Path.Combine(builder.Environment.ContentRootPath,"../frontend/build/web"));
if(Directory.Exists(web) && File.Exists(Path.Combine(web,"index.html"))){
 var provider=new PhysicalFileProvider(web);
 app.UseDefaultFiles(new DefaultFilesOptions{FileProvider=provider});
 var types=new Microsoft.AspNetCore.StaticFiles.FileExtensionContentTypeProvider();
 types.Mappings[".frag"]="application/octet-stream";types.Mappings[".wasm"]="application/wasm";types.Mappings[".gz"]="application/gzip";
 app.UseStaticFiles(new StaticFileOptions{FileProvider=provider,ContentTypeProvider=types,OnPrepareResponse=c=>{
  c.Context.Response.Headers.CacheControl="no-cache";
 }});
}else{
 Console.WriteLine($"[警告] 未找到前端构建产物：{web}");
 Console.WriteLine("请先在项目根目录执行：cd frontend && flutter pub get && flutter build web --no-web-resources-cdn");
 app.MapGet("/", () => Results.Content(
  "<!doctype html><html lang=\"zh-CN\"><meta charset=\"utf-8\"><title>前端尚未构建</title><body style=\"font-family:sans-serif;max-width:640px;margin:48px auto;line-height:1.7\"><h2>前端构建产物不存在</h2><p>仓库不包含 <code>frontend/build/web</code> 构建产物，请先按 README 构建前端后再重启后端：</p><pre style=\"background:#f4f4f4;padding:12px;border-radius:8px\">cd frontend\nflutter pub get\nflutter build web --no-web-resources-cdn\ncd ..\ndotnet run --project backend/Campus.csproj --urls http://localhost:5180</pre></body></html>",
  "text/html; charset=utf-8", statusCode: 503));
}
app.Run();

record RoleChange(string Name,string Role);
record Credentials(string Name,string Password,string? CaptchaId=null,string? CaptchaCode=null);
record Building(string Id,string Name,string Kind,int Floors,double X,double Z);
record Room(string Id,string Building,int Floor,string Name,int Capacity,string Kind,string Equipment);
record SchoolClass(string Id,string Name,string Grade,string Department);
record Course(string Id,string Room,int Day,int Start,int End,string Name,string ClassId,string Teacher);
record Announcement(Guid Id,string Title,string Body,string Author,DateTimeOffset Created);
record ImportInput(Room[]? Rooms, Course[]? Courses, SchoolClass[]? Classes);
record BookingInput(string Room,DateOnly Date,int Start,int End,string Purpose);
record Booking(Guid Id,string Room,DateOnly Date,int Start,int End,string Purpose,string Owner,string Status);
record RepairInput(string Building,string Room,string Note);
record Repair(Guid Id,string Building,string Room,string Note,string Owner,DateTimeOffset Created,string Status);
record Decision(Guid Id,string Status);
record RegisterInput(string Name,string Password,string Role,string RealName,string Code,string ClassId,string? Phone,string? CaptchaId=null,string? CaptchaCode=null);
record ProfileInput(string? RealName,string? Phone);
record PasswordChange(string? OldPassword,string? NewPassword);
record AnnounceInput(string Title,string Body);
record Account(string Name,string Role,string RealName,string Code,string ClassId,string Phone,string Salt,string Hash){
 public static Account Create(string n,string p,string r,string rn,string code,string cid,string phone=""){var salt=RandomNumberGenerator.GetBytes(16);return new(n,r,rn,code,cid,phone,Convert.ToBase64String(salt),Convert.ToBase64String(Derive(p,salt)));}
 static byte[] Derive(string p,byte[] salt)=>Rfc2898DeriveBytes.Pbkdf2(p,salt,120000,HashAlgorithmName.SHA256,32);
 public bool Verify(string p)=>p is {Length:<=128} && CryptographicOperations.FixedTimeEquals(Derive(p,Convert.FromBase64String(Salt)),Convert.FromBase64String(Hash));
}
class State {
 public List<Account> Users{get;set;}=[];public List<Building> Buildings{get;set;}=[];public List<Room> Rooms{get;set;}=[];public List<Course> Courses{get;set;}=[];public List<Booking> Bookings{get;set;}=[];public List<Repair> Repairs{get;set;}=[];public List<SchoolClass> Classes{get;set;}=[];public List<Announcement> Announcements{get;set;}=[];
 public static int Day(DateOnly d)=>((int)d.DayOfWeek+6)%7+1;
 public bool Conflict(string room,DateOnly date,int start,int end,Guid? skip=null)=>Courses.Any(c=>c.Room==room&&c.Day==Day(date)&&c.Start<end&&c.End>start)||Bookings.Any(b=>b.Id!=skip&&b.Room==room&&b.Date==date&&b.Start<end&&b.End>start&&b.Status is "待审核" or "已通过")||Repairs.Any(r=>r.Status=="处理中"&&(r.Room==room||(r.Room==""&&Rooms.Any(x=>x.Id==room&&x.Building==r.Building))));
}
class Store : IDisposable {
 public void Dispose()=>db.Dispose();
 readonly object gate=new(); readonly ICampusDatabase db;
 public Store(string dir, IConfiguration config){
#if DB_MYSQL
  var connStr = Environment.GetEnvironmentVariable("CAMPUS_MYSQL_CONNECTION") ?? config.GetConnectionString("MySql") ?? "";
  Console.WriteLine("[数据库] 编译期后端：MySQL");
  db = new MySqlDatabase(connStr);
#else
  Console.WriteLine($"[数据库] 编译期后端：SQLite ({Path.Combine(dir, "campus.db")})");
  db = new SqliteDatabase(Path.Combine(dir,"campus.db"));
#endif
  db.EnsureSchema();
  db.Transaction(true,()=>{
   if(db.Rows<Account>("Users").Count==0){var state=new State();Seed(state);Save(new State(),state);}
   return true;});
 }
 static void Seed(State state){ string password=Environment.GetEnvironmentVariable("CAMPUS_ADMIN_PASSWORD")??Convert.ToHexString(RandomNumberGenerator.GetBytes(9));
 if(Environment.GetEnvironmentVariable("CAMPUS_ADMIN_PASSWORD")==null)Console.WriteLine($"首次管理员 admin 密码 {password}");
 state.Users.Add(Account.Create("admin",password,"admin","系统管理员","A001","","13700137000"));
 state.Users.Add(Account.Create("teacher01","Pass12345","teacher","王老师","T001","","13800138001"));
 state.Users.Add(Account.Create("student01","Pass12345","student","张三","2023001","cs2301","13900139001"));
 state.Classes=[new("cs2301","计算机2301班","2023","计算机学院"),new("cs2302","计算机2302班","2023","计算机学院"),new("se2301","软件2301班","2023","软件学院")];
 state.Announcements.Add(new(Guid.NewGuid(),"欢迎使用校园图景","多端数据互通已开启，课表、预约与报修会在网页与移动端同步。","admin",DateTimeOffset.Now));
 state.Buildings=[new("main","中央主楼","教学",8,-23,-155),new("east","东翼教学楼","教学",5,80,-115),new("west","西翼教学楼","教学",5,-120,-190),new("arts","艺体中心","文体",3,109,318),new("dining","学生食堂","餐饮",2,201,275),new("home","学生公寓","生活",6,-88,192),new("track","田径场","运动",1,-330,-316),new("courts","篮球场","运动",1,232,484),new("cafe","小食堂","餐饮",2,-165,319),new("home3","第三公寓","生活",6,-71,357),new("home5","第五公寓","生活",6,6,469),new("bridge","白桥","交通",1,-231,0)];
 var classIds=new[]{"cs2301","cs2302","se2301"};var teachers=new[]{"王老师","李老师","张老师","刘老师","陈老师"};var seq=0;
 foreach(var b in state.Buildings){
  if(b.Kind is "教学" or "文体")for(int f=1;f<=b.Floors;f++)for(int i=1;i<=6;i++){
   var n=$"{f}0{i}";var id=b.Id+n;state.Rooms.Add(new(id,b.Id,f,n,24+12*(i%4),i%4==3?"研讨室":"多媒体教室",i%2==0?"投影仪、白板":"白板"));
   for(int d=1;d<=5;d++){var h=8+(f+i+d)%5*2;var cid=seq<75?classIds[seq/25%3]:"";var tea=seq<75?teachers[seq%5]:"教务处";state.Courses.Add(new($"{id}-{d}",id,d,h*60,h*60+90,new[]{"高等数学","大学英语","大学物理","设计基础"}[(i-1)%4],cid,tea));seq++;}
  }
  else if(b.Floors>1)for(int f=1;f<=b.Floors;f++)for(int i=1;i<=2;i++){var n=$"{f}0{i}";state.Rooms.Add(new(b.Id+n,b.Id,f,n,20,"房间","无"));}
  else state.Rooms.Add(new(b.Id+"01",b.Id,1,"01",100,"场地","无"));
 }

 }
 State Load()=>new(){Users=db.Rows<Account>("Users"), Buildings=db.Rows<Building>("Buildings"), Rooms=db.Rows<Room>("Rooms"), Courses=db.Rows<Course>("Courses"), Bookings=db.Rows<Booking>("Bookings"), Repairs=db.Rows<Repair>("Repairs"), Classes=db.Rows<SchoolClass>("Classes"), Announcements=db.Rows<Announcement>("Announcements")};
 void Save(State old,State current){
  db.Sync("Users",old.Users,current.Users); db.Sync("Buildings",old.Buildings,current.Buildings);
  db.Sync("Rooms",old.Rooms,current.Rooms);db.Sync("Courses",old.Courses,current.Courses);
  db.Sync("Bookings",old.Bookings,current.Bookings);db.Sync("Repairs",old.Repairs,current.Repairs);
  db.Sync("Classes",old.Classes,current.Classes);db.Sync("Announcements",old.Announcements,current.Announcements);
 }
 public T Read<T>(Func<State,T> read){lock(gate)return db.Transaction(false,()=>read(Load()));}
 public IResult Change(Action<State> edit){lock(gate)return db.Transaction(true,()=>{
  var old=Load();var next=new State(){Users=[..old.Users],Buildings=[..old.Buildings],Rooms=[..old.Rooms],Courses=[..old.Courses],Bookings=[..old.Bookings],Repairs=[..old.Repairs],Classes=[..old.Classes],Announcements=[..old.Announcements]};
  edit(next);Save(old,next);return Results.Ok();});}
 public static void Check(bool ok,string msg){if(!ok)throw new InvalidDataException(msg);}
 public static void Text(string v)=>Check(!string.IsNullOrWhiteSpace(v)&&v.Length<=300,"请输入 1 至 300 字");
 public static void Slot(int a,int b)=>Check(a>=0 && b<=1440 && a<b,"结束时间应晚于开始时间");
}
// Key store that only reads "key-*.xml", skipping macOS "._*" AppleDouble sidecar
// files that mounty/NTFS volumes create next to every file (they break XML parsing).
sealed class CampusKeyRepository : IXmlRepository {
 readonly string dir;
 public CampusKeyRepository(string dir){this.dir=dir;Directory.CreateDirectory(dir);}
 public IReadOnlyCollection<XElement> GetAllElements(){
  var list=new List<XElement>();
  foreach(var path in Directory.EnumerateFiles(dir,"key-*.xml")) list.Add(XElement.Load(path));
  return list;
 }
 public void StoreElement(XElement element,string friendlyName){
  var path=Path.Combine(dir,friendlyName);var tmp=path+".tmp";
  using(var s=File.Create(tmp)) element.Save(s);
  File.Move(tmp,path,true);
 }
}

static class CaptchaBank {
 const string Alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
 static readonly ConcurrentDictionary<string,(byte[] Hash,DateTimeOffset Exp)> items = new();

 static readonly Dictionary<char,string[]> Glyphs = new() {
  ['A']=["01110","10001","10001","11111","10001","10001","10001"],
  ['B']=["11110","10001","10001","11110","10001","10001","11110"],
  ['C']=["01111","10000","10000","10000","10000","10000","01111"],
  ['D']=["11110","10001","10001","10001","10001","10001","11110"],
  ['E']=["11111","10000","10000","11110","10000","10000","11111"],
  ['F']=["11111","10000","10000","11110","10000","10000","10000"],
  ['G']=["01111","10000","10000","10011","10001","10001","01111"],
  ['H']=["10001","10001","10001","11111","10001","10001","10001"],
  ['J']=["00111","00010","00010","00010","10010","10010","01100"],
  ['K']=["10001","10010","10100","11000","10100","10010","10001"],
  ['L']=["10000","10000","10000","10000","10000","10000","11111"],
  ['M']=["10001","11011","10101","10101","10001","10001","10001"],
  ['N']=["10001","11001","10101","10011","10001","10001","10001"],
  ['P']=["11110","10001","10001","11110","10000","10000","10000"],
  ['Q']=["01110","10001","10001","10001","10101","10010","01101"],
  ['R']=["11110","10001","10001","11110","10100","10010","10001"],
  ['S']=["01111","10000","10000","01110","00001","00001","11110"],
  ['T']=["11111","00100","00100","00100","00100","00100","00100"],
  ['U']=["10001","10001","10001","10001","10001","10001","01110"],
  ['V']=["10001","10001","10001","10001","10001","01010","00100"],
  ['W']=["10001","10001","10001","10101","10101","11011","10001"],
  ['X']=["10001","10001","01010","00100","01010","10001","10001"],
  ['Y']=["10001","10001","01010","00100","00100","00100","00100"],
  ['Z']=["11111","00001","00010","00100","01000","10000","11111"],
  ['2']=["01110","10001","00001","00110","01000","10000","11111"],
  ['3']=["11110","00001","00001","01110","00001","00001","11110"],
  ['4']=["00010","00110","01010","10010","11111","00010","00010"],
  ['5']=["11111","10000","11110","00001","00001","10001","01110"],
  ['6']=["01110","10000","11110","10001","10001","10001","01110"],
  ['7']=["11111","00001","00010","00100","01000","01000","01000"],
  ['8']=["01110","10001","10001","01110","10001","10001","01110"],
  ['9']=["01110","10001","10001","01111","00001","00001","01110"],
 };

 static byte[] HashCode(string s) => SHA256.HashData(Encoding.UTF8.GetBytes(s));

 public static (string Id, string BmpBase64) Issue() {
  var now = DateTimeOffset.UtcNow;
  foreach(var kv in items) if(kv.Value.Exp < now) items.TryRemove(kv.Key, out _);
  var chars = new char[4];
  for(int i=0;i<4;i++) chars[i] = Alphabet[RandomNumberGenerator.GetInt32(Alphabet.Length)];
  var code = new string(chars);
  var id = Guid.NewGuid().ToString("N");
  items[id] = (HashCode(code), now.AddMinutes(5));
  return (id, RenderBmp(code));
 }

 public static bool VerifyAndConsume(string? id, string? input) {
  if(string.IsNullOrWhiteSpace(id) || string.IsNullOrWhiteSpace(input)) return false;
  if(!items.TryRemove(id, out var entry)) return false;
  if(entry.Exp < DateTimeOffset.UtcNow) return false;
  var normalized = input.Trim().ToUpperInvariant();
  return CryptographicOperations.FixedTimeEquals(HashCode(normalized), entry.Hash);
 }

 static string RenderBmp(string code) {
  const int W = 136, H = 46;
  int rowStride = (W * 3 + 3) & ~3;
  int imgSize = rowStride * H;
  var buf = new byte[54 + imgSize];
  buf[0]=(byte)'B'; buf[1]=(byte)'M';
  BitConverter.GetBytes(buf.Length).CopyTo(buf, 2);
  BitConverter.GetBytes(54).CopyTo(buf, 10);
  BitConverter.GetBytes(40).CopyTo(buf, 14);
  BitConverter.GetBytes(W).CopyTo(buf, 18);
  BitConverter.GetBytes(H).CopyTo(buf, 22);
  BitConverter.GetBytes((short)1).CopyTo(buf, 26);
  BitConverter.GetBytes((short)24).CopyTo(buf, 28);
  BitConverter.GetBytes(imgSize).CopyTo(buf, 34);

  void SetPx(int x, int y, byte r, byte g, byte b) {
   if((uint)x >= W || (uint)y >= H) return;
   int invY = H - 1 - y;
   int o = 54 + invY * rowStride + x * 3;
   buf[o] = b; buf[o+1] = g; buf[o+2] = r;
  }

  // Soft neutral silver-white background
  for(int y=0;y<H;y++) for(int x=0;x<W;x++) {
   byte v = (byte)(243 - (y * 6 / H));
   SetPx(x, y, v, v, (byte)(v + 2));
  }

  // Subtle noise dots
  for(int n=0;n<95;n++) {
   int nx = RandomNumberGenerator.GetInt32(W), ny = RandomNumberGenerator.GetInt32(H);
   byte c = (byte)RandomNumberGenerator.GetInt32(150, 205);
   SetPx(nx, ny, c, c, c);
  }

  // 3 smooth sine interference curves
  for(int l=0;l<3;l++) {
   double phase = RandomNumberGenerator.GetInt32(0, 628) / 100.0;
   double amp = RandomNumberGenerator.GetInt32(5, 11);
   int baseY = RandomNumberGenerator.GetInt32(12, H - 12);
   byte col = (byte)RandomNumberGenerator.GetInt32(110, 165);
   for(int x=0;x<W;x++) {
    int y = baseY + (int)Math.Round(Math.Sin(x * 0.08 + phase) * amp);
    SetPx(x, y, col, col, col);
    SetPx(x, y+1, col, col, col);
   }
  }

  // Draw 4 bold jittered characters
  for(int i=0;i<code.Length;i++) {
   var rows = Glyphs[code[i]];
   int baseX = 14 + i * 29 + RandomNumberGenerator.GetInt32(-2, 3);
   int baseY = 9 + RandomNumberGenerator.GetInt32(-3, 4);
   double tilt = RandomNumberGenerator.GetInt32(-18, 19) / 100.0;
   byte ink = (byte)RandomNumberGenerator.GetInt32(20, 52);
   for(int gy=0;gy<7;gy++) for(int gx=0;gx<5;gx++) {
    if(rows[gy][gx] != '1') continue;
    for(int sy=0;sy<4;sy++) for(int sx=0;sx<4;sx++) {
     int py = baseY + gy * 4 + sy;
     int px = baseX + gx * 4 + sx + (int)Math.Round((py - 23) * tilt);
     SetPx(px, py, ink, ink, (byte)(ink + 4));
    }
   }
  }
  return Convert.ToBase64String(buf);
 }
}
