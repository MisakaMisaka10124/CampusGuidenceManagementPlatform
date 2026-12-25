import 'package:campus_atlas/design.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 面板标题栏按钮贴右端，常用预约模板在窄屏不溢出。
void main() {
  Future<void> pumpIn(WidgetTester t, double width, Widget child) async {
    t.view.physicalSize = Size(width, 800) * 2;
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [child],
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('宽屏标题栏的操作按钮贴在右端', (t) async {
    await pumpIn(
      t,
      1024,
      SectionHeading(
        title: '公告管理',
        action: GlassButton(
          primary: true,
          compact: true,
          icon: Icons.add_rounded,
          text: '发布公告',
          onPressed: () {},
        ),
      ),
    );
    final heading = t.getRect(find.byType(SectionHeading));
    final button = t.getRect(find.byType(GlassButton));
    expect(heading.right - button.right, lessThan(1));
    expect(button.left, greaterThan(heading.center.dx + 100));
  });

  testWidgets('窄屏标题栏的操作按钮换到标题下方', (t) async {
    await pumpIn(
      t,
      375,
      SectionHeading(
        title: '建筑目录',
        action: GlassButton(
          primary: true,
          compact: true,
          text: '新增建筑',
          onPressed: () {},
        ),
      ),
    );
    final title = t.getRect(find.byType(BuilderText));
    expect(t.getRect(find.byType(GlassButton)).top, greaterThan(title.bottom));
  });

  for (final width in [320.0, 375.0]) {
    testWidgets('${width.toInt()} 宽时预约模板的「一键发起」和删除按钮都在卡片内', (t) async {
      await pumpIn(
        t,
        width,
        BookingTemplateTile(
          title: '研讨自习预约（一个很长很长的模板名称）',
          subtitle: 'A座教学楼 · 101-103 · 14:00-16:00',
          onLaunch: () {},
          onDelete: () {},
        ),
      );
      expect(t.takeException(), isNull);
      final card = t.getRect(find.byType(BookingTemplateTile));
      final launch = t.getRect(find.byType(GlassButton));
      final delete = t.getRect(find.byType(IconButton));
      expect(launch.right, lessThanOrEqualTo(card.right));
      expect(delete.right, lessThanOrEqualTo(card.right));
      expect(delete.left, greaterThanOrEqualTo(launch.right - 0.5));
    });
  }
}
