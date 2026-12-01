# LiteLLM

Lightweight OpenAI-compatible gateway for Google AI Studio (Gemini / Gemma) models with RPM/TPM rate-limit enforcement.

- Endpoint: `http://127.0.0.1:4000/v1` (bound on `0.0.0.0:4000`)
- Local models (`llama-swap` on `:9090` and Ollama on `:11434`) are consumed directly by Open WebUI and OpenClaw.
- Fallback chains and external multi-provider routing are handled by OmniRoute (`modules/services/hosting/omniroute [N]/omniroute.nix`).

## Configured models

### Google AI Studio

| Alias | Upstream model | RPM | TPM |
|---|---|---:|---:|
| `gemini-4-hydrogen` | `gemini/gemini-4-hydrogen` | 4 | 225000 |
| `gemini-3.8-flash` | `gemini/gemini-3.8-flash` | 4 | 225000 |
| `gemini-3.7-flash` | `gemini/gemini-3.7-flash` | 4 | 225000 |
| `gemini-3.6-flash` | `gemini/gemini-3.6-flash` | 4 | 225000 |
| `gemini-3.5-flash` | `gemini/gemini-3.5-flash` | 4 | 225000 |
| `gemini-3.5-flash-lite` | `gemini/gemini-3.5-flash-lite` | 14 | 225000 |
| `gemini-3.1-flash-lite` | `gemini/gemini-3.1-flash-lite` | 14 | 225000 |
| `gemini-3-flash` | `gemini/gemini-3-flash-preview` | 4 | 225000 |
| `gemma-4-31b` | `gemini/gemma-4-31b-it` | 29 | 14400 |
| `gemma-4-26b` | `gemini/gemma-4-26b-a4b-it` | 29 | 14400 |