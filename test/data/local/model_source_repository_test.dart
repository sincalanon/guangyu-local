import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoyu/data/local/database.dart';
import 'package:xiaoyu/data/local/model_source_repository.dart';
import 'package:xiaoyu/data/local/repositories.dart';
import 'package:xiaoyu/domain/model_source.dart';
import 'package:xiaoyu/domain/models.dart';

import '../../support/offline.dart';

void main() {
  late AppDatabase db;
  late Directory dir;
  late MemorySecure secure;
  late ModelSourceRepository repo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dir = Directory.systemTemp.createTempSync('xiaoyu-model-source-');
    secure = MemorySecure();
    repo = ModelSourceRepository(LocalRepository(db, dir), secure: secure);
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('defaults to cloud Vidu so existing installs are unchanged', () async {
    final loaded = await repo.load();
    expect(loaded.source, ModelSource.cloudVidu);
    expect(loaded.usesCloud, isTrue);
  });

  test('saves local settings; secrets stay in secure storage', () async {
    await repo.save(
      const ModelSourceSettings(
        source: ModelSource.localServer,
        localServerUrl: '192.168.1.10:8765',
        localBackend: LocalLlmBackend.llamacpp,
        localToken: 'secret-token',
        localVideo: false,
        openAiKey: 'sk-secret',
        openAiBaseUrl: 'http://x/v1',
        openAiModel: 'm',
      ),
    );
    final settingsRows = await db.select(db.settings).get();
    expect(
      settingsRows.map((r) => r.value),
      everyElement(isNot(anyOf(contains('secret'), contains('sk-')))),
    );
    expect(secure.values['modelSource.openAiKey'], 'sk-secret');
    final reloaded = await ModelSourceRepository(
      LocalRepository(db, dir),
      secure: secure,
    ).load();
    expect(reloaded.source, ModelSource.localServer);
    expect(reloaded.localBackend, LocalLlmBackend.llamacpp);
    expect(reloaded.localVideo, isFalse);
    expect(reloaded.localToken, 'secret-token');
    expect(reloaded.toString(), isNot(contains('sk-secret')));
  });

  test(
    'incomplete settings are rejected and the source is not switched',
    () async {
      await expectLater(
        repo.save(
          const ModelSourceSettings(source: ModelSource.openAiCompatible),
        ),
        throwsA(isA<AppFailure>()),
      );
      expect((await repo.load()).source, ModelSource.cloudVidu);
    },
  );
}
