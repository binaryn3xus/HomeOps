# Phase 2 Design Note: Synchronous HA Assist to Hermes (Skippy) Bridge

> [!NOTE]
> Documentation only. Nothing in this document is deployed or implemented in
> Phase 1. Phase 1 keeps all voice handling strictly local (`Voice PE -> HA
> Assist -> Whisper / local intents / Piper`).

## 1. Goal and Guardrails

Allow a user speaking to a Home Assistant Voice Preview Edition satellite to
explicitly address **Skippy** (Hermes) and receive a synchronous spoken reply
synthesized locally by Piper, while preserving every Phase 1 guarantee:

- **Routine smart-home commands stay local** in Home Assistant's built-in
  intent engine (fast, deterministic, works with internet/AI offline).
- **Fail closed by default:** ordinary unmatched transcripts, TV background
  chatter, or misheard commands must **never** be forwarded to Hermes or any
  external LLM. Only explicitly Skippy-addressed requests cross the bridge.
- **No raw audio forwarding:** wake-word detection stays on the Voice Preview
  Edition (`microWakeWord`) and STT/TTS stay on local Wyoming Whisper and
  Piper. Only the post-STT text transcript for an explicitly Skippy-addressed
  turn is sent to Hermes.
- **Authenticated, least-privilege voice identity:** requests require a
  dedicated bearer token and land in a restricted Hermes voice identity/tool
  policy, with minimal transcript persistence/logging.

## 2. Verified Hermes Interface (`nousresearch/hermes-agent:v1.1.2`)

The cluster runs `nousresearch/hermes-agent:v1.1.2` in
`kubernetes/apps/ai/hermes/app/deployment.yaml`.

### Why the Existing Hermes HA Integration Is Not an Assist Conversation Agent

Hermes already receives `HASS_URL` (`http://home-assistant-app.automation.svc.cluster.local:8123`)
and `HASS_TOKEN` (`HASS-Skippy-Token`) via `hermes/app/externalsecret.yaml` and
`hermes/app/setup.sh`. Upstream's `homeassistant` plugin
(`NousResearch/hermes-official-plugins`) uses those credentials in the
**outbound** direction (Hermes -> Home Assistant):

- Agent tools: `ha_list_entities`, `ha_get_state`, `ha_list_services`, and
  `ha_call_service`.
- Gateway listener: subscribes to HA's WebSocket `state_changed` event bus for
  autonomous reactions.

It does **not** implement a Home Assistant `ConversationEntity`
(`homeassistant.components.conversation.ConversationEntity`) or answer
synchronous Assist pipeline turns (`async_process(ConversationInput) -> ConversationResult`).

### Actual Synchronous HTTP Interface in Hermes `v1.1.2`

Inspection of `NousResearch/hermes-agent` tag `v1.1.2` shows a built-in
OpenAI-compatible `aiohttp` API server adapter in:

- `gateway/platforms/api_server.py` (`APIServerAdapter`)
- `gateway/platforms/api_server_openai_routes.py` (`OpenAICompatRoutesMixin`)
- `gateway/platforms/api_server_profile_prefix.py` (`resolve_request_profile`)
- `tools/toolsets.py` (`_get_platform_tools`)

Key verified behaviors:

1. **Listener & Port:**
   - Default bind is `127.0.0.1:8642` (`DEFAULT_HOST`, `DEFAULT_PORT`), disabled
     by default.
   - `kubernetes/apps/ai/hermes/app/deployment.yaml` and `service.yaml` already
     declare container/service port `8642` (`hermes.ai.svc.cluster.local:8642`),
     but `managed-config.yaml` currently only pins `webapp` (`9119`).
   - Enabling in-cluster access requires `platforms.api_server` (or
     `API_SERVER_ENABLED=true`, `API_SERVER_HOST=0.0.0.0`,
     `API_SERVER_PORT=8642`, and `API_SERVER_KEY`).
2. **Per-Profile Routing (`/p/<profile>/...`) & Fail-Closed Auth:**
   - When `gateway.multiplex_profiles` is enabled, secondary profiles are
     addressed under `/p/<profile>/v1/...` (`api_server_profile_prefix.py`).
     Unknown or unserved profiles fail closed with `404` (`profile_unknown`).
   - `APIServerAdapter._expected_api_key()` and `_check_auth()` enforce
     `Authorization: Bearer <token>`. Named secondary profiles **never**
     inherit the `default` profile's `API_SERVER_KEY`; they require their own
     profile-scoped `API_SERVER_KEY` of at least 16 characters
     (`has_usable_secret(key, min_length=16)`), otherwise every request fails
     closed with `401`.
3. **Synchronous Endpoints:**
   - `POST /p/<profile>/v1/chat/completions` (`stream: false`):
     - Request JSON: `{"model": "hermes-agent", "messages": [{"role": "user", "content": "..."}], "stream": false}`.
     - Optional headers: `X-Hermes-Session-Id` (continue a specific session)
       and `X-Hermes-Session-Key` (scope memory per channel/caller).
     - Success (`200`): OpenAI Chat Completions JSON with reply text in
       `choices[0].message.content`, plus `X-Hermes-Session-Id` header.
     - Partial/incomplete: `200` with `finish_reason: "length"` and
       `X-Hermes-Completed: false`; hard failure with no usable text returns
       `502` (`error.code: "agent_incomplete"`).
   - `POST /p/<profile>/v1/responses` (`stream: false`):
     - Request JSON: `{"model": "hermes-agent", "input": "...", "instructions": "...", "store": false}`.
     - Supports `store: false` to avoid persisting response objects in
       `ResponseStore`, and `previous_response_id` / `conversation` if short
       multi-turn follow-ups are desired.
   - `GET /health` and `GET /v1/capabilities`:
     - `_STATIC_FEATURE_FLAGS` explicitly advertises `"audio_api": false` and
       `"realtime_voice": false`, confirming the API server is text-only.
4. **Platform Toolset Scoping:**
   - `APIServerAdapter._build_agent` resolves tools via
     `_get_platform_tools(user_config, "api_server")` (`tools/toolsets.py`),
     reading `platform_toolsets.api_server` from the active profile's
     `config.yaml`.

## 3. Proposed Phase 2 Architecture

```mermaid
flowchart LR
    VPE["Voice Preview Edition\n(on-device microWakeWord)"] -->|Local audio| HA["Home Assistant Assist"]
    HA -->|Wyoming TCP 10300| W["wyoming-whisper\n(ClusterIP)"]
    W -->|Text transcript| HA
    HA -->|Routine home command| Local["HA Built-in Local Intents"]
    HA -->|Explicit Skippy trigger only| Bridge["HA Skippy Conversation Bridge\n(custom ConversationEntity)"]
    Bridge -->|HTTPS/HTTP Bearer + text only| Hermes["Hermes API Server\n/p/voice/v1/responses (ClusterIP:8642)"]
    Hermes -->|Plain spoken reply| Bridge
    Bridge -->|Speech text| HA
    Local -->|Speech text| HA
    HA -->|Wyoming TCP 10200| P["wyoming-piper\n(ClusterIP)"]
    P -->|Local audio| VPE
```

### Routing and Fail-Closed Behavior

Do **not** rely solely on Home Assistant's generic OpenAI Conversation
integration with *"Prefer handling commands locally"*, because HA's stock
fallback forwards **every** unmatched transcript to the LLM.

Two fail-closed routing patterns fit Home Assistant Assist:

1. **Recommended — Dual Wake Word / Separate Pipelines (Voice PE):**
   - **Wake word 1** (e.g., *"Okay Nabu"*): bound to the Phase 1 `Local Assist`
     pipeline (Conversation agent = `Home Assistant` only). Never touches
     Hermes, even on unmatched commands.
   - **Wake word 2** (dedicated Skippy wake word, if trained for
     `microWakeWord`, or a second built-in wake word such as *"Hey Jarvis"*):
     bound to a `Skippy Assist` pipeline whose Conversation agent is the
     Hermes bridge.
2. **Explicit Prefix Gate in a Custom `ConversationEntity`:**
   - A thin Home Assistant custom integration implementing
     `ConversationEntity.async_process(ConversationInput) -> ConversationResult`.
   - With `prefer_local_intents` enabled, HA resolves routine home commands
     locally first.
   - When `async_process` is reached, the bridge checks for an explicit address
     prefix (e.g., `skippy`, `hey skippy`, `ask skippy`).
   - If the prefix is **absent**, the bridge returns an HA `IntentResponse`
     error (`IntentResponseErrorCode.NO_INTENT_MATCH`) locally without calling
     Hermes.
   - If the prefix is **present**, it strips the prefix, sends only the text
     prompt to Hermes with a strict timeout, and returns a concise spoken reply
     (or a short local error message if Hermes is unreachable/times out).

Both patterns can be combined (secondary wake word for hands-free Skippy turns,
plus prefix-gated single-wake-word fallback if desired).

### Security, Identity, Tool Policy, and Logging

- **Authentication:** Store a dedicated `voice` profile `API_SERVER_KEY`
  (>= 32 random bytes) in Azure Key Vault, synced via ExternalSecrets to both
  Home Assistant and the Hermes voice profile. Keep Hermes port `8642`
  `ClusterIP`-only (no HTTPRoute/ingress) and consider a CiliumNetworkPolicy
  allowing port `8642` ingress only from the `home-assistant` pod.
- **Restricted Voice Identity & Tool Policy:**
  - Create a dedicated Hermes profile (e.g., `voice`) rather than targeting the
    `default` SRE/Discord profile.
  - Pin an explicit, minimal `platform_toolsets.api_server` allowlist in that
    profile (for example, read-only lookup/web/memory/note queries). Explicitly
    **exclude** `terminal`, `execute_code`, file mutation tools, `git`/`gh`,
    `kubectl`/`talosctl`, and any high-impact HA actions (locks, garage doors,
    alarms, power-off switches).
  - Add a voice-specific system instruction requesting short, plain-English
    sentences suitable for Piper TTS (no Markdown tables, URLs, or code blocks).
  - **Privilege-boundary caveat:** The existing `hermes` pod in `ai` mounts a
    `cluster-admin` ServiceAccount token and `HOMEOPS_GITHUB_TOKEN` in its
    container environment (`kubernetes/apps/ai/hermes/app/deployment.yaml`).
    Before enabling voice requests against that pod, decide whether profile
    toolset restrictions are sufficient or whether a separate unprivileged
    Hermes voice pod (with `automountServiceAccountToken: false` and no SRE
    secrets) is warranted.
- **Minimal Transcript Logging & No Raw Audio:**
  - Prefer `POST /p/voice/v1/responses` with `"store": false` (or disable
    persistent conversation logging for the `voice` profile) so routine voice
    prompts do not accumulate indefinitely in SQLite/response stores.
  - Do not log raw prompts or responses at `INFO` level in the HA bridge; log
    only metadata (status code, latency, error code) unless temporary debug
    logging is explicitly enabled.
  - Never transmit audio payloads (`input_audio` / WAV) across the bridge.

## 4. Open Questions for Phase 2

1. **Trigger UX:** Use a dedicated secondary wake word on Voice Preview Edition
   (e.g., custom `microWakeWord` *"Skippy"* or built-in *"Hey Jarvis"*), an
   explicit *"Skippy, ..."* text prefix inside a custom `ConversationEntity`,
   or both?
2. **Process Isolation vs. Profile Multiplexing:** Is a multiplexed secondary
   profile (`/p/voice/...`) inside the existing `hermes` pod acceptable given
   its `cluster-admin` SA mount and `HOMEOPS_GITHUB_TOKEN`, or should Phase 2
   deploy a separate low-privilege `hermes-voice` pod?
3. **Allowed Toolset Scope:** Which exact read-only capabilities should
   `skippy-voice` have (e.g., SearXNG web lookup, read-only Obsidian vault
   queries, read-only HA state queries), and should it be completely blocked
   from calling `ha_call_service`?
4. **Latency & Timeout Budget:** What synchronous HTTP timeout (e.g., 10–15 s)
   works cleanly with HA Assist + Voice PE without feeling broken, and should
   `skippy-voice` pin a faster model/low reasoning effort to keep spoken replies
   responsive?
5. **Follow-up Context:** Should each Skippy voice request be completely
   stateless (`store: false`, no `X-Hermes-Session-Id`), or carry a short
   per-satellite TTL (e.g., 60 s) tied to HA's `conversation_id` for brief
   follow-up questions?
6. **HA Custom Component Delivery:** How should the thin HA `ConversationEntity`
   bridge be installed and versioned in HomeOps (e.g., pinned GitOps ConfigMap
   mounted under `/config/custom_components/hermes_assist` vs. a small versioned
   companion repo)?
7. **Setup Script Interaction:** `kubernetes/apps/ai/hermes/app/setup.sh`
   currently copies `shared_managed` secrets (including `HOMEOPS_GITHUB_TOKEN`,
   `UNIFI_API_KEY`, `HASS_TOKEN`, `TALOSCONFIG`) into every `profiles/*/.env`.
   If a multiplexed `voice` profile is used, `setup.sh` must be updated to
   exclude privileged SRE secrets from the `voice` profile's `.env`.
