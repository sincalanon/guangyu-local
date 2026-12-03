import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../domain/conversation_ports.dart';
import '../../domain/model_source.dart';
import '../../domain/models.dart';

/// Streams `/chat/completions` from any OpenAI-compatible endpoint (LM Studio,
/// llama-server, vLLM, Ollama `/v1`, hosted APIs). The key is only sent to the
/// configured base URL and never logged.
class OpenAiChatModel implements ChatModel {
  OpenAiChatModel(this.settings, {Dio? client})
    : _dio =
          client ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 90),
            ),
          );
  final ModelSourceSettings settings;
  final Dio _dio;
  final _tokens = <String, CancelToken>{};

  Uri _endpoint(String path) {
    final base = normalizeServerUrl(settings.openAiBaseUrl);
    if (base == null) throw const AppFailure('openAiConfigMissing');
    return base.replace(path: '${base.path}/$path');
  }

  Options _options({ResponseType? type}) => Options(
    responseType: type,
    headers: {
      if (settings.openAiKey.isNotEmpty)
        'Authorization': 'Bearer ${settings.openAiKey}',
    },
  );

  @override
  Stream<String> reply(
    List<ChatTurn> messages, {
    required String requestId,
  }) async* {
    final token = _tokens[requestId] = CancelToken();
    try {
      final response = await _dio.postUri<ResponseBody>(
        _endpoint('chat/completions'),
        data: {
          'model': settings.openAiModel.trim(),
          'stream': true,
          'messages': [for (final m in messages) m.toJson()],
        },
        options: _options(type: ResponseType.stream),
        cancelToken: token,
      );
      final lines = response.data!.stream
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      await for (final raw in lines) {
        final line = raw.trim();
        if (!line.startsWith('data:')) continue;
        final payload = line.substring(5).trim();
        if (payload == '[DONE]') break;
        final Object? json;
        try {
          json = jsonDecode(payload);
        } on FormatException {
          continue;
        }
        if (json is! Map) continue;
        final choices = json['choices'];
        if (choices is! List || choices.isEmpty || choices.first is! Map) {
          continue;
        }
        final delta = (choices.first as Map)['delta'];
        final content = delta is Map ? delta['content'] : null;
        if (content is String && content.isNotEmpty) yield content;
      }
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) return;
      final status = e.response?.statusCode;
      throw AppFailure(
        status == 401 || status == 403 ? 'unauthorized' : 'llmFailed',
        status: status,
      );
    } finally {
      _tokens.remove(requestId);
    }
  }

  @override
  Future<void> cancel(String requestId) async =>
      _tokens.remove(requestId)?.cancel();

  /// 测试连接: lists models, falling back to a one-token completion for
  /// servers without `/models`.
  Future<String> check() async {
    try {
      final r = await _dio.getUri<Object?>(
        _endpoint('models'),
        options: _options(),
      );
      final data = r.data is String ? jsonDecode(r.data as String) : r.data;
      final ids = data is Map && data['data'] is List
          ? [
              for (final m in data['data'] as List)
                if (m is Map) '${m['id']}',
            ]
          : const <String>[];
      return ids.take(5).join(', ');
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) {
        throw AppFailure('unauthorized', status: status);
      }
      if (status != 404) throw const AppFailure('localServerUnreachable');
    }
    await for (final _ in reply(const [
      ChatTurn('user', 'ping'),
    ], requestId: 'check')) {
      break;
    }
    return settings.openAiModel;
  }

  void dispose() => _dio.close(force: true);
}

/// LLM-only backend: no ASR/TTS/avatar; replies show as captions.
class OpenAiBackend implements ConversationBackend {
  OpenAiBackend(this.settings, {Dio? client})
    : _chat = OpenAiChatModel(settings, client: client);
  final ModelSourceSettings settings;
  final OpenAiChatModel _chat;
  final _failures = StreamController<String>.broadcast();

  @override
  SpeechRecognizer? get recognizer => null;
  @override
  ChatModel get chat => _chat;
  @override
  SpeechSynthesizer? get synthesizer => null;
  @override
  AvatarRenderer? get avatar => null;
  @override
  Stream<String> get failures => _failures.stream;

  @override
  Future<PipelineReady> open(Character character, {Uint8List? photo}) async {
    settings.validate();
    return const PipelineReady();
  }

  @override
  Future<void> close() async {
    _chat.dispose();
    await _failures.close();
  }
}
