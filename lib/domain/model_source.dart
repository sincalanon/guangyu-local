import 'models.dart';

/// Where a call's models run. The cloud Vidu realtime path is unchanged; the
/// other two sources drive the provider pipeline (ASR → LLM → TTS → Avatar).
enum ModelSource {
  /// Vidu S2-Avatar realtime + Agora (original xiaoyu behaviour).
  cloudVidu('cloud'),

  /// Companion `local_server/` on the user's PC, reached over the LAN.
  localServer('local'),

  /// Any OpenAI-compatible chat endpoint; text only (no ASR/TTS/avatar).
  openAiCompatible('openai');

  const ModelSource(this.storageValue);
  final String storageValue;

  static ModelSource parse(String? value) => ModelSource.values.firstWhere(
    (s) => s.storageValue == value,
    orElse: () => ModelSource.cloudVidu,
  );
}

/// LLM backend the local server should use. Mirrors `llm.backend` in
/// local_server/config.yaml; `auto` keeps the server's own default.
enum LocalLlmBackend {
  auto('auto'),
  ollama('ollama'),
  llamacpp('llamacpp'),
  openai('openai');

  const LocalLlmBackend(this.wireValue);
  final String wireValue;

  static LocalLlmBackend parse(String? value) =>
      LocalLlmBackend.values.firstWhere(
        (b) => b.wireValue == value,
        orElse: () => LocalLlmBackend.auto,
      );
}

class ModelSourceSettings {
  const ModelSourceSettings({
    this.source = ModelSource.cloudVidu,
    this.localServerUrl = '',
    this.localToken = '',
    this.localBackend = LocalLlmBackend.auto,
    this.localModel = '',
    this.localVideo = true,
    this.openAiBaseUrl = '',
    this.openAiModel = '',
    this.openAiKey = '',
  });

  final ModelSource source;
  final String localServerUrl, localToken, localModel;
  final LocalLlmBackend localBackend;
  final bool localVideo;
  final String openAiBaseUrl, openAiModel, openAiKey;

  bool get usesCloud => source == ModelSource.cloudVidu;

  /// Local credential scope stored with call records; never a secret.
  String get credentialScope => switch (source) {
    ModelSource.cloudVidu => '',
    ModelSource.localServer => 'local-server',
    ModelSource.openAiCompatible => 'openai-compatible',
  };

  void validate() {
    switch (source) {
      case ModelSource.cloudVidu:
        return;
      case ModelSource.localServer:
        if (normalizeServerUrl(localServerUrl) == null) {
          throw const AppFailure('localServerMissing');
        }
      case ModelSource.openAiCompatible:
        if (normalizeServerUrl(openAiBaseUrl) == null ||
            openAiModel.trim().isEmpty) {
          throw const AppFailure('openAiConfigMissing');
        }
    }
  }

  ModelSourceSettings copyWith({
    ModelSource? source,
    String? localServerUrl,
    String? localToken,
    LocalLlmBackend? localBackend,
    String? localModel,
    bool? localVideo,
    String? openAiBaseUrl,
    String? openAiModel,
    String? openAiKey,
  }) => ModelSourceSettings(
    source: source ?? this.source,
    localServerUrl: localServerUrl ?? this.localServerUrl,
    localToken: localToken ?? this.localToken,
    localBackend: localBackend ?? this.localBackend,
    localModel: localModel ?? this.localModel,
    localVideo: localVideo ?? this.localVideo,
    openAiBaseUrl: openAiBaseUrl ?? this.openAiBaseUrl,
    openAiModel: openAiModel ?? this.openAiModel,
    openAiKey: openAiKey ?? this.openAiKey,
  );

  @override
  String toString() =>
      'ModelSourceSettings(${source.storageValue}, $localServerUrl, '
      '${localBackend.wireValue}, $openAiBaseUrl, $openAiModel, [redacted])';
}

/// Accepts `192.168.1.5:8765`, `http://pc.local:8765/` etc. Returns a base URI
/// without trailing slash, or null when the input cannot be a server address.
Uri? normalizeServerUrl(String input) {
  var text = input.trim();
  if (text.isEmpty) return null;
  if (!text.contains('://')) text = 'http://$text';
  final uri = Uri.tryParse(text);
  if (uri == null ||
      uri.host.isEmpty ||
      !const {'http', 'https'}.contains(uri.scheme)) {
    return null;
  }
  final path = uri.path.endsWith('/')
      ? uri.path.substring(0, uri.path.length - 1)
      : uri.path;
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: path,
  );
}
