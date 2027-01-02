# Home Assistant Local Voice Assist Runbook

Local speech-to-text (STT) and text-to-speech (TTS) run outside the Home
Assistant pod as two separate, Flux-managed Wyoming workloads in the
`automation` namespace:

| Component | Path | Image | Service (ClusterIP only) | Storage (`ceph-block`) |
| --- | --- | --- | --- | --- |
| Whisper (STT) | `kubernetes/apps/automation/wyoming-whisper` | `docker.io/rhasspy/wyoming-whisper:3.13.0` (digest-pinned) | `wyoming-whisper.automation.svc.cluster.local:10300` | `wyoming-whisper-data` (`5Gi`) |
| Piper (TTS) | `kubernetes/apps/automation/wyoming-piper` | `docker.io/rhasspy/wyoming-piper:2.5.7` (digest-pinned) | `wyoming-piper.automation.svc.cluster.local:10200` | `wyoming-piper-data` (`2Gi`) |

Both Services are internal `ClusterIP` only (no LoadBalancer, HTTPRoute, or
external DNS), both pods run non-root (`1000:1000`) with a read-only root
filesystem and no Kubernetes API token, and Home Assistant's existing
Deployment (`1 CPU / 2 GiB`), Service, and PVC are untouched.

## Why CPU Baseline (Not Ollama's GPU)

`ollama` in the `ai` namespace already requests exclusive ownership of the
single RTX 2070 on `fleetcom-node4` (`nvidia.com/gpu: "1"`, tainted
`sku=gpu:NoSchedule`, `OLLAMA_KEEP_ALIVE=-1`). Scheduling Whisper or Piper on
that GPU would contend with Ollama or block pod scheduling without adding GPU
time-slicing/MPS complexity.

The three MS-01 control-plane/compute nodes have ample x86_64 CPU and 64 GiB
RAM each. Running `faster-whisper` (`base-int8`, `--beam-size 1`, up to 4 CPU
threads via cgroup quota detection) and Piper (`en_US-lessac-medium`, ONNX on
CPU) gives sub-second to ~1 second response times for short home commands
without touching `fleetcom-node4`.

## Storage Notes

`wyoming-whisper-data` and `wyoming-piper-data` are plain `ceph-block` PVCs
(not backed up by Kopiur, matching `mosquitto-cache` and `ollama-models`)
because downloaded model weights and HuggingFace caches are reproducible. Once
populated on first boot, both pods reuse `/data` across restarts and node
rescheduling without requiring internet access (`wyoming-faster-whisper` v3.13.0
explicitly loads from local cache first before contacting HuggingFace).

## 1. Confirm Both Workloads Are Ready

First startup downloads the configured models into `/data` (~74 MB for
`rhasspy/faster-whisper-base-int8`, ~63 MB for `en_US-lessac-medium`). Wait for
both pods to pass their Wyoming `Describe`/`Info` startup probe:

```sh
kubectl -n automation get pvc,deploy,svc,pods -l 'app.kubernetes.io/name in (wyoming-whisper,wyoming-piper)'
kubectl -n automation logs deploy/wyoming-whisper --tail=50
kubectl -n automation logs deploy/wyoming-piper --tail=50
```

## 2. Add Wyoming Integrations in Home Assistant (UI-Managed)

Keep Assist and Wyoming integration settings UI-managed in Home Assistant
rather than fabricating YAML entries:

1. Open **Settings -> Devices & Services -> Add Integration**.
2. Search for **Wyoming Protocol** and add **Whisper**:
   - **Host:** `wyoming-whisper.automation.svc.cluster.local`
   - **Port:** `10300`
3. Repeat **Add Integration -> Wyoming Protocol** for **Piper**:
   - **Host:** `wyoming-piper.automation.svc.cluster.local`
   - **Port:** `10200`

Confirm both integrations appear with their expected STT (`faster-whisper`) and
TTS (`piper`) entities.

## 3. Configure the Local Assist Pipeline

1. Open **Settings -> Voice assistants -> Add assistant**.
2. Configure the pipeline for fully local command handling:
   - **Name:** `Local Assist` (or your preferred name)
   - **Language:** `English` (`en`)
   - **Conversation agent:** `Home Assistant` (built-in local intent engine — do
     **not** attach an external/cloud AI fallback here)
   - **Speech-to-text:** `faster-whisper` (`en`)
   - **Text-to-speech:** `piper` (`en_US`, voice `en_US-lessac-medium`)
3. Mark this pipeline as **Preferred** (or assign it directly to your voice
   satellites).

## 4. Home Assistant Voice Preview Edition Setup

1. Power on the Home Assistant Voice Preview Edition on your local LAN and
   adopt it via **Settings -> Devices & Services -> ESPHome** (or the Home
   Assistant Companion app onboarding flow).
2. Open the Voice Preview Edition device page in Home Assistant:
   - Assign **Assist pipeline** to your `Local Assist` pipeline.
   - Select a built-in on-device wake word (for example, **Okay Nabu** or
     **Hey Jarvis**).
3. Wake-word detection runs **on-device** via `microWakeWord`; no server-side
   `openWakeWord` pod is needed for Voice Preview Edition satellites.
4. Expose only the entities/areas you want controllable by voice under
   **Settings -> Voice assistants -> Expose**.

## 5. Model and Language Choices

Current defaults are pinned in each Deployment's `args`:

- **Whisper (`wyoming-whisper`):**
  - Default: `--stt-library faster-whisper --model base-int8 --language en --beam-size 1`
    (upstream's x86_64 CPU default `rhasspy/faster-whisper-base-int8`, ~500 MiB
    RSS, sub-second on MS-01 CPUs).
  - Faster / smaller: `tiny-int8` (lower accuracy on room/device names).
  - Higher accuracy: `small-int8` (fits inside the current `2Gi` memory limit;
    adds roughly 0.5–1 s CPU latency per command).
  - Alternative CPU backend: omit `--stt-library` and `--model` (or set `auto`)
    to use `wyoming-faster-whisper` v3.13.0's Sherpa ONNX Fluid Speech Pro
    backend for English; test accuracy and memory before adopting.
  - Multi-language: remove `--language en` (auto-detect) or set another ISO
    639-1 code supported by both Whisper and your HA Assist pipeline.
- **Piper (`wyoming-piper`):**
  - Default: `--voice en_US-lessac-medium` (clear US English neural voice).
  - Other voices can be chosen per pipeline in the HA UI (Piper downloads them
    on demand into `/data`) or pinned as the startup default via `--voice`.
  - The unauthenticated Piper voice web UI (`--web-server`, port `5000`) is
    intentionally left disabled.

Changing a model/voice requires internet access once so the container can cache
the new weights on `/data`.

## 6. Offline Verification (No Internet / No External AI)

Verify that routine smart-home voice commands work with zero internet or AI
dependency:

1. **Pre-cache check:** Run one voice command (or Assist text/voice test) so
   both models are confirmed present in `/data`.
2. **Simulate WAN / AI outage:** Block outbound WAN traffic for the HA/voice
   VLAN (or temporarily disconnect WAN on the test network, or verify with
   external AI integrations disabled/unreachable).
3. **Restart tolerance check (optional):** Restart `wyoming-whisper` and
   `wyoming-piper` while WAN is unavailable and confirm both return to `Ready`
   using the cached PVC weights without hanging on HuggingFace.
4. **End-to-end Voice Preview test:**
   - Say the wake word (e.g., *"Okay Nabu, turn on the office lights"*).
   - Verify the device executes the command and plays Piper's spoken response.
5. **Inspect Assist pipeline trace:**
   - Go to **Settings -> Voice assistants -> (menu) -> Debug** on the `Local
     Assist` pipeline.
   - Confirm the run shows local `stt` (`wyoming`), local `intent`
     (`conversation.home_assistant`), and local `tts` (`wyoming`) with no
     external calls and acceptable latency.
6. **Fail-closed check:** Speak an unsupported request (e.g., *"What is the
   weather in Tokyo?"*). Confirm Home Assistant replies locally that it did not
   understand and does **not** forward the transcript anywhere.

## Phase 2: Hermes (Skippy) Bridge

The proposed design for explicitly Skippy-addressed voice requests is
documented separately in [phase2-hermes-bridge.md](./phase2-hermes-bridge.md)
and is intentionally not implemented in this change.
