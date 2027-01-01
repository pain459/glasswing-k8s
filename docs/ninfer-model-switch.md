# NInfer model switching (single GPU)

One RTX 4090 = **one resident model at a time**. The model runs as the `ninfer` Deployment in namespace `glasswing` and is exposed through the agentgateway LLM endpoint (`:30105/v1`). Switching is **GitOps-native**: the script updates manifests, commits+pushes, Flux reconciles, the pod restarts and loads the model, then the script **waits and verifies** the switch before exiting.

## Registered gateway models (pick one of these)

These four are registered in the gateway (and in `~/.config/opencode/opencode.json`):

| model-id | notes |
|---|---|
| `qwen4-35b-a3b-gsq-iq3xxs-uncensored` | uncensored (resident) |
| `muse-glimmer-1.5-30b-iq3xxs` | 1M ctx, vision+video |
| `qwen4-35b-a3b-dealign-uncensored` | uncensored (DealignAI weights, tuned MTP + DFlash2, 22.3 GiB) |
| `muse-glimmer-1.5-30b-nvfp4-uncensored` | uncensored (NVFP4, OpenUncensored ablation, 131K ctx) |

> Other profiles exist in `basic_ninfer/config/` (e.g. `qwen4-35b-a3b-gsq`, `qwen4-35b-a3b-ud` — known boot issue) but are **not registered** in the gateway by default. A non-resident / unregistered name fails at the backend until made resident (and registered).

## Commands (Makefile)

```bash
cd /home/ravik/src_git/glasswing-k8s

make ninfer-list      # list switchable profiles
make ninfer-status    # show resident (actually loaded) vs gateway-advertised models

# switch resident model (commit + Flux + rollout + WAIT + verify)
make ninfer-switch MODEL=qwen4-35b-a3b-gsq-iq3xxs-uncensored
make ninfer-switch MODEL=muse-glimmer-1.5-30b-iq3xxs
make ninfer-switch MODEL=qwen4-35b-a3b-dealign-uncensored
make ninfer-switch MODEL=muse-glimmer-1.5-30b-nvfp4-uncensored
```

Equivalent script form:

```bash
bash scripts/switch-model.sh --list
bash scripts/switch-model.sh --status
bash scripts/switch-model.sh muse-glimmer-1.5-30b-iq3xxs
```

## What the switch does

1. Stops any host `basic-ninfer-*` container (GPU exclusivity — host container and k8s pod must never share the GPU).
2. Regenerates `manifests/ninfer/ninfer-config.yaml` from `basic_ninfer/config/config-<profile>/` (`ninfer.ini` + `models.ini`).
3. Patches `manifests/ninfer/ninfer.yaml` (per-profile cache hostPath + image).
4. Commits + pushes, then reconciles Flux and waits for the ninfer rollout (model load can take several minutes).
5. **Verifies (the command blocks until this passes):**
   - polls `ninfer /v1/models` inside the pod until the target model is reported loaded;
   - sends a real chat completion through the gateway (`http://192.168.68.62:30105/v1`) and asserts the served model + non-empty content.
6. Prints a `SWITCH CONFIRMED` banner. **A clean exit = switch confirmed.** A non-zero exit = it did not switch (timeout/mismatch) — check `kubectl logs -n glasswing deploy/ninfer`.

## Confirm manually

```bash
make ninfer-status

# actual loaded model (inside ninfer)
kubectl exec -n glasswing deploy/ninfer -- curl -s -H "Authorization: Bearer $(kubectl get secret ninfer-secrets -n glasswing -o jsonpath='{.data.ninfer-api-key}' | base64 -d)" http://127.0.0.1:8080/v1/models

# gateway-advertised models
curl -s http://192.168.68.62:30105/v1/models -H "Authorization: Bearer test"

# real completion through the gateway
curl -s http://192.168.68.62:30105/v1/chat/completions \
  -H "Content-Type: application/json" -H "Authorization: Bearer test" \
  -d '{"model":"muse-glimmer-1.5-30b-iq3xxs","messages":[{"role":"user","content":"Reply with exactly: OK"}],"max_tokens":8}'
```

## Notes / gotchas

- **Single GPU**: plex was set to CPU-only to free the 4090 for ninfer. Don’t run a host `basic-ninfer-*` container at the same time as the k8s pod.
- **Only the resident model works.** The gateway may list names, but a non-resident model returns `model ... not found` until you switch the resident.
- **opencode**: `switch-model.sh` **syncs the global config's default model automatically** after a confirmed switch (`~/.config/opencode/opencode.json` → provider `glasswing` → `http://192.168.68.62:30105/v1`), so opencode works from **any directory**. Running sessions pick the change up live (config watcher); otherwise pick the resident model in the picker.
- **`qwen4-35b-a3b-ud`** has a known boot issue (vision-residency vs runtime) — see `basic_ninfer/README.md`.
- Source of truth for images/artifacts: `basic_ninfer/compose.yaml` + `basic_ninfer/config/models.lock.json`. Per-model runtime flags: `basic_ninfer/config/config-*/`.
