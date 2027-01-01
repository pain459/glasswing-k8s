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
./run.sh qwen4-35b-a3b-dealign-uncensored # uncensored (DealignAI weights)
./run.sh muse-glimmer-1.5-30b-nvfp4-uncensored # uncensored NVFP4 (131K ctx)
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
Replace port/model with the one you started (18082/ud, 18084/gsq, 18086/gsq-iq3xxs-uncensored, 18087/museglimmer, 18088/qwen4dealignunc, 18089/museglimmerunc).

## Available models (pinned)

| Model ID | profile | port | notes |
|---|---|---:|---|
| `qwen4-35b-a3b-ud` | `qwen4ud` | 18082 | **Known issue:** current config sets `vision-residency=overlay` but the pinned runtime (`2026-12-04.5`) rejects it (`Vision tower resident on the device only`). Needs config/runtime reconciled before it will boot. |
| `qwen4-35b-a3b-gsq` | `qwen4gsq` | 18084 | recommended general default |
| `qwen4-35b-a3b-gsq-iq3xxs-uncensored` | `qwen4gsq3xxsunc` | 18086 | uncensored; large BF16 n-gram table on disk |
| `muse-glimmer-1.5-30b-iq3xxs` | `museglimmer` | 18087 | 1M ctx, vision+video enabled, thinking on by default |
| `qwen4-35b-a3b-dealign-uncensored` | `qwen4dealignunc` | 18088 | uncensored (DealignAI weights); BF16 n-gram table reused from qwen4gsq3xxsunc dir |
| `muse-glimmer-1.5-30b-nvfp4-uncensored` | `museglimmerunc` | 18089 | uncensored NVFP4 (OpenUncensored ablation); 131K ctx, vision+video |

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

## Use with OpenCode (agentgateway)

1. Start the model (pick one):
   ```bash
   cd /home/ravik/src_git/project_glasswing/basic_ninfer
   cp .env.example .env        # keep NINFER_API_KEY=local-dev-key (or change it)
   ./run.sh qwen4-35b-a3b-gsq  # waits until healthy
   ```

2. Launch OpenCode (universal — works from any directory):
   The global config (`~/.config/opencode/opencode.json`, provider `glasswing` →
   agentgateway `http://192.168.68.62:30105/v1`) is canonical. Switch the resident
   model GitOps-native from the repo root:
   ```bash
   cd /home/ravik/src_git/glasswing-k8s
   make ninfer-switch MODEL=qwen4-35b-a3b-gsq-iq3xxs-uncensored
   ```
   `switch-model.sh` syncs the global opencode config's default model to the new
   resident model after a confirmed switch — no per-directory configs needed.
   See `docs/ninfer-model-switch.md` for the full switch flow.

3. Important notes:
   - The gateway injects the real NINFER_API_KEY; clients may send any bearer.
   - The ninfer-autoswitch plugin (`~/.config/opencode/plugins/ninfer-autoswitch.ts`) only
     triggers for the `uncensored-art` provider (VRAM exclusivity); selecting the
     global `glasswing` model stops the art stack.
   - Per-directory `opencode*.json` variants were REMOVED (2026-12-31): every directory
     inherits the global agentgateway config, and `make ninfer-switch` keeps the global
     config's default model aligned with the resident model.
   - `basic_ninfer/config/` + `config/models.lock.json` remain the source of truth for
     ninfer runtime flags and pinned artifacts (consumed by `scripts/switch-model.sh`).
   - MCP servers come from the global config (agentgateway, 5 targets).
