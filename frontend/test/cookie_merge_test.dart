import 'package:campus_atlas/cookie_merge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('后发请求先返回，先发请求的旧 Set-Cookie 不覆盖新会话', () {
    // 请求 1（旧会话续期）与请求 2（重新登录）并发，2 先返回
    final afterLogin = mergeSetCookies(
      current: {'campus.session': 'old'},
      stamps: {},
      requestSeq: 2,
      updates: {'campus.session': 'new'},
    );
    final afterStale = mergeSetCookies(
      current: afterLogin.cookies,
      stamps: afterLogin.stamps,
      requestSeq: 1,
      updates: {'campus.session': 'old-refreshed'},
    );
    expect(afterStale.cookies['campus.session'], 'new');
  });

  test('旧请求的删除指令不清掉新会话', () {
    final login = mergeSetCookies(
      current: {},
      stamps: {},
      requestSeq: 5,
      updates: {'campus.session': 'fresh'},
    );
    final staleLogout = mergeSetCookies(
      current: login.cookies,
      stamps: login.stamps,
      requestSeq: 4,
      updates: {'campus.session': null},
    );
    expect(staleLogout.cookies, {'campus.session': 'fresh'});
  });

  test('按 Cookie 名分别判定，旧响应里其他 Cookie 仍可写入', () {
    final login = mergeSetCookies(
      current: {},
      stamps: {},
      requestSeq: 3,
      updates: {'campus.session': 's3'},
    );
    final captcha = mergeSetCookies(
      current: login.cookies,
      stamps: login.stamps,
      requestSeq: 2,
      updates: {'campus.cid': 'c2', 'campus.session': 's2'},
    );
    expect(captcha.cookies, {'campus.session': 's3', 'campus.cid': 'c2'});
  });

  test('顺序返回时正常更新与删除', () {
    final a = mergeSetCookies(
      current: {'campus.session': 'a'},
      stamps: {'campus.session': 1},
      requestSeq: 2,
      updates: {'campus.session': 'b'},
    );
    expect(a.cookies['campus.session'], 'b');
    final b = mergeSetCookies(
      current: a.cookies,
      stamps: a.stamps,
      requestSeq: 3,
      updates: {'campus.session': null},
    );
    expect(b.cookies, isEmpty);
  });
}
