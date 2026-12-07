# Editors Pro — AI Provider Matrix

**Status** Distinguishes what is implemented and tested from what is not.

Legend: ✅ automated adapter test · 🟡 adapter implemented, no live credential
test in this session · ⬜ not supported.

## Text and model discovery

| Provider | Model discovery | Text completion | Tested |
| --- | --- | --- | --- |
| OpenAI | `/models` | `/chat/completions` | 🟡 (mock tests ✅) |
| OpenRouter | `/models` (+ modality metadata) | chat | ✅ (mock) |
| Groq | `/models` | chat | ✅ (mock) |
| DeepSeek | `/models` | chat | 🟡 |
| xAI | `/models` | chat | 🟡 |
| Mistral | `/models` | chat | ✅ (mock) |
| Together | `/models` | chat | 🟡 |
| Fireworks | `/models` | chat | 🟡 |
| DeepInfra | `/models` | chat | 🟡 |
| Hugging Face | HF router `/models` | router chat | 🟡 |
| Ollama (local) | `/models` | chat | ✅ (mock, local HTTP) |
| Custom | `/models` | chat | 🟡 |
| Gemini | `/models?key=` | `:generateContent` | ✅ (mock) |
| Anthropic | `/models` | `/messages` | ✅ (mock) |
| Replicate | none (token check `/account`) | unsupported | ✅ (mock) |
| fal.ai | none | unsupported | ✅ (mock) |

No live provider call was made in this session: no owner-approved credentials
were available. Mock tests exercise each adapter's exact request and response
format, including 401, 402 and 429 handling.

## Capabilities

| Capability | Where verified |
| --- | --- |
| Text generation | All chat adapters |
| Structured outputs | OpenAI-compatible (`response_format` json_schema), Gemini, Anthropic |
| Tool calling | Adapter-declared; not yet used by the app |
| Image understanding | Gemini (declared), Anthropic (declared), OpenAI-compatible only when discovery metadata says so |
| Video/audio understanding | Only when discovery metadata declares it |
| Speech-to-text | ⬜ no adapter yet |
| Text-to-speech | ⬜ no adapter yet |
| Image generation | ⬜ Replicate/fal are connection-only |
| Video generation | ⬜ |
| Segmentation | ⬜ |

## Honesty rules

- A task is only routed to a model that verifies every required capability.
- Replicate and fal are not presented as chat providers.
- No provider is marked connected without a real successful response.
