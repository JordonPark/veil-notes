import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:local_auth/local_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_notes/main.dart';

void main() {
  testWidgets('인증 전에는 편집기와 공유 버튼을 표시하지 않는다', (tester) async {
    await tester.pumpWidget(const CupertinoApp(home: Vault()));
    expect(find.text('생체 인증으로 시작'), findsOneWidget);
    expect(find.byType(CupertinoTextField), findsNothing);
    expect(find.text('전체 공유'), findsNothing);
  });
  test('iPhone Duo는 지문 인증을 사용한다', () {
    expect(biometricName([BiometricType.fingerprint]), 'Touch ID');
    expect(biometricName([BiometricType.face]), 'Face ID');
  });
  testWidgets('Duo 접기와 펼치기에 따라 메모 목록과 편집기를 배치한다', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final size in [
      const Size(466, 678),
      const Size(951, 669),
      const Size(669, 951),
      const Size(678, 466),
      const Size(466, 678),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        const CupertinoApp(
          home: SafeArea(
            child: NoteLayout(list: Text('목록'), editor: Text('초안')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('초안'), findsOneWidget);
      expect(
        find.text('목록'),
        size.shortestSide == 466 ? findsNothing : findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    }
  });
}
