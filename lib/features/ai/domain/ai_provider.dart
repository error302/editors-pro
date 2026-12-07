/// Provider-independent AI domain: provider descriptors, model capabilities
/// and task routing. No network code lives here.

/// A supported AI provider.
///
/// The [apiStyle] decides which adapter talks to it; providers that share the
/// OpenAI wire format are not assumed to share anything else (auth, model
/// names or capabilities).
enum AiProviderId {
  openai('OpenAI', AiApiStyle.openAiCompatible, 'https://api.openai.com/v1',
      requiresKey: true),
  gemini('Google Gemini', AiApiStyle.gemini,
      'https://generativelanguage.googleapis.com/v1beta',
      requiresKey: true),
  anthropic('Anthropic Claude', AiApiStyle.anthropic,
      'https://api.anthropic.com/v1',
      requiresKey: true),
  openrouter('OpenRouter', AiApiStyle.openAiCompatible,
      'https://openrouter.ai/api/v1',
      requiresKey: true),
  groq('Groq', AiApiStyle.openAiCompatible, 'https://api.groq.com/openai/v1',
      requiresKey: true),
  deepseek('DeepSeek', AiApiStyle.openAiCompatible,
      'https://api.deepseek.com/v1',
      requiresKey: true),
  xai('xAI', AiApiStyle.openAiCompatible, 'https://api.x.ai/v1',
      requiresKey: true),
  mistral('Mistral AI', AiApiStyle.openAiCompatible,
      'https://api.mistral.ai/v1',
      requiresKey: true),
  huggingFace('Hugging Face', AiApiStyle.huggingFace,
      'https://router.huggingface.co/v1',
      requiresKey: true),
  together('Together AI', AiApiStyle.openAiCompatible,
      'https://api.together.xyz/v1',
      requiresKey: true),
  fireworks('Fireworks AI', AiApiStyle.openAiCompatible,
      'https://api.fireworks.ai/inference/v1',
      requiresKey: true),
  deepinfra('DeepInfra', AiApiStyle.openAiCompatible,
      'https://api.deepinfra.com/v1/openai',
      requiresKey: true),
  replicate('Replicate', AiApiStyle.replicate, 'https://api.replicate.com/v1',
      requiresKey: true, supportsModelDiscovery: false),
  fal('fal.ai', AiApiStyle.fal, 'https://fal.run',
      requiresKey: true, supportsModelDiscovery: false),
  ollama('Ollama (local)', AiApiStyle.openAiCompatible,
      'http://localhost:11434/v1',
      requiresKey: false),
  custom('Custom OpenAI-compatible', AiApiStyle.openAiCompatible, '',
      requiresKey: false, supportsModelDiscovery: false);

  const AiProviderId(
    this.label,
    this.apiStyle,
    this.defaultBaseUrl, {
    required this.requiresKey,
    this.supportsModelDiscovery = true,
  });

  final String label;
  final AiApiStyle apiStyle;
  final String defaultBaseUrl;
  final bool requiresKey;
  final bool supportsModelDiscovery;
}

/// Wire format families. Each maps to one adapter implementation.
enum AiApiStyle {
  openAiCompatible,
  gemini,
  anthropic,
  huggingFace,
  replicate,
  fal,
}

/// What a model can actually do. Capabilities are only trusted once verified.
enum AiCapability {
  textGeneration('Text'),
  structuredOutputs('Structured output'),
  toolCalling('Tool calling'),
  imageUnderstanding('Image input'),
  videoUnderstanding('Video input'),
  audioUnderstanding('Audio input'),
  speechToText('Speech to text'),
  textToSpeech('Text to speech'),
  imageGeneration('Image generation'),
  imageEditing('Image editing'),
  videoGeneration('Video generation'),
  segmentation('Segmentation');

  const AiCapability(this.label);
  final String label;
}

/// High-level tasks the app can route to a provider.
enum AiTask {
  smartEdit('SmartEdit', {AiCapability.textGeneration, AiCapability.structuredOutputs}),
  captions('Captions', {AiCapability.speechToText}),
  imageAnalysis('Image analysis', {AiCapability.imageUnderstanding}),
  thumbnail('Thumbnail', {AiCapability.imageGeneration}),
  backgroundRemoval('Background removal', {AiCapability.segmentation}),
  photoSuggestions('Photo suggestions', {AiCapability.textGeneration});

  const AiTask(this.label, this.requires);
  final String label;
  final Set<AiCapability> requires;
}

/// A discovered or manually entered model.
class AiModel {
  const AiModel({
    required this.id,
    this.displayName,
    this.capabilities = const {},
    this.discovered = true,
  });

  final String id;
  final String? displayName;

  /// Capabilities confirmed by discovery, an adapter probe or user input.
  final Set<AiCapability> capabilities;
  final bool discovered;

  String get label => displayName ?? id;

  AiModel copyWith({Set<AiCapability>? capabilities}) => AiModel(
        id: id,
        displayName: displayName,
        capabilities: capabilities ?? this.capabilities,
        discovered: discovered,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'display_name': displayName,
        'capabilities': [for (final c in capabilities) c.name],
        'discovered': discovered,
      };

  static AiModel fromJson(Map<String, Object?> json) => AiModel(
        id: json['id'] as String,
        displayName: json['display_name'] as String?,
        capabilities: {
          for (final name in (json['capabilities'] as List? ?? const []))
            ...AiCapability.values.where((c) => c.name == name),
        },
        discovered: json['discovered'] as bool? ?? true,
      );
}

/// One configured provider. Credentials are stored separately in secure
/// storage; this object never serializes the key.
class AiConnection {
  const AiConnection({
    required this.provider,
    required this.baseUrl,
    this.model,
    this.models = const [],
    this.assignedTasks = const {},
  });

  final AiProviderId provider;
  final String baseUrl;
  final String? model;
  final List<AiModel> models;
  final Map<AiTask, String> assignedTasks;

  String get id => provider.name;

  AiModel? get selectedModel {
    final id = model;
    if (id == null) return null;
    for (final m in models) {
      if (m.id == id) return m;
    }
    return AiModel(id: id);
  }

  AiConnection copyWith({
    String? baseUrl,
    String? model,
    List<AiModel>? models,
    Map<AiTask, String>? assignedTasks,
  }) =>
      AiConnection(
        provider: provider,
        baseUrl: baseUrl ?? this.baseUrl,
        model: model ?? this.model,
        models: models ?? this.models,
        assignedTasks: assignedTasks ?? this.assignedTasks,
      );

  Map<String, Object?> toJson() => {
        'provider': provider.name,
        'base_url': baseUrl,
        'model': model,
        'models': [for (final m in models) m.toJson()],
        'assigned_tasks': {
          for (final entry in assignedTasks.entries) entry.key.name: entry.value,
        },
      };

  static AiConnection fromJson(AiProviderId provider, Map<String, Object?> json) =>
      AiConnection(
        provider: provider,
        baseUrl: json['base_url'] as String? ?? provider.defaultBaseUrl,
        model: json['model'] as String?,
        models: [
          for (final raw in (json['models'] as List? ?? const []))
            AiModel.fromJson((raw as Map).cast<String, Object?>()),
        ],
        assignedTasks: {
          for (final entry
              in ((json['assigned_tasks'] as Map?) ?? const {}).entries)
            for (final task in AiTask.values)
              if (task.name == entry.key) task: entry.value as String,
        },
      );
}

/// Picks the best connected model for a task from *verified* capabilities.
class AiRouter {
  const AiRouter(this.connections);
  final List<AiConnection> connections;

  /// Candidates that can perform [task], best first. A model with no known
  /// capabilities is never recommended for a media task.
  List<(AiConnection, AiModel)> candidates(AiTask task) {
    final result = <(AiConnection, AiModel)>[];
    for (final connection in connections) {
      final assigned = connection.assignedTasks[task];
      final model = assigned != null
          ? connection.models
                  .where((m) => m.id == assigned)
                  .firstOrNull ??
              AiModel(id: assigned)
          : connection.selectedModel;
      if (model == null) continue;
      if (!task.requires.every(model.capabilities.contains)) continue;
      result.add((connection, model));
    }
    // Prefer models explicitly assigned to this task.
    result.sort((a, b) {
      final aAssigned = a.$1.assignedTasks[task] == a.$2.id;
      final bAssigned = b.$1.assignedTasks[task] == b.$2.id;
      if (aAssigned != bAssigned) return aAssigned ? -1 : 1;
      return 0;
    });
    return result;
  }

  bool canPerform(AiTask task) => candidates(task).isNotEmpty;
}
