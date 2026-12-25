import 'dart:io';
import 'dart:ui' as ui;

import 'package:campus_atlas/design.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 小屏 + 键盘弹起时，弹窗里的输入框和底部按钮都要能滚到键盘上方并可点击。
/// 设置环境变量 CAMPUS_SCREENSHOT_DIR 时把各屏截图导出为 PNG，供人工查看。
void main() {
  const keyboard = 300.0;
  const screens = {
    'iphone-se': Size(375, 667),
    'android-small': Size(360, 640),
  };

  setUpAll(() async {
    final font = File('fonts/NotoSansSC-Regular.ttf');
    if (font.existsSync()) {
      final loader = FontLoader('Campus Sans')
        ..addFont(Future.value(ByteData.sublistView(font.readAsBytesSync())));
      await loader.load();
    }
  });

  testWidgets('键盘弹起时弹窗里的输入框不被重建，焦点和已输入文字都保留', (t) async {
    t.view.physicalSize = const Size(375, 667) * 2;
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);

    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          fontFamily: 'Campus Sans',
          brightness: Brightness.dark,
        ),
        home: ColoredBox(
          color: const Color(0xFF202124),
          child: GlassDialog(
            title: '报修',
            content: const Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(decoration: InputDecoration(labelText: '故障描述')),
              ],
            ),
            actions: [
              GlassButton(primary: true, text: '提交工单', onPressed: () {}),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();

    await t.tap(find.byType(TextField));
    await t.enterText(find.byType(TextField), '投影仪不亮');
    await t.pump();
    final before = t.state<EditableTextState>(find.byType(EditableText));
    expect(before.widget.focusNode.hasFocus, isTrue);

    t.view.viewInsets = const FakeViewPadding(bottom: keyboard * 2);
    await t.pumpAndSettle();

    final after = t.state<EditableTextState>(find.byType(EditableText));
    expect(identical(before, after), isTrue);
    expect(after.widget.focusNode.hasFocus, isTrue);
    expect(after.widget.controller.text, '投影仪不亮');

    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(
      t
          .state<EditableTextState>(find.byType(EditableText))
          .widget
          .focusNode
          .hasFocus,
      isTrue,
    );
  });

  for (final entry in screens.entries) {
    testWidgets('${entry.key} 键盘弹起时登录按钮可滚到可见区域并点击', (t) async {
      final size = entry.value;
      t.view.physicalSize = size * 2;
      t.view.devicePixelRatio = 2;
      t.view.viewInsets = const FakeViewPadding(bottom: keyboard * 2);
      addTearDown(t.view.reset);

      var submitted = 0;
      final shot = GlobalKey();
      await t.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Campus Sans', brightness: Brightness.dark),
        home: RepaintBoundary(
          key: shot,
          // 与 showGeneralDialog 一致：弹窗铺满整个屏幕，不像 Scaffold 那样替它扣掉键盘
          child: ColoredBox(
            color: const Color(0xFF202124),
            child: GlassDialog(
              title: '校园账户登录',
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final label in ['登录账号', '密码', '图形验证码']) ...[
                    TextField(decoration: InputDecoration(labelText: label)),
                    const SizedBox(height: 12),
                  ],
                  const SizedBox(height: 46),
                ],
              ),
              actions: [
                GlassButton(
                  primary: true,
                  text: '登录',
                  onPressed: () => submitted++,
                ),
              ],
            ),
          ),
        ),
      ));
      await t.pumpAndSettle();

      final visibleBottom = size.height - keyboard;
      await t.ensureVisible(find.text('登录').last);
      await t.pumpAndSettle();
      final rect = t.getRect(find.text('登录').last);
      expect(rect.bottom, lessThanOrEqualTo(visibleBottom));
      expect(rect.top, greaterThanOrEqualTo(0));

      await t.tap(find.text('登录').last);
      expect(submitted, 1);

      await t.showKeyboard(find.byType(TextField).last);
      await t.pumpAndSettle();
      expect(t.getRect(find.byType(TextField).last).bottom, lessThanOrEqualTo(visibleBottom));

      final dir = Platform.environment['CAMPUS_SCREENSHOT_DIR'];
      if (dir != null && dir.isNotEmpty) {
        await t.runAsync(() async {
          final boundary = shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          File('$dir/keyboard-${entry.key}.png').writeAsBytesSync(bytes!.buffer.asUint8List());
        });
      }
    });
  }
}
