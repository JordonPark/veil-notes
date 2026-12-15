import 'dart:typed_data';

import 'package:veil_notes/face.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:local_auth/local_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_notes/main.dart';

void main() {
  test('180도 보정 시 모서리 위치와 색상 채널을 유지하고 두 번 돌리면 복원된다', () {
    final input = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
    final original = input.toList();
    rotateBgr180(input);
    expect(input, [10, 11, 12, 7, 8, 9, 4, 5, 6, 1, 2, 3]);
    rotateBgr180(input);
    expect(input, original);
  });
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
