# Editors Pro — AI Architecture

**Status** Provider-independent BYOK foundation implemented; editing actions and
the media AI workflows are the next milestones.

## Principles

- Bring your own key. No developer-funded inference, subscriptions or servers.
- Core editing and export never require AI and work offline.
- Media is only sent to a provider after explicit consent, and only to a model
  whose verified capabilities accept that media type.
- A valid API key is never proof that a model can perform a task.
- Never show fake connection success.

## Layers

```
lib/features/ai/
  domain/ai_provider.dart      providers, wire styles, capabilities, tasks,
                               connections, models, AiRouter
  data/ai_adapters.dart        per-wire-format HTTP adapters + error mapping
  data/ai_credentials_store.dart  secure multi-provider storage, connection test
  providers/ai_providers.dart  Riverpod wiring, connection notifier, router
  presentation/ai_connections_screen.dart  Connections + task routing UI
```

### Providers and wire formats

Each provider declares an `AiApiStyle`; the adapter is chosen from that style,
never from the provider name alone:

| Style | Adapter | Providers |
| --- | --- | --- |
| `openAiCompatible` | `OpenAiCompatibleAdapter` | OpenAI, OpenRouter, Groq, DeepSeek, xAI, Mistral, Together, Fireworks, DeepInfra, Ollama, Custom |
| `gemini` | `GeminiAdapter` | Google Gemini |
| `anthropic` | `AnthropicAdapter` | Anthropic Claude |
| `huggingFace` | `OpenAiCompatibleAdapter` (HF router) | Hugging Face |
| `replicate` | `ReplicateAdapter` (token check via `/account`) | Replicate |
| `fal` | `FalAdapter` (no shared catalog) | fal.ai |

Authentication differs per family: Bearer tokens for OpenAI-compatible,
`?key=` for Gemini, `x-api-key` + `anthropic-version` for Anthropic, `Token` for
Replicate.

### Capabilities and routing

`AiCapability` covers text, structured output, tool calling, image/video/audio
understanding, speech-to-text, text-to-speech, image generation/editing, video
generation and segmentation.

Capabilities come from provider metadata during discovery (for example
OpenRouter input modalities or Gemini `supportedGenerationMethods`). Unknown
capabilities are treated as absent, so media is never sent to a text-only
model. `AiRouter.candidates(task)` returns only connections whose model has
every capability the task requires, preferring models explicitly assigned to
that task.

### Credentials

`AiCredentialsStore` persists one connection per provider in
Android-Keystore-backed secure storage (`encryptedSharedPreferences`). The API
key is stored beside the connection but is never part of `AiConnection.toJson`,
project files, logs or exports. Corrupt entries are treated as disconnected.
Remote base URLs must be HTTPS; plain HTTP is allowed only for local endpoints.

### Connection testing

`AiConnectionTester.test` performs a real provider request and interprets the
status: 401/403 auth, 402 quota, 429 rate limit, timeout and malformed response
each produce a distinct result. Replicate/fal report honestly that they cannot
list models instead of pretending to connect.

## Next milestones

1. Route SmartEdit and photo suggestions through `AiRouter` instead of the
   OpenAI-only client (in progress).
2. Structured AI action registry mapped to validated native editing commands.
3. Context-aware assistant in the editor and PhotoLab.
4. Real media AI tasks (captions, segmentation) only with models that support
   them, gated by consent.
