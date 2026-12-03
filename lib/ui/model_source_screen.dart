import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/model_source.dart';
import '../presentation/controllers.dart';
import 'core/design.dart';
import 'core/widgets.dart';

/// 设置 → 模型来源: cloud Vidu / local server / custom OpenAI-compatible API.
class ModelSourceScreen extends ConsumerStatefulWidget {
  const ModelSourceScreen({super.key});
  @override
  ConsumerState<ModelSourceScreen> createState() => _ModelSourceScreenState();
}

class _ModelSourceScreenState extends ConsumerState<ModelSourceScreen> {
  late ModelSource source;
  late LocalLlmBackend backend;
  late bool video;
  final serverUrl = TextEditingController(),
      token = TextEditingController(),
      localModel = TextEditingController(),
      baseUrl = TextEditingController(),
      apiKey = TextEditingController(),
      model = TextEditingController();
  bool busy = false;

  @override
  void initState() {
    super.initState();
    final current = ref.read(controllerProvider).modelSource;
    source = current.source;
    backend = current.localBackend;
    video = current.localVideo;
    serverUrl.text = current.localServerUrl;
    token.text = current.localToken;
    localModel.text = current.localModel;
    baseUrl.text = current.openAiBaseUrl;
    apiKey.text = current.openAiKey;
    model.text = current.openAiModel;
  }

  @override
  void dispose() {
    apiKey.clear();
    token.clear();
    for (final c in [serverUrl, token, localModel, baseUrl, apiKey, model]) {
      c.dispose();
    }
    super.dispose();
  }

  ModelSourceSettings get _draft => ModelSourceSettings(
    source: source,
    localServerUrl: serverUrl.text.trim(),
    localToken: token.text.trim(),
    localBackend: backend,
    localModel: localModel.text.trim(),
    localVideo: video,
    openAiBaseUrl: baseUrl.text.trim(),
    openAiModel: model.text.trim(),
    openAiKey: apiKey.text.trim(),
  );

  Future<void> _work(Future<void> Function() work) async {
    setState(() => busy = true);
    await guarded(context, work);
    if (mounted) setState(() => busy = false);
  }

  Future<void> _test() => _work(() async {
    final controller = ref.read(controllerProvider);
    final draft = _draft..validate();
    final s = context.s;
    final started = Stopwatch()..start();
    final String detail;
    if (source == ModelSource.localServer) {
      final health = await controller.testLocalServer(draft);
      detail = [
        'LLM ${health.llmBackend}'
            '${health.llmModel.isEmpty ? '' : ' · ${health.llmModel}'}',
        'ASR ${health.asr}',
        'TTS ${health.tts}',
        '${health.video ? '🎬' : '🖼'} ${health.avatar}',
        if (!health.ok && health.llmDetail.isNotEmpty) health.llmDetail,
      ].join(' / ');
    } else {
      detail = await controller.testOpenAi(draft);
    }
    if (mounted) {
      notice(context, s.connectionOk('${started.elapsedMilliseconds}', detail));
    }
  });

  Widget _option(ModelSource value, String title, String hint) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: AppSurface(
      padding: EdgeInsets.zero,
      accent: source == value,
      child: ListTile(
        key: Key('model-source-${value.storageValue}'),
        title: Text(title),
        subtitle: Text(hint),
        trailing: Icon(
          source == value ? Icons.check_circle : Icons.circle_outlined,
          color: source == value ? XiaoyuDesign.lavender : XiaoyuDesign.muted,
        ),
        selected: source == value,
        onTap: busy ? null : () => setState(() => source = value),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    return AppPage(
      title: s.modelSource,
      body: PageBody(
        children: [
          Text(
            s.modelSourceHint,
            style: const TextStyle(color: XiaoyuDesign.muted),
          ),
          gap(16),
          _option(
            ModelSource.cloudVidu,
            s.modelSourceCloud,
            s.modelSourceCloudHint,
          ),
          _option(
            ModelSource.localServer,
            s.modelSourceLocal,
            s.modelSourceLocalHint,
          ),
          _option(
            ModelSource.openAiCompatible,
            s.modelSourceOpenAi,
            s.modelSourceOpenAiHint,
          ),
          if (source == ModelSource.localServer) ...[
            section(context, s.modelSourceLocal),
            AppField(
              key: const Key('local-server-url'),
              controller: serverUrl,
              label: s.localServerAddress,
              hint: s.localServerAddressHint,
            ),
            gap(12),
            AppField(
              key: const Key('local-server-token'),
              controller: token,
              label: s.localServerToken,
              password: true,
            ),
            gap(16),
            Text(s.localLlmBackend),
            gap(8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final b in LocalLlmBackend.values)
                  ChoiceChip(
                    key: Key('local-backend-${b.wireValue}'),
                    label: Text(switch (b) {
                      LocalLlmBackend.auto => s.localLlmBackendAuto,
                      LocalLlmBackend.ollama => 'Ollama',
                      LocalLlmBackend.llamacpp => 'llama.cpp',
                      LocalLlmBackend.openai => s.localLlmBackendOpenAi,
                    }),
                    selected: backend == b,
                    onSelected: busy
                        ? null
                        : (_) => setState(() => backend = b),
                  ),
              ],
            ),
            gap(12),
            AppField(
              key: const Key('local-model'),
              controller: localModel,
              label: s.localModelName,
              hint: s.localModelHint,
            ),
            gap(8),
            AppToggle(
              title: Text(s.localVideo),
              subtitle: Text(s.localVideoHint),
              value: video,
              onChanged: busy ? null : (v) => setState(() => video = v),
            ),
          ],
          if (source == ModelSource.openAiCompatible) ...[
            section(context, s.modelSourceOpenAi),
            AppField(
              key: const Key('openai-base-url'),
              controller: baseUrl,
              label: s.openAiBaseUrl,
              hint: s.openAiBaseUrlHint,
            ),
            gap(12),
            AppField(
              key: const Key('openai-key'),
              controller: apiKey,
              label: s.openAiKey,
              password: true,
            ),
            gap(12),
            AppField(
              key: const Key('openai-model'),
              controller: model,
              label: s.openAiModel,
            ),
          ],
          gap(20),
          if (source != ModelSource.cloudVidu) ...[
            AppButton(
              key: const Key('model-source-test'),
              onPressed: busy ? null : () => unawaited(_test()),
              child: Text(s.testConnection),
            ),
            gap(12),
          ],
          AppButton(
            key: const Key('model-source-save'),
            primary: true,
            onPressed: busy
                ? null
                : () => _work(() async {
                    await ref.read(controllerProvider).saveModelSource(_draft);
                    if (context.mounted) notice(context, s.saved);
                  }),
            child: Text(s.save),
          ),
          if (busy) const AppLoading(),
        ],
      ),
    );
  }
}
