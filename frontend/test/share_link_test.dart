import 'package:campus_atlas/share_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final base = Uri.parse('https://campus.bang-dream.icu');

  test('三种分享都生成带路径的完整链接', () {
    expect(
      composeShareUrl(base, {'share': 'building', 'id': 'lib'}),
      'https://campus.bang-dream.icu/?share=building&id=lib',
    );
    expect(
      composeShareUrl(base, {'share': 'room', 'id': 'A-101'}),
      'https://campus.bang-dream.icu/?share=room&id=A-101',
    );
    expect(
      composeShareUrl(base, {'share': 'route', 'from': 'a', 'to': 'b'}),
      'https://campus.bang-dream.icu/?share=route&from=a&to=b',
    );
  });

  test('保留子路径与端口，丢掉原有查询和锚点', () {
    expect(
      composeShareUrl(
        Uri.parse('http://10.1.2.3:5180/campus?x=1#top'),
        {'share': 'room', 'id': 'r1'},
      ),
      'http://10.1.2.3:5180/campus/?share=room&id=r1',
    );
  });

  test('扫码结果分类', () {
    const trusted = ['https://campus.bang-dream.icu'];
    final share = classifyScan(
      ' https://campus.bang-dream.icu/?share=room&id=r1 ',
      trusted,
    );
    expect(share.kind, ScanKind.share);
    expect(share.params['id'], 'r1');
    expect(
      classifyScan('https://evil.example/?share=room&id=r1', trusted).kind,
      ScanKind.url,
    );
    expect(
      classifyScan('https://campus.bang-dream.icu/?share=hack', trusted).kind,
      ScanKind.url,
    );
    expect(classifyScan('图书馆三楼', trusted).kind, ScanKind.text);
    expect(classifyScan('mailto:a@b.c', trusted).kind, ScanKind.text);
  });
}
