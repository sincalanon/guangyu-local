import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoyu/domain/model_source.dart';

import '../support/fixture.dart';

void main() {
  late Fixture fixture;
  setUp(() async {
    fixture = Fixture();
    await fixture.open();
  });
  tearDown(() => fixture.close());

  Future<void> reach(WidgetTester tester, String key) async {
    final target = find.byKey(Key(key));
    await tester.scrollUntilVisible(
      target,
      160,
      scrollable: find.byType(Scrollable).hitTestable().first,
      maxScrolls: 50,
    );
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
  }

  testWidgets('settings lists the model source, defaulting to cloud Vidu', (
    tester,
  ) async {
    await fixture.pump(tester, route: '/settings');
    expect(find.byKey(const Key('model-source')), findsOneWidget);
    expect(find.text('模型来源'), findsOneWidget);
    expect(find.text('云端 Vidu'), findsOneWidget);
  });

  testWidgets('local server with llama.cpp backend is saved from settings', (
    tester,
  ) async {
    await fixture.pump(tester, route: '/model-source');
    expect(find.text('本地服务器'), findsOneWidget);
    // Cloud mode hides the local fields and the test button.
    expect(find.byKey(const Key('local-server-url')), findsNothing);
    expect(find.byKey(const Key('model-source-test')), findsNothing);
    await tester.tap(find.byKey(const Key('model-source-local')));
    await tester.pump();
    await reach(tester, 'local-server-url');
    await tester.enterText(
      find.descendant(
        of: find.byKey(const Key('local-server-url')),
        matching: find.byType(EditableText),
      ),
      '192.168.1.10:8765',
    );
    await reach(tester, 'local-backend-llamacpp');
    await tester.tap(find.byKey(const Key('local-backend-llamacpp')));
    await tester.pump();
    expect(find.text('llama.cpp'), findsOneWidget);
    await reach(tester, 'model-source-test');
    expect(find.text('测试连接'), findsOneWidget);
    await reach(tester, 'model-source-save');
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byKey(const Key('model-source-save')));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.pump();
    final saved = fixture.app.modelSources.current;
    expect(saved.source, ModelSource.localServer);
    expect(saved.localServerUrl, '192.168.1.10:8765');
    expect(saved.localBackend, LocalLlmBackend.llamacpp);
  });
}
