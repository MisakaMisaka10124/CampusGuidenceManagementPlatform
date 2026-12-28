import 'package:campus_atlas/app_update.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('App update SemVer comparison & release URL guard (§1)', () {
    test('normalizeFormalReleaseVersion accepts X.Y.Z and rejects pre-releases', () {
      expect(normalizeFormalReleaseVersion('1.2.1'), '1.2.1');
      expect(normalizeFormalReleaseVersion('v1.10.2'), '1.10.2');
      expect(normalizeFormalReleaseVersion('  V2.0.0 '), '2.0.0');

      expect(normalizeFormalReleaseVersion(''), isNull);
      expect(normalizeFormalReleaseVersion('1.2'), isNull);
      expect(normalizeFormalReleaseVersion('1.2.3-beta.1'), isNull);
      expect(normalizeFormalReleaseVersion('1.2.3+123'), isNull);
      expect(normalizeFormalReleaseVersion('01.2.3'), isNull);
      expect(
        normalizeFormalReleaseVersion('1.2.3/../../evil.apk'),
        isNull,
      );
    });

    test('compareAppSemVer compares numeric segments rather than lexicographic strings', () {
      expect(compareAppSemVer('1.2.1', '1.2.2'), lessThan(0));
      expect(compareAppSemVer('1.2.9', '1.10.0'), lessThan(0));
      expect(compareAppSemVer('1.2.1+121', '1.2.1'), 0);
      expect(compareAppSemVer('1.2.1-beta.1', '1.2.1'), lessThan(0));
      expect(compareAppSemVer('1.3.0', '1.2.9'), greaterThan(0));
    });

    test('shouldPromptAppUpdate respects platform, ignored version, and next release recovery', () {
      // Newer version prompts on mobile
      expect(
        shouldPromptAppUpdate(
          currentVersion: '1.2.1',
          latestVersion: '1.2.2',
          ignoredVersion: '',
          isWeb: false,
        ),
        isTrue,
      );

      // Web never prompts
      expect(
        shouldPromptAppUpdate(
          currentVersion: '1.2.1',
          latestVersion: '1.2.2',
          ignoredVersion: '',
          isWeb: true,
        ),
        isFalse,
      );

      // Ignored version suppresses current latest, but automatically prompts again on next version
      expect(
        shouldPromptAppUpdate(
          currentVersion: '1.2.1',
          latestVersion: '1.2.2',
          ignoredVersion: '1.2.2',
          isWeb: false,
        ),
        isFalse,
      );
      expect(
        shouldPromptAppUpdate(
          currentVersion: '1.2.1',
          latestVersion: '1.2.3',
          ignoredVersion: '1.2.2',
          isWeb: false,
        ),
        isTrue,
      );

      // Pre-release tags are never pushed to formal clients
      expect(
        shouldPromptAppUpdate(
          currentVersion: '1.2.1',
          latestVersion: '1.2.2-beta.1',
          ignoredVersion: '',
          isWeb: false,
        ),
        isFalse,
      );
    });

    test('buildAndroidReleaseApkUri matches release.yml asset naming strictly', () {
      final uri = buildAndroidReleaseApkUri('v1.2.2');
      expect(
        uri?.toString(),
        'https://github.com/MisakaMisaka10124/CampusGuidenceManagementPlatform/releases/download/v1.2.2/campus-android-1.2.2-prod-release.apk',
      );
      expect(buildAndroidReleaseApkUri('1.2.2-beta.1'), isNull);
      expect(buildAndroidReleaseApkUri('https://attacker.invalid/a.apk'), isNull);
    });
  });
}
