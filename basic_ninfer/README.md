# basic_ninfer — run a local NInfer model (single GPU)

Minimal, standalone way to run one of the pinned NInfer models on this machine.
It reuses the **existing model artifacts and caches** and the **existing per-model
configs** under `./config/` — no re-download, no Glasswing stack required.

> One model at a time. All profiles target the single RTX 4090; `run.sh` enforces
> exclusivity (stops any other `basic-ninfer-*` container before starting).

## Prerequisites
- Docker + NVIDIA Container Toolkit (`docker run --gpus all ...` works).
- Model artifacts present (already on this host): `/mnt/storage/ninfer/models`
  (see `./config/models.lock.json` for the exact files + checksums).
- Existing caches (reused): `/srv/glasswing/ninfer/cache-*`.

## Setup
```bash
cd basic_ninfer
cp .env.example .env
# edit .env if you want a different bind IP/port; NINFER_API_KEY can stay as-is for local use
```

## Select and run a model
```bash
./run.sh --list                          # show models
./run.sh qwen4-35b-a3b-gsq               # start (recommended default)
./run.sh qwen4-35b-a3b-gsq-iq3xxs-uncensored  # uncensored variant
./run.sh muse-glimmer-1.5-30b-iq3xxs     # Muse Glimmer
./run.sh --status                        # what's running
./run.sh --stop                          # stop it
```

`run.sh` starts the container and waits until `/health` is OK, then prints the
base URL. First boot may take a few minutes while the model loads.

## Talk to it (OpenAI-compatible API)
The server speaks the OpenAI `/v1` API. Use the `NINFER_API_KEY` from your `.env`.

```bash
# list served model id
curl -s -H "Authorization: Bearer $NINFER_API_KEY" http://127.0.0.1:18084/v1/models

# chat completion (non-streaming)
curl -s http://127.0.0.1:18084/v1/chat/completions \
  -H "Authorization: Bearer $NINFER_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "qwen4-35b-a3b-gsq",
    "messages": [{"role":"user","content":"Say hello in one sentence."}],
    "max_tokens": 128
  }'
```
Replace port/model with the one you started (18082/ud, 18084/gsq, 18086/gsq-iq3xxs-uncensored, 18087/museglimmer).

## Available models (pinned)

| Model ID | profile | port | notes |
|---|---|---:|---|
| `qwen4-35b-a3b-ud` | `qwen4ud` | 18082 | **Known issue:** current config sets `vision-residency=overlay` but the pinned runtime (`2026-12-04.5`) rejects it (`Vision tower resident on the device only`). Needs config/runtime reconciled before it will boot. |
| `qwen4-35b-a3b-gsq` | `qwen4gsq` | 18084 | recommended general default |
| `qwen4-35b-a3b-gsq-iq3xxs-uncensored` | `qwen4gsq3xxsunc` | 18086 | uncensored; large BF16 n-gram table on disk |
| `muse-glimmer-1.5-30b-iq3xxs` | `museglimmer` | 18087 | 1M ctx, vision+video enabled, thinking on by default |

Source of truth for images/artifacts/checksums: `./compose.yaml` and
`./config/models.lock.json`. Per-model runtime flags: `./config/config-*/ninfer.ini`.

## Notes / troubleshooting
- **Single GPU:** never run two ninfer containers at once. `run.sh` stops others first.
- **Logs:** `docker logs -f basic-ninfer-qwen4gsq` (swap container name).
- **Health:** `curl -s http://127.0.0.1:18084/health`.
- **GPU idle / model not loading:** check logs; confirm the model files exist under
  `/mnt/storage/ninfer/models/<dir>/` and the cache dir is writable.
- **qwen4ud fails to start:** see the known-issue note in the table above (vision
  residency vs runtime). Use `qwen4-35b-a3b-gsq` in the meantime.
- **Port conflict:** change the port in `.env` or stop the conflicting process.
- This folder is intentionally standalone (no Infisical, no glasswing network, no
  systemd). It bind-mounts the config from `./config/config-*`.

## Use with OpenCode (direct, no LiteLLM)

1. Start the model (pick one):
   ```bash
   cd /home/ravik/src_git/project_glasswing/basic_ninfer
   cp .env.example .env        # keep NINFER_API_KEY=local-dev-key (or change it)
   ./run.sh qwen4-35b-a3b-gsq  # waits until healthy
   ```

2. Launch OpenCode using the matching config (provider points directly at NInfer):
   ```bash
   # run from the basic_ninfer dir so it picks up ./opencode.json,
   # OR copy the matching file to your working dir as opencode.json.
   cd /home/ravik/src_git/project_glasswing/basic_ninfer
   opencode
   ```
   `opencode.json` (default) is configured for `qwen4-35b-a3b-gsq` on port 18084.
   Per-model configs (match the model you started): 
   - `opencode.qwen4gsq.json`          -> port 18084 / qwen4-35b-a3b-gsq
   - `opencode.qwen4gsq3xxsunc.json`   -> port 18086 / qwen4-35b-a3b-gsq-iq3xxs-uncensored
   - `opencode.museglimmer.json`       -> port 18087 / muse-glimmer-1.5-30b-iq3xxs
   - `opencode.qwen4ud.json`           -> port 18082 / qwen4-35b-a3b-ud (known boot issue)

   To use a different model, start it with `run.sh` then launch with its config, e.g.:
   ```bash
   ./run.sh qwen4-35b-a3b-gsq-iq3xxs-uncensored
   cp opencode.qwen4gsq3xxsunc.json opencode.json
   opencode
   ```

3. Important notes:
   - The `apiKey` in the opencode config must match `NINFER_API_KEY` in `basic_ninfer/.env`.
   - The baseURL port must match the model you started (see table above).
   - The old global ninfer-autoswitch plugin (`~/.config/opencode/plugins/ninfer-autoswitch.ts`)
     only triggers for the `litellm`/`uncensored-art` providers, so it will NOT interfere
     with the `ninfer` provider used here. (It also relied on the now-removed glasswing stack.)
   - Your host/global config (`~/.config/opencode/opencode.json`) may still point at the removed
     LiteLLM; don't use it for this mode. The `basic_ninfer/opencode.json` is self-contained.
   - MCP servers from your global config are not included here (the glasswing MCP containers
     were removed). Add any MCP endpoints you still run if needed.
