import 'package:campus_atlas/design.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<int> swipe(WidgetTester t, Offset from, Offset delta,
      {PointerDeviceKind kind = PointerDeviceKind.touch}) async {
    var back = 0;
    await t.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: EdgeSwipeBack(
        onBack: () => back++,
        child: const SizedBox.expand(),
      ),
    ));
    final g = await t.startGesture(from, kind: kind);
    await g.moveBy(delta);
    await g.up();
    await t.pump();
    return back;
  }

  testWidgets('左缘向右滑超过阈值触发返回', (t) async {
    expect(await swipe(t, const Offset(8, 300), const Offset(120, 10)), 1);
  });

  testWidgets('非左缘起点不触发', (t) async {
    expect(await swipe(t, const Offset(200, 300), const Offset(120, 0)), 0);
  });

  testWidgets('滑动距离不足或偏竖直不触发', (t) async {
    expect(await swipe(t, const Offset(8, 300), const Offset(40, 0)), 0);
    expect(await swipe(t, const Offset(8, 300), const Offset(80, 120)), 0);
  });

  testWidgets('鼠标指针不触发', (t) async {
    expect(
      await swipe(t, const Offset(8, 300), const Offset(120, 0),
          kind: PointerDeviceKind.mouse),
      0,
    );
  });
}
