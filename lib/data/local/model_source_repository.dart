import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../domain/model_source.dart';
import 'repositories.dart';

/// Persists the 模型来源 choice. Plain settings go to the existing settings
/// table; the custom API key and local server token go to secure storage only.
class ModelSourceRepository {
  ModelSourceRepository(this.local, {FlutterSecureStorage? secure})
    : secure = secure ?? const FlutterSecureStorage();
  final LocalRepository local;
  final FlutterSecureStorage secure;
  ModelSourceSettings current = const ModelSourceSettings();

  static const _prefix = 'modelSource.';
  static const _keySecret = 'modelSource.openAiKey';
  static const _tokenSecret = 'modelSource.localToken';

  Future<ModelSourceSettings> load() async {
    Future<String> read(String key) async =>
        await local.setting('$_prefix$key') ?? '';
    current = ModelSourceSettings(
      source: ModelSource.parse(await local.setting('${_prefix}source')),
      localServerUrl: await read('localUrl'),
      localBackend: LocalLlmBackend.parse(await read('localBackend')),
      localModel: await read('localModel'),
      localVideo: await read('localVideo') != 'false',
      openAiBaseUrl: await read('openAiBaseUrl'),
      openAiModel: await read('openAiModel'),
      openAiKey: await _secret(_keySecret),
      localToken: await _secret(_tokenSecret),
    );
    return current;
  }

  Future<String> _secret(String key) async {
    try {
      return await secure.read(key: key) ?? '';
    } on Object {
      return '';
    }
  }

  Future<void> save(ModelSourceSettings value) async {
    value.validate();
    Future<void> write(String key, String v) =>
        local.setSetting('$_prefix$key', v.trim());
    await write('localUrl', value.localServerUrl);
    await write('localBackend', value.localBackend.wireValue);
    await write('localModel', value.localModel);
    await write('localVideo', '${value.localVideo}');
    await write('openAiBaseUrl', value.openAiBaseUrl);
    await write('openAiModel', value.openAiModel);
    await _writeSecret(_keySecret, value.openAiKey.trim());
    await _writeSecret(_tokenSecret, value.localToken.trim());
    // The source flips last so a failed write never selects a half-saved mode.
    await write('source', value.source.storageValue);
    current = value;
  }

  Future<void> _writeSecret(String key, String value) => value.isEmpty
      ? secure.delete(key: key)
      : secure.write(key: key, value: value);
}
