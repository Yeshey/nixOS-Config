# LiteLLM

Lightweight OpenAI-compatible gateway for local models (`llama-swap` and Ollama) and Google AI Studio (Gemini / Gemma).

- Endpoint: `http://127.0.0.1:4000/v1` (bound on `0.0.0.0:4000`)
- Fallback chains and external multi-provider routing are handled by OmniRoute (`modules/services/hosting/omniroute [N]/omniroute.nix`).

## Configured models

### Local

| Alias | Backend | Host |
|---|---|---|
| `skyloft-qwen3-6-35b-a3b` | llama-swap (`:9090`) | `127.0.0.1` |
| `hyrulecastle-qwen3-6-35b-a3b` | llama-swap (`:9090`) | `hyrulecastle` |
| `onikao-qwen3-8-flash-next` | llama-swap (`:9090`) | `onikao` |
| `lfm3-hyrulecastle-ollama` | Ollama (`:11434`) | `hyrulecastle` |
| `ling3-tiny-hyrulecastle-ollama` | Ollama (`:11434`) | `hyrulecastle` |
| `minicpm5-2b-ollama` | Ollama (`:11434`) | `hyrulecastle` |

### Google AI Studio

| Alias | Upstream model | RPM | TPM |
|---|---|---:|---:|
| `gemini-3.8-flash` | `gemini/gemini-3.8-flash` | 4 | 225000 |
| `gemini-3.7-flash` | `gemini/gemini-3.7-flash` | 4 | 225000 |
| `gemini-3.6-flash` | `gemini/gemini-3.6-flash` | 4 | 225000 |
| `gemini-3.5-flash` | `gemini/gemini-3.5-flash` | 4 | 225000 |
| `gemini-3.5-flash-lite` | `gemini/gemini-3.5-flash-lite` | 14 | 225000 |
| `gemini-3.1-flash-lite` | `gemini/gemini-3.1-flash-lite` | 14 | 225000 |
| `gemini-3-flash` | `gemini/gemini-3-flash-preview` | 4 | 225000 |
| `gemma-4-31b` | `gemini/gemma-4-31b-it` | 29 | 14400 |
| `gemma-4-26b` | `gemini/gemma-4-26b-a4b-it` | 29 | 14400 |