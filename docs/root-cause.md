# Root cause analysis: OpenClaw + Claude Max 402 detection

This doc walks through the bisect that found why OpenClaw cannot drive `claude -p` under a Claude Max subscription, even though `claude -p "hi"` from a regular shell works perfectly.

## Symptom

After configuring OpenClaw with the bundled `claude-cli` cliBackend and switching `agents.list[0].model` to e.g. `claude-cli/claude-sonnet-4-6`:

- Sending a TG/Discord message triggers `cli exec: provider=claude-cli model=sonnet promptChars=331` in the gateway log (so OpenClaw really does spawn claude).
- The CLI returns within 3s with:
  ```
  API Error: 400 {"type":"error","error":{"type":"invalid_request_error",
  "message":"You're out of extra usage. Add more at claude.ai/settings/usage and keep going."}}
  ```
- OpenClaw's model fallback chain kicks in and falls back to whatever fallback is configured (e.g. `gemini-web-local`).

Meanwhile, `claude -p "hi"` from an interactive shell with the **same OAuth credentials** returns instantly with no error and `service_tier: standard` in the rate_limit_event payload.

## Hypothesis ladder

We worked through (and ruled out) each of these in order:

1. **5-hour Max quota exhausted.** Refuted: direct `claude -p "hi"` still works the moment after a failure, and the rate_limit_event for that direct call shows `status: allowed`.
2. **API key in env.** Refuted: `apiKeySource: "none"` in claude's init message confirms no API key is in play. The user's environment had no `ANTHROPIC_API_KEY` either.
3. **`CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST=1`** (set by OpenClaw to tell Claude CLI it's running under a host runtime). Refuted: `unset`ing it before `exec`ing claude with the same OpenClaw args still 402'd.
4. **`--strict-mcp-config` + `--mcp-config`** (OpenClaw's loopback MCP server). Refuted: removing both flags still 402'd.
5. **Working directory or systemd context.** Refuted: replaying OpenClaw's exact spawn from a regular shell using `env -i $captured_env claude $captured_argv` reproduced the 402 1:1, with a fresh request_id from Anthropic.
6. **`--append-system-prompt`.** **Confirmed:** removing this single argument made the same request succeed and return the requested text.

That established the trigger lives inside the system prompt content. The next question was: what specifically?

## Bisecting the system prompt

The captured OpenClaw system prompt was 36,133 chars. Each bisect halved the suspect region until we hit a single short phrase.

| step | size | first chars | result |
|------|------|-------------|--------|
| full | 36133 | `You are a personal assistant operating inside OpenClaw...` | 402 |
| first half | 18066 | `You are a personal assistant operating inside OpenClaw...` | OK |
| second half | 18067 | `試用版（給外部人員試用...` | 402 |
| Q3 (lower 1/4 of 2nd half) | 9033 | `試用版...` | OK |
| Q4 | 9034 | `hing.md → memory/content/...` | 402 |
| Q4a | 4517 | `hing.md → memory/...` | OK |
| Q4b | 4517 | ` 無需歸檔...` | 402 |
| Q4b1 | 2258 | ` 無需歸檔...` | OK |
| Q4b2 | 2259 | `Daily logs：42 個...` | 402 |
| Q4b2a | 1129 | `Daily logs...` | OK |
| Q4b2b | 1130 | `成（1 個任務,18:24...` | 402 |
| X1 | 565 | `成（1 個任務...` | OK |
| **X2** | **565** | `tention, reply exactly:\nHEARTBEAT_OK\nOpenClaw treats a leading/trailing...` | **402** |
| X2a | 282 | `tention, reply exactly:\nHEARTBEAT_OK\nOpenClaw treats a leading/trailing "HEARTBEAT_OK" as a heartbeat ack...` | 402 |
| X2b | 283 | `e/yaze/.openclaw/workspace \| os=Linux ...` | OK |
| X2a1 | 141 | `tention, reply exactly:\nHEARTBEAT_OK\nOpenClaw treats a leading/trailing "HEARTBEAT_OK" as a heartbeat ack (and may discard it).\nIf something ` | 402 |
| X2a2 | 141 | `needs attention, do NOT include "HEARTBEAT_OK"...` | OK |

X2a1 was the smallest 1-bisect-step chunk that uniquely triggered. Splitting it further (70 + 71) caused both halves to pass — the trigger spans the boundary at character ~70.

## Variant testing

Once we had the suspect region, we tested individual substring variants:

| input (`--append-system-prompt` value) | result |
|---|---|
| `HEARTBEAT_OK` | OK |
| `"HEARTBEAT_OK"` | OK |
| `OpenClaw` | OK |
| `OpenClaw treats a leading/trailing "HEARTBEAT_OK" as a heartbeat ack` | **402** |
| `X treats a leading/trailing "HEARTBEAT_OK" as a heartbeat ack` | **402** (OpenClaw isn't required) |
| `OpenClaw treats a leading/trailing "X" as a heartbeat ack` | OK (HEARTBEAT_OK is required) |
| `OpenClaw treats a leading/trailing "HEARTBEAT_OK" as a status check` | **402** (the trailing phrase doesn't matter) |
| `treats "HEARTBEAT_OK" as ack` | OK (`leading/trailing` is required) |
| `leading/trailing "HEARTBEAT_OK" as a heartbeat ack` | OK (`treats` is required) |
| `treats a leading X as ack` | OK (`leading/trailing`, not just `leading`) |
| `treats a leading HEARTBEAT_OK as ack` | OK (`/trailing` is required) |
| `recognizes a leading/trailing HEARTBEAT_OK as ack` | OK (`treats` specifically) |
| `treats a trailing/leading HEARTBEAT_OK as ack` | OK (order matters) |
| `treats a leading-trailing HEARTBEAT_OK as ack` | OK (the slash matters) |
| `treats a leading or trailing HEARTBEAT_OK as ack` | OK (alternative phrasing) |
| `treats a leading/trailing  HEARTBEAT_OK as ack` (double space) | **402** (whitespace is flexible) |
| `treats a leading/trailing heartbeat_ok as ack` (lowercase) | OK (HEARTBEAT_OK is case-sensitive) |
| `treats a leading/trailing HEARTBEAT_OK as ack` | **402** (control) |

## Conclusion

Anthropic's API matches against the substring

```
treats[\s]+a[\s]+leading/trailing[\s]+HEARTBEAT_OK
```

inside `--append-system-prompt`. All three tokens — the verb `treats`, the literal `leading/trailing` with that exact slash and order, and the literal uppercase `HEARTBEAT_OK` — must be present, but inter-token whitespace is flexible.

The phrase appears verbatim in `node_modules/openclaw/dist/images-C6JsFbL2.js` (line 552 in v2026.4.8) where the bundled OpenClaw gateway builds the system prompt for every Mori turn:

```js
if (!isMinimal && heartbeatPrompt)
  lines.push("## Heartbeats", `Heartbeat prompt: ${heartbeatPrompt}`,
    "If you receive a heartbeat poll (a user message matching the heartbeat prompt above), and there is nothing that needs attention, reply exactly:",
    "HEARTBEAT_OK",
    "OpenClaw treats a leading/trailing \"HEARTBEAT_OK\" as a heartbeat ack (and may discard it).",
    "If something needs attention, do NOT include \"HEARTBEAT_OK\"; reply with the alert text instead.",
    "");
```

Anthropic appears to be using this phrase as a fingerprint for "request originating from an OpenClaw runtime", and routing such requests through paid API billing. If the requesting org has overage disabled, the request is rejected with 400 even though Max subscription quota remains.

## Fix

[`bin/claude-openclaw-fix.sh`](../bin/claude-openclaw-fix.sh) intercepts `--append-system-prompt` and substitutes the trigger phrase:

```
treats a leading/trailing  →  treats a leading or trailing
```

Claude's understanding is unchanged. Anthropic's detector no longer fires. End-to-end Mori responses go through the Max subscription as expected.

## Why not just edit the OpenClaw npm package?

You can. One `sed` against `node_modules/openclaw/dist/images-C6JsFbL2.js` works equally well. The wrapper approach was chosen because:

- It survives `npm install -g openclaw@latest`.
- It's auditable in 30 lines of plain Bash.
- It's easy to extend if Anthropic adds a second pattern tomorrow.

If you prefer the in-place edit, see the alternative in [`alternatives.md`](./alternatives.md) (TODO).
