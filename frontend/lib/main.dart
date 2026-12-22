import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'design.dart';
import 'scene/scene.dart';
part 'resources.dart';

void main() => runApp(
  MaterialApp(
    title: '校园图景',
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      fontFamily: 'Campus Sans',
      colorScheme: ColorScheme.fromSeed(
        seedColor: green,
        primary: green,
        surface: Colors.white,
      ),
      scaffoldBackgroundColor: bg,
      textTheme: const TextTheme(
        bodyMedium: TextStyle(fontSize: 17),
        bodyLarge: TextStyle(fontSize: 18),
        labelLarge: TextStyle(fontSize: 17),
        bodySmall: TextStyle(fontSize: 17),
        labelSmall: TextStyle(fontSize: 17),
        labelMedium: TextStyle(fontSize: 17),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xfff4f7f4),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide.none,
        ),
      ),
    ),
    home: const Campus(),
  ),
);

class Campus extends StatefulWidget {
  const Campus({super.key});
  @override
  State<Campus> createState() => _Campus();
}

const pages = ['建筑目录', '我的课表', '教室资源', '预约管理', '人流分析', '校园导航', '设施报修', '公告'];
const icons = [
  Icons.apartment_rounded,
  Icons.calendar_month_outlined,
  Icons.meeting_room_outlined,
  Icons.event_available_outlined,
  Icons.groups_outlined,
  Icons.alt_route_rounded,
  Icons.build_outlined,
  Icons.campaign_outlined,
];
String day(DateTime d) => d.toIso8601String().substring(0, 10);
String clock(int m) =>
    '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
String roleLabel(String? r) => switch (r) {
  'admin' => '管理员',
  'teacher' => '教师',
  'student' => '学生',
  _ => '访客',
};

class _Campus extends State<Campus> with SingleTickerProviderStateMixin {
  void updateView(VoidCallback update) {
    if (mounted) setState(update);
  }

  final api = CampusApi();
  RowData? data;
  String error = '',
      selected = '',
      query = '',
      category = '全部',
      roomBuilding = '',
      roomQuery = '',
      roomDevice = '',
      routeA = 'main',
      routeB = 'arts';
  int page = 0,
      hour = DateTime.now().hour,
      start = 540,
      end = 660,
      capacity = 0,
      floor = 0,
      focus = 0;
  DateTime date = DateTime.now();
  bool heat = false, onlyFree = false, sidebarOpen = true;
  Timer? timer, syncTimer;
  int requestVersion = 0;
  final scaffold = GlobalKey<ScaffoldState>();
  late final AnimationController reveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 680),
    value: 0,
  );
  Offset revealCenter = Offset.zero;
  List<RowData> rows(String k) => List<RowData>.from(data?[k] ?? []);
  bool get admin => data?['admin'] == true;
  bool get teacher => data?['teacher'] == true;
  List<RowData> get classes => rows('classes');
  String className(String id) {
    final c = classes.firstWhere((c) => c['id'] == id, orElse: () => {});
    return c['name'] ?? id;
  }
  String get displayName {
    final user = data?['user'];
    if (user == null) return '访客';
    final real = (data?['realName'] as String?) ?? '';
    return '${roleLabel(data?['role'])} · ${real.isNotEmpty ? real : user}';
  }
  List<RowData> get buildings => rows('buildings');
  List<RowData> get rooms => rows('rooms');
  RowData building(String id) =>
      buildings.firstWhere((b) => b['id'] == id, orElse: () => {});
  String buildingName(String id) => building(id)['name'] ?? id;
  String roomName(String id) {
    final r = rooms.firstWhere((r) => r['id'] == id, orElse: () => {});
    return r.isEmpty ? '整栋建筑' : '${buildingName(r['building'])} · ${r['name']}';
  }

  @override
  void initState() {
    super.initState();
    refresh();
    syncTimer = Timer.periodic(const Duration(seconds: 30), (_) => refresh());
  }

  @override
  void dispose() {
    timer?.cancel();
    syncTimer?.cancel();
    reveal.dispose();
    api.client.close();
    super.dispose();
  }

  Future<void> refresh() async {
    final version = ++requestVersion;
    try {
      final fresh = await api.state();
      if (mounted && version == requestVersion)
        setState(() {
          data = fresh;
          error = '';
        });
    } catch (e) {
      if (mounted && version == requestVersion)
        setState(() => error = '校园服务连接失败');
    }
  }

  void message(String s) {
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s), behavior: SnackBarBehavior.floating),
      );
  }

  Future<bool> submit(String path, RowData body) async {
    try {
      await api.send(path, body);
      await refresh();
      return true;
    } catch (e) {
      message(e.toString().replaceFirst('Exception: ', ''));
      return false;
    }
  }

  void go(int p, {Offset? from}) {
    if (p == page) return;
    timer?.cancel();
    timer = null;
    if (from != null) revealCenter = from;
    if (p == 0) {
      reveal.reverse().whenComplete(() {
        if (mounted) setState(() => page = 0);
      });
    } else {
      setState(() {
        page = p;
        heat = p == 5;
      });
      reveal.forward(from: 0);
    }
  }

  void choose(String id, {bool locate = false}) {
    setState(() {
      selected = id;
      if (locate) focus++;
    });
  }

  int people(RowData b, int h) {
    final peak =
        {
          '教学': 10,
          '生活': 21,
          '餐饮': 12,
          '运动': 17,
          '文体': 16,
          '交通': 8,
        }[b['kind']] ??
        14;
    return (50 +
            (b['x'] + 430) * .14 +
            520 * math.exp(-math.pow((h - peak) / 3.1, 2)))
        .round();
  }

  String status(RowData r, DateTime d, int a, int e) {
    if (rows('maintenance').any(
      (x) =>
          x['building'] == r['building'] &&
          (x['room'] == '' || x['room'] == r['id']),
    ))
      return '维护中';
    bool overlap(RowData x) =>
        x['room'] == r['id'] && x['start'] < e && x['end'] > a;
    if (rows('courses').any((x) => x['day'] == d.weekday && overlap(x)))
      return '上课';
    if (rows('busy').any((x) => x['date'] == day(d) && overlap(x)))
      return '已预约';
    return '空闲';
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 800;
    return AnimatedBuilder(
      animation: reveal,
      builder: (context, _) {
        final t = Curves.easeInOutCubic.transform(reveal.value);
        final size = MediaQuery.sizeOf(context);
        final maxR = math.sqrt(
          size.width * size.width + size.height * size.height,
        );
        return Scaffold(
          key: scaffold,
          drawer: narrow ? Drawer(child: navList()) : null,
          body: Stack(
            children: [
              Positioned.fill(child: scene()),
              Positioned.fill(child: modelOverlay(narrow)),
              if (page != 0)
                Positioned.fill(
                  child: ClipPath(
                    clipper: _CircleClipper(revealCenter, t * maxR),
                    child: contentPage(narrow),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget scene() => CampusScene(
    config: {
      'buildings': [
        for (final b in buildings) {...b, 'people': people(b, hour)},
      ],
      'selected': selected,
      'hour': hour,
      'heat': heat,
      'focus': focus,
      'route': page == 6 ? routePoints() : [],
    },
    onEvent: (e) {
      if (e['kind'] == 'select') {
        choose(e['id']);
        if (page == 0 || page == 5) buildingDetails(building(e['id']));
      }
      if (e['kind'] == 'layer') setState(() => heat = e['heat']);
    },
  );

  Widget modelOverlay(bool narrow) {
    final navW = sidebarOpen ? 240.0 : 60.0;
    return Stack(
      children: [
        if (narrow)
          Align(
            alignment: Alignment.bottomCenter,
            child: Glass(
              bottomNav(),
              radius: 24,
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            ),
          )
        else
          Positioned(
            top: 16,
            left: 16,
            bottom: 16,
            width: navW,
            child: navDock(),
          ),
        Positioned(
          top: 16,
          left: narrow ? 16 : navW + 32,
          right: 64,
          child: IgnorePointer(child: metricChips()),
        ),
        Positioned(top: 16, right: 16, child: accountChip()),
        Positioned(
          bottom: narrow ? 86 : 16,
          left: narrow ? 16 : navW + 32,
          right: narrow ? 16 : 88,
          child: Row(
            children: [
              Glass(
                TextButton.icon(
                  onPressed: () => setState(() => heat = !heat),
                  icon: Icon(heat ? Icons.thermostat : Icons.layers_outlined),
                  label: Text(heat ? '关闭热力' : '人流热力'),
                ),
                radius: 16,
              ),
              if (heat) ...[
                const SizedBox(width: 8),
                Expanded(child: Glass(timeline(), radius: 16)),
              ],
            ],
          ),
        ),
        Positioned(
          bottom: narrow ? 88 : 18,
          right: 16,
          child: footer(),
        ),
      ],
    );
  }

  Widget metricChips() {
    final now = DateTime.now(), m = now.hour * 60 + now.minute;
    final free = rooms.where((r) => status(r, now, m, m + 1) == '空闲').length;
    final items = [
      (buildings.length, '建筑', Icons.apartment_rounded),
      (rooms.length, '教室', Icons.meeting_room_outlined),
      (free, '空闲', Icons.door_sliding_outlined),
      (
        buildings.fold<int>(0, (v, b) => v + people(b, hour)),
        '人数',
        Icons.groups_outlined,
      ),
    ];
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: [
        for (final it in items)
          Glass(
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(it.$3, size: 18, color: green),
                  const SizedBox(width: 7),
                  label('${it.$1}', size: 17, weight: FontWeight.w700),
                  const SizedBox(width: 4),
                  label(it.$2, size: 12, color: muted),
                ],
              ),
            ),
            radius: 16,
          ),
      ],
    );
  }

  Widget accountChip() => Glass(
    IconButton(
      tooltip: displayName,
      onPressed: account,
      icon: Icon(
        data?['user'] == null ? Icons.person_outline : Icons.account_circle,
        color: green,
      ),
    ),
    radius: 16,
  );

  Widget footer() => label(
    '© 2026 校园图景 · 制作：校园图景团队 · ICP备案：京ICP备2026XXXXXX号',
    color: muted,
    size: 11,
  );

  Widget navDock() {
    if (!sidebarOpen)
      return Glass(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: '展开菜单',
                onPressed: () => setState(() => sidebarOpen = true),
                icon: const Icon(Icons.menu_open),
              ),
              const SizedBox(height: 4),
              for (int i = 0; i < pages.length; i++)
                IconButton(
                  tooltip: pages[i],
                  onPressed: () => go(i + 1),
                  icon: Icon(icons[i], color: page == i + 1 ? green : muted),
                ),
            ],
          ),
        ),
      );
    return Glass(
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                tooltip: '收起菜单',
                onPressed: () => setState(() => sidebarOpen = false),
                icon: const Icon(Icons.menu_open),
              ),
            ),
            Expanded(child: navList()),
          ],
        ),
      ),
    );
  }

  Widget navList() => Column(
    children: [
      for (int i = 0; i < pages.length; i++) navItem(i),
      const Spacer(),
      const Divider(color: line),
      ListTile(
        leading: const Icon(Icons.person_outline),
        title: label(displayName),
        onTap: account,
      ),
    ],
  );

  Widget navItem(int i) {
    final p = i + 1;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: page == p ? const Color(0x73d3e6da) : Colors.transparent,
        borderRadius: BorderRadius.circular(13),
        child: InkWell(
          onTapDown: (d) => revealCenter = d.globalPosition,
          onTap: () {
            if (scaffold.currentState?.isDrawerOpen == true) Navigator.pop(context);
            go(p);
          },
          borderRadius: BorderRadius.circular(13),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Icon(icons[i], color: page == p ? green : muted),
                const SizedBox(width: 12),
                Expanded(
                  child: label(
                    pages[i],
                    color: page == p ? green : ink,
                    weight: page == p ? FontWeight.bold : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget bottomNav() => SizedBox(
    height: 62,
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (int i = 0; i < pages.length; i++)
            InkWell(
              onTapDown: (d) => revealCenter = d.globalPosition,
              onTap: () => go(i + 1),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icons[i], size: 22, color: page == i + 1 ? green : muted),
                    const SizedBox(height: 3),
                    Text(
                      pages[i],
                      style: TextStyle(
                        fontSize: 10,
                        color: page == i + 1 ? green : muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Widget contentPage(bool narrow) => Container(
    color: bg,
    child: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              narrow ? 12 : 24,
              10,
              narrow ? 12 : 24,
              8,
            ),
            child: Row(
              children: [
                IconButton(
                  tooltip: '返回',
                  onPressed: () => go(0),
                  icon: const Icon(Icons.close),
                ),
                const SizedBox(width: 4),
                Icon(icons[page - 1], color: muted),
                const SizedBox(width: 10),
                Expanded(
                  child: label(
                    pages[page - 1],
                    size: 24,
                    weight: FontWeight.w700,
                  ),
                ),
                TextButton.icon(
                  onPressed: () => setState(() => heat = !heat),
                  icon: Icon(heat ? Icons.thermostat : Icons.layers_outlined),
                  label: Text(heat ? '退出热力' : '人流热力'),
                ),
              ],
            ),
          ),
          Expanded(
            child: data == null || error.isNotEmpty
                ? Center(
                    child: error.isEmpty
                        ? const CircularProgressIndicator()
                        : TextButton(
                            onPressed: refresh,
                            child: Text('$error · 重试'),
                          ),
                  )
                : ListView(
                    key: ValueKey(page),
                    padding: EdgeInsets.fromLTRB(
                      narrow ? 12 : 24,
                      8,
                      narrow ? 12 : 24,
                      8,
                    ),
                    children: [
                      switch (page) {
                        1 => buildingPanel(),
                        2 => timetablePage(),
                        3 => resourcePage(),
                        4 => bookingsPage(),
                        5 => flowPage(),
                        6 => navigationPage(),
                        7 => repairsPage(),
                        _ => announcementsPage(),
                      },
                    ],
                  ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Center(child: footer()),
          ),
        ],
      ),
    ),
  );
  Widget section(String title, Widget child, {Widget? action}) => Container(
    decoration: panel(),
    padding: const EdgeInsets.all(20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: label(title, size: 22, weight: FontWeight.bold)),
            ?action,
          ],
        ),
        const SizedBox(height: 14),
        child,
      ],
    ),
  );
  Widget overview() {
    final now = DateTime.now(), m = now.hour * 60 + now.minute;
    final free = rooms.where((r) => status(r, now, m, m + 1) == '空闲').length;
    final metrics = [
      ('校园建筑', buildings.length, '栋', Icons.apartment_rounded),
      ('教学空间', rooms.length, '间', Icons.chair_alt_outlined),
      ('当前空闲', free, '间', Icons.door_sliding_outlined),
      (
        '模拟人数',
        buildings.fold<int>(0, (v, b) => v + people(b, hour)),
        '人',
        Icons.groups_outlined,
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (c, l) {
            final n = l.maxWidth > 760 ? 4 : 2;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (int i = 0; i < 4; i++)
                  Container(
                    width: (l.maxWidth - 12 * (n - 1)) / n,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    decoration: panel(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              metrics[i].$4,
                              color: [
                                green,
                                const Color(0xff6073a3),
                                const Color(0xff59966c),
                                const Color(0xffac764b),
                              ][i],
                              size: 23,
                            ),
                            const SizedBox(width: 8),
                            Expanded(child: label(metrics[i].$1, color: muted)),
                          ],
                        ),
                        const SizedBox(height: 7),
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.end,
                          spacing: 6,
                          children: [
                            label(
                              '${metrics[i].$2}',
                              size: 33,
                              weight: FontWeight.w700,
                            ),
                            label(metrics[i].$3, color: muted),
                          ],
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        buildingPanel(),
      ],
    );
  }

  Widget timeline() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Row(
      children: [
        IconButton(
          tooltip: timer == null ? '播放' : '暂停',
          onPressed: () {
            if (timer != null) {
              timer!.cancel();
              setState(() => timer = null);
            } else {
              setState(
                () => timer = Timer.periodic(
                  const Duration(milliseconds: 1200),
                  (_) => setState(() => hour = (hour + 1) % 24),
                ),
              );
            }
          },
          icon: Icon(timer == null ? Icons.play_arrow : Icons.pause),
        ),
        label(clock(hour * 60)),
        Expanded(
          child: Slider(
            value: hour.toDouble(),
            min: 0,
            max: 23,
            divisions: 23,
            semanticFormatterCallback: (v) => '${v.round()}时',
            onChanged: (v) => setState(() => hour = v.round()),
          ),
        ),
      ],
    ),
  );
  Widget buildingPanel() {
    final matches = buildings
        .where(
          (b) =>
              b['name'].contains(query) &&
              (category == '全部' || b['kind'] == category),
        )
        .toList();
    return section(
      '建筑目录',
      Column(
        children: [
          TextField(
            onChanged: (v) => setState(() => query = v),
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: '搜索建筑',
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 46,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final v in ['全部', '教学', '生活', '餐饮', '文体', '运动', '交通'])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(v),
                      selected: category == v,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => category = v),
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            height: 320,
            child: matches.isEmpty
                ? Center(child: label('没有匹配的建筑'))
                : ListView.separated(
                    itemCount: matches.length,
                    separatorBuilder: (_, __) =>
                        const Divider(height: 1, color: line),
                    itemBuilder: (c, i) {
                      final b = matches[i];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Container(
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: const Color(0xffedf3ec),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Icon(switch (b['kind']) {
                            '餐饮' => Icons.restaurant_outlined,
                            '生活' => Icons.bed_outlined,
                            '运动' => Icons.sports_soccer,
                            _ => Icons.apartment,
                          }, color: green),
                        ),
                        title: label(b['name']),
                        subtitle: label(b['kind'], color: muted),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          choose(b['id'], locate: true);
                          buildingDetails(b);
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  void buildingDetails(RowData b) {
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(b['name']),
        content: label(
          '${b['kind']} · ${b['floors']} 层' +
              (heat ? '\n${clock(hour * 60)} 模拟人数 ${people(b, hour)} 人' : ''),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('关闭'),
          ),
          if (admin)
            TextButton(
              onPressed: () {
                Navigator.pop(c);
                editBuilding(b);
              },
              child: const Text('编辑'),
            ),
          FilledButton(
            onPressed: () {
              Navigator.pop(c);
              roomBuilding = b['id'];
              floor = 0;
              roomQuery = '';
              onlyFree = false;
              go(3);
            },
            child: const Text('查看教室'),
          ),
        ],
      ),
    );
  }

  Widget flowPage() => Column(
    children: [
      section(
        '全天人数趋势',
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            label('全校 · 模拟数据', color: muted),
            const SizedBox(height: 12),
            SizedBox(
              height: 110,
              child: CustomPaint(
                painter: _Trend([
                  for (int h = 0; h < 24; h++)
                    buildings.fold<int>(0, (n, b) => n + people(b, h)),
                ], hour),
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final h in [0, 6, 12, 18, 23])
                  label(clock(h * 60), color: muted),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      section(
        '区域人数',
        Column(
          children: [
            label('模拟数据 · ${clock(hour * 60)}', color: muted),
            for (final b in buildings)
              bar(b['name'], people(b, hour), 700, '人'),
          ],
        ),
      ),
    ],
  );
  Widget bar(String name, int value, int max, String unit) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      children: [
        SizedBox(width: 106, child: label(name)),
        Expanded(
          child: LinearProgressIndicator(
            value: (value / math.max(1, max)).clamp(0, 1),
            minHeight: 10,
            borderRadius: BorderRadius.circular(8),
            color: green,
            backgroundColor: const Color(0xffe4ede4),
          ),
        ),
        const SizedBox(width: 10),
        label('$value $unit'),
      ],
    ),
  );
  List<List<num>> routePoints() {
    if (routeA == routeB) return [];
    final a = building(routeA), b = building(routeB);
    if (a.isEmpty || b.isEmpty) return [];
    // A manually recorded walking network anchored to both bridges in the model.
    const nodes = <List<num>>[
      [-158, -218],
      [-20, -219],
      [111, -131],
      [-221, -38],
      [-232, 26],
      [14, 34],
      [41, 103],
      [-104, 150],
      [70, 173],
      [-139, 290],
      [78, 283],
      [206, 326],
      [-68, 426],
      [91, 465],
      [230, 454],
    ];
    const edges = [
      [0, 1],
      [1, 2],
      [0, 3],
      [3, 4],
      [1, 5],
      [2, 5],
      [5, 6],
      [4, 7],
      [6, 8],
      [7, 8],
      [7, 9],
      [8, 10],
      [9, 10],
      [10, 11],
      [9, 12],
      [10, 13],
      [12, 13],
      [11, 14],
      [13, 14],
    ];
    double dist(List<num> x, List<num> y) =>
        math.sqrt(math.pow(x[0] - y[0], 2) + math.pow(x[1] - y[1], 2));
    int nearest(List<num> p) => List.generate(
      nodes.length,
      (i) => i,
    ).reduce((i, j) => dist(nodes[i], p) < dist(nodes[j], p) ? i : j);
    final origin = <num>[a['x'], a['z']], destination = <num>[b['x'], b['z']];
    final first = nearest(origin),
        last = nearest(destination),
        remaining = Set.of(List.generate(nodes.length, (i) => i)),
        cost = List.filled(nodes.length, double.infinity),
        previous = <int, int>{};
    cost[first] = 0;
    while (remaining.isNotEmpty) {
      final here = remaining.reduce((i, j) => cost[i] < cost[j] ? i : j);
      remaining.remove(here);
      if (here == last) break;
      for (final pair in edges.where((e) => e.contains(here))) {
        final next = pair[0] == here ? pair[1] : pair[0];
        final newCost = cost[here] + dist(nodes[here], nodes[next]);
        if (newCost < cost[next]) {
          cost[next] = newCost;
          previous[next] = here;
        }
      }
    }
    final path = [last];
    while (path.last != first) {
      path.add(previous[path.last]!);
    }
    return [origin, ...path.reversed.map((i) => nodes[i]), destination];
  }

  Widget navigationPage() {
    final pts = routePoints();
    double distance = 0;
    for (int i = 1; i < pts.length; i++) {
      distance += math.sqrt(
        math.pow(pts[i][0] - pts[i - 1][0], 2) +
            math.pow(pts[i][1] - pts[i - 1][1], 2),
      );
    }
    return Column(
      children: [
        section(
          '路线',
          Wrap(
            spacing: 16,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              drop('起点', routeA, {
                for (final b in buildings)
                  b['id'] as String: b['name'] as String,
              }, (s) => setState(() => routeA = s)),
              drop('终点', routeB, {
                for (final b in buildings)
                  b['id'] as String: b['name'] as String,
              }, (s) => setState(() => routeB = s)),
              label(pts.isEmpty ? '起点与终点相同' : '示意路线 · 约 ${distance.round()} 米'),
            ],
          ),
        ),
      ],
    );
  }

  Widget drop(
    String title,
    String value,
    Map<String, String> choices,
    ValueChanged<String> change,
  ) => Semantics(
    label: title,
    child: DropdownButton<String>(
      value: choices.containsKey(value) ? value : null,
      hint: Text(title),
      items: choices.entries
          .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
          .toList(),
      onChanged: (s) {
        if (s != null) change(s);
      },
    ),
  );
}

class _Trend extends CustomPainter {
  final List<int> values;
  final int hour;
  _Trend(this.values, this.hour);
  @override
  void paint(Canvas canvas, Size size) {
    final max = values.reduce(math.max);
    final points = [
      for (int i = 0; i < values.length; i++)
        Offset(
          i * size.width / (values.length - 1),
          size.height - 10 - (size.height - 20) * values[i] / max,
        ),
    ];
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      Path.from(path)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close(),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x66538471), Color(0x08538471)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = green
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(points[hour], 6, Paint()..color = green);
  }

  @override
  bool shouldRepaint(_Trend old) => true;
}

class _CircleClipper extends CustomClipper<Path> {
  final Offset center;
  final double radius;
  _CircleClipper(this.center, this.radius);
  @override
  Path getClip(Size size) =>
      Path()..addOval(Rect.fromCircle(center: center, radius: radius));
  @override
  bool shouldReclip(_CircleClipper old) =>
      old.center != center || old.radius != radius;
}
