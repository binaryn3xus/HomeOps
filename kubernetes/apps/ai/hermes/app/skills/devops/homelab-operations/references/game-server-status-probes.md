# Game-server status probes

Use this reference when the user asks whether a hosted game is healthy, joinable, or currently has active players.

## Discovery and verification sequence

1. Record the live timestamp before making a claim about “currently” or “right now.”
2. Find the authoritative workload and service instead of guessing the host:

   ```bash
   kubectl get deploy,statefulset,pod,svc -A -o wide | grep -iE '<game>|game'
   ```

   If the configured kubeconfig has no current context but namespace queries still work, continue with the available in-cluster credentials. Do not conclude that the cluster is unreachable from the missing context alone.
3. Inspect container ports, service protocols, and environment references without printing secret values. Confirm that the API/query port is reachable from the current execution context.
4. Use the game's official query/API protocol in this order:
   - unauthenticated health or lightweight status request;
   - authenticated read-only server-state request;
   - logs only as corroboration when the API does not expose the requested field.
5. Return the actual parsed state, not merely the raw response: player count/capacity, session or map, running/paused state, and tick rate when available.
6. State limitations explicitly. A player-count field does not imply player names are available.

## Authentication handling

- Keep tokens in shell variables or process memory and never print them.
- Probe an unauthenticated state request once when privilege requirements are unknown; an `insufficient_scope` response confirms that authentication is required without changing server state.
- Prefer an application token for Home Assistant, Prometheus, bots, and scheduled monitoring.
- Use passwordless or password login only for an interactive check when allowed. Treat the returned token as short-lived.
- Do not read or display Kubernetes Secret values merely to prove that an API exists. Inspect secret references first; retrieve a secret only when the task truly requires it and the user has authorized that scope.

## Satisfactory dedicated server

Satisfactory 1.0 and later exposes its HTTPS API on the game TCP port, normally `7777`, at:

```text
https://<server>:7777/api/v1
```

The server commonly uses a self-signed certificate, so local probes may need `curl --insecure`. Do not disable certificate verification for traffic crossing an untrusted network; install or terminate with a trusted certificate instead.

### Health check

`HealthCheck` is unauthenticated and proves API availability, but it does not return connected-player count:

```bash
curl --silent --show-error --insecure \
  --header 'Content-Type: application/json' \
  --data '{"function":"HealthCheck","data":{"clientCustomData":"status-probe"}}' \
  'https://<server>:7777/api/v1'
```

### One-off passwordless client probe

When the server has no client-protection password, obtain a short-lived Client token and immediately query state. Keep the token out of output:

```bash
url='https://<server>:7777/api/v1'
login="$(curl --silent --show-error --insecure \
  --header 'Content-Type: application/json' \
  --data '{"function":"PasswordlessLogin","data":{"MinimumPrivilegeLevel":"Client"}}' \
  "$url")"
export LOGIN_RESPONSE="$login"
token="$(python3 -c 'import json,os; print(json.loads(os.environ["LOGIN_RESPONSE"]).get("data",{}).get("authenticationToken", ""))')"

curl --silent --show-error --insecure \
  --header 'Content-Type: application/json' \
  --header "Authorization: Bearer $token" \
  --data '{"function":"QueryServerState","data":{}}' \
  "$url"
```

If no token is returned, print only the sanitized error response. Do not fall back to guessing passwords or extracting an admin password.

### Durable monitoring probe

Generate a dedicated application token from the server console with `server.GenerateAPIToken`, store it in the platform's secret manager, and query:

```bash
curl --silent --show-error --insecure \
  --header "Authorization: Bearer $SATISFACTORY_API_TOKEN" \
  --header 'Content-Type: application/json' \
  --data '{"function":"QueryServerState","data":{}}' \
  'https://<server>:7777/api/v1'
```

Parse these response fields under `.data.serverGameState`:

- `numConnectedPlayers`
- `playerLimit`
- `activeSessionName`
- `isGameRunning`
- `isGamePaused`
- `averageTickRate`
- `totalGameDuration`
- `techTier`

The vanilla server-state API supplies a connected-player count, not a list of player identities. Use log parsing or a purpose-built mod only if names are required, and label that source separately from the authoritative count.

## Monitoring integration choice

- **Home Assistant REST sensor:** best for a simple household-visible count and automations; poll every 30–60 seconds.
- **Prometheus exporter:** best for player-count, tick-rate, uptime, and pause-state history in Grafana.
- **Discord status command:** best for an on-demand human-readable summary; query live rather than caching indefinitely.
- **Maintenance safety gate:** block automated restarts or updates while the authoritative connected-player count is greater than zero.

For all integrations, expose sanitized metrics and status only. Keep API tokens in Kubernetes Secrets, External Secrets, or the destination platform's credential store.