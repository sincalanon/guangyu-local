import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../application/call_coordinator.dart';
import '../application/engines/pipeline_call_engine.dart';
import '../data/character_repository.dart';
import '../data/local/call_store.dart';
import '../data/local/model_source_repository.dart';
import '../data/local/repositories.dart';
import '../data/services/local_server_client.dart';
import '../data/services/openai_chat.dart';
import '../data/services/pipeline_audio.dart';
import '../data/services/vidu_api.dart';
import '../data/services/vidu_signaling.dart';
import '../data/services/agora_rtc.dart';
import '../data/services/official_catalog.dart';
import '../data/services/microphone_permission.dart';
import '../domain/call_engine.dart';
import '../domain/model_source.dart';
import '../domain/models.dart';

class AppRuntime {
  AppRuntime(
    this.local,
    this.credentials,
    this.api,
    this.profileId, {
    CallCoordinator? callsOverride,
    ModelSourceRepository? modelSourcesOverride,
  }) {
    characters = CharacterRepository(local, credentials, api);
    modelSources =
        modelSourcesOverride ??
        ModelSourceRepository(local, secure: credentials.secure);
    calls =
        callsOverride ??
        CallCoordinator(
          api: api,
          store: DriftCallStore(local),
          signalFactory: ViduSignaling.new,
          rtcFactory: AgoraRtcSession.new,
          microphonePermission: MicrophonePermission.request,
          pipelineFactory: _pipeline,
        );
  }

  /// Composition of the provider pipeline for a non-cloud model source.
  PipelineCallEngine _pipeline(CallStateHost host, ModelSourceSettings source) {
    final local = source.source == ModelSource.localServer;
    return PipelineCallEngine(
      host: host,
      source: source,
      backend: local ? LocalServerBackend(source) : OpenAiBackend(source),
      store: DriftCallStore(this.local),
      microphonePermission: MicrophonePermission.request,
      microphone: local ? RecordMicrophone() : null,
      player: local ? AudioClipPlayer() : null,
      loadPhoto: local && source.localVideo ? characterPhoto : null,
    );
  }

  /// Photo bytes for the local lip-sync avatar (local file, else official URL).
  Future<Uint8List?> characterPhoto(Character c) async {
    try {
      if (c.imagePath.isNotEmpty) {
        final file = local.image(c.imagePath);
        if (await file.exists()) return await file.readAsBytes();
      }
      if (c.sourceImageUrl.startsWith('https://')) {
        final dio = Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 8),
            receiveTimeout: const Duration(seconds: 15),
            responseType: ResponseType.bytes,
          ),
        );
        try {
          final r = await dio.get<List<int>>(c.sourceImageUrl);
          final data = r.data;
          if (data != null && data.length < 20 * 1024 * 1024) {
            return Uint8List.fromList(data);
          }
        } finally {
          dio.close(force: true);
        }
      }
    } on Object {
      /* The avatar falls back to the static photo. */
    }
    return null;
  }

  final LocalRepository local;
  final CredentialRepository credentials;
  final ViduApi api;
  final String profileId;
  late final CharacterRepository characters;
  late final ModelSourceRepository modelSources;
  late final CallCoordinator calls;
  static Future<AppRuntime> open() async {
    final local = await LocalRepository.open();
    final credentials = CredentialRepository(local);
    await credentials.load();
    final runtime = AppRuntime(
      local,
      credentials,
      ViduApi(),
      await local.profileId(),
    );
    await runtime.modelSources.load();
    return runtime;
  }

  Future<void> reconcileKnownCalls() async {
    final rows = await local.db.select(local.db.calls).get();
    for (final row in rows.where(
      (r) => !r.endConfirmed && r.phase != 'failed',
    )) {
      if (row.liveId == null) {
        await DriftCallStore(local).update(row.id, {'phase': 'pending'});
        continue;
      }
      final credential = await credentials.forId(row.credentialId);
      if (credential == null) continue;
      try {
        await calls.reconcile(row.id, row.liveId!, credential);
      } on Object {
        /* Kept pending. */
      }
    }
  }
}

final runtimeProvider = Provider<AppRuntime>(
  (ref) => throw UnimplementedError('Bootstrap required'),
);
// Composition boundary: tests replace the native screen flag, not call logic.
final screenAwakeProvider = Provider<Future<void> Function(bool)>((ref) {
  return (enabled) => WakelockPlus.toggle(enable: enabled);
});
final charactersProvider = StreamProvider(
  (ref) => ref.watch(runtimeProvider).local.watchCharacters(),
);
final historyProvider = StreamProvider(
  (ref) => ref.watch(runtimeProvider).local.watchCalls(),
);
final officialCatalogProvider = FutureProvider((ref) {
  final catalog = OfficialCatalog();
  ref.onDispose(catalog.dispose);
  return catalog.load();
});
final messagesProvider = StreamProvider.family(
  (ref, String callId) =>
      ref.watch(runtimeProvider).local.watchMessages(callId),
);
final callProvider = StreamProvider<CallSnapshot>((ref) async* {
  final coordinator = ref.watch(runtimeProvider).calls;
  yield coordinator.snapshot;
  yield* coordinator.changes;
});
