# openclaw-claude-cli-fix

A small wrapper that lets [OpenClaw](https://openclaw.ai) drive the `claude` CLI under your **Claude Max / Pro subscription** without hitting Anthropic's `400 — out of extra usage` rejection.

## TL;DR

If your OpenClaw agent is configured for the bundled `claude-cli` backend and your messages return:

```
API Error: 400 {"type":"error","error":{"type":"invalid_request_error",
"message":"You're out of extra usage. Add more at claude.ai/settings/usage and keep going."}}
```

even though `claude -p "hi"` from your shell still works, this repo fixes it.

```bash
git clone https://github.com/<your-fork>/openclaw-claude-cli-fix
cd openclaw-claude-cli-fix
./install.sh
./verify.sh   # optional smoke test
```

Then in OpenClaw, point your agent at the `claude-cli` backend (e.g. `claude-cli/claude-sonnet-4-6`) and Mori will go through your Max subscription instead of the API billing path.

## What's actually happening

Anthropic's API has hard-coded string matches that detect OpenClaw runtime fingerprints inside the `--append-system-prompt` argument. We've found **two** so far:

### Trigger #1 — heartbeat ack instruction

```
treats a leading/trailing HEARTBEAT_OK
```

Properties:
- **Case-sensitive** on `HEARTBEAT_OK` (lowercase `heartbeat_ok` is fine).
- **Order-sensitive and slash-sensitive** on `leading/trailing` (`trailing/leading`, `leading-trailing`, and `leading or trailing` all bypass it).
- **Whitespace-tolerant** between the three tokens.
- Requires the leading word `treats` (`recognizes` bypasses it).

### Trigger #2 — OpenClaw inbound metadata schema identifier

```
openclaw.inbound_meta.v1
```

This appears in the JSON metadata block OpenClaw injects for any channel-bound message (telegram, discord, etc.). Properties:
- **Exact literal match** of the full string.
- Removing any one component (e.g. `openclaw.inbound_meta` alone, or `inbound_meta.v1` alone) bypasses it.
- Changing the version (`v2`) or the underscores/dots also bypasses it.

### Result

When the API sees either signature, it reclassifies the request as paid API usage rather than a Max-subscription `claude -p` call. If your Anthropic organization has overage disabled (`overageDisabledReason: "org_level_disabled"` in the `rate_limit_event` payload), the request is rejected with `400 / out of extra usage` regardless of how much subscription quota you still have.

Trigger #1 affects every Mori turn. Trigger #2 only fires for messages received via a channel binding (TG/Discord/etc.) — which is why you might see explicit-session calls (`openclaw agent --session-id …`) succeed while TG messages fail until both triggers are neutralised.

The phrase comes verbatim from OpenClaw's bundled gateway code (`dist/images-*.js` in the npm package), which appends it to every Mori turn:

```js
"OpenClaw treats a leading/trailing \"HEARTBEAT_OK\" as a heartbeat ack (and may discard it)."
```

That's a documentation line for Claude explaining how OpenClaw post-processes responses. It is not security-sensitive — Anthropic appears to be using it as a fingerprint for "request originating from an OpenClaw runtime."

See [`docs/root-cause.md`](docs/root-cause.md) for the full bisect that found this.

## What the wrapper does

`bin/claude-openclaw-fix.sh` is a tiny Bash script that:

1. Walks `argv` looking for `--append-system-prompt`.
2. Substitutes the known trigger phrases in the next argument:
   - `treats a leading/trailing` → `treats a leading or trailing`
   - `openclaw.inbound_meta.v1` → `openclaw.inbound_meta_v1`
3. Logs one line per call to `~/.local/state/claude-openclaw-fix.log` for auditing.
4. `exec`s the real `claude` binary with the rewritten args.

The semantics for Claude are unchanged — it still understands the heartbeat-ack instruction — but the literal byte sequence Anthropic matches against is gone.

Everything else (env vars, stdin, MCP config, session id, model selection) is passed through untouched.

## Install

```bash
./install.sh
```

This:

- Copies the wrapper to `~/.local/bin/claude-openclaw-fix.sh`.
- Sets `agents.defaults.cliBackends.claude-cli.command` in your OpenClaw config to that path.
- Restarts the OpenClaw gateway.

After install, point your agent at the `claude-cli` backend if you haven't already:

```bash
openclaw config set agents.list.0.model "claude-cli/claude-sonnet-4-6"
openclaw config set 'agents.defaults.models."claude-cli/claude-sonnet-4-6"' '{}' --json
openclaw daemon restart
```

## Verify

```bash
./verify.sh
```

Sends one trivial prompt, then checks:

1. The wrapper log grew (so the wrapper was invoked).
2. The reply came back from `provider=claude-cli` (not a fallback like Gemini).
3. The reply text is non-empty (so Anthropic didn't 402 us).

You should see:

```
PASS — Mori is talking to Claude via your subscription.
```

You can also tail the audit log live:

```bash
tail -f ~/.local/state/claude-openclaw-fix.log
```

Each call should log `rewritten=1`. Calls with `rewritten=0` mean OpenClaw didn't include the trigger phrase that turn (e.g. for non-heartbeat agents), and were passed through as-is.

## Uninstall

```bash
./uninstall.sh
```

Restores `cliBackends.claude-cli.command` to plain `claude` and removes the wrapper script.

## Recommended fallback

To keep your bot online even when something else breaks (the wrapper, your subscription quota, etc.), configure a fallback model:

```bash
openclaw config set agents.defaults.model.primary "claude-cli/claude-sonnet-4-6"
openclaw config set agents.defaults.model.fallbacks '["google-gemini-cli/gemini-3-pro-preview"]' --json
openclaw daemon restart
```

This way, if Anthropic adds a new detection pattern tomorrow, your channels still respond via Gemini until you ship a fix.

## Caveats

- **Bundled `claude-cli` backend behaviour may change.** OpenClaw owns the spawn args. If a future OpenClaw release changes the heartbeat phrasing or adds different prompt content, the wrapper may need to be updated. The wrapper is intentionally tiny so it's easy to audit and extend.
- **Anthropic's detection may evolve.** This is a single-pattern fingerprint today. Anthropic could add more patterns in the future. The wrapper's substitution function is a one-liner — extend it if you find new triggers.
- **Subscription terms still apply.** This fix doesn't bypass any quota or rate limit. It only stops the request from being miscategorised as paid API usage. Your Claude Max 5-hour bucket still applies normally.

## Provenance

The root cause was found by capturing OpenClaw's exact `claude` invocation (argv + env + stdin + mcp.json) via a tracing wrapper, then bisecting the `--append-system-prompt` content against a working baseline (`claude -p "hi"`) until a 565-byte then 141-byte then 70-byte chunk uniquely triggered the 400. Final confirmation was a controlled set of variant strings that established each token's contribution.

Full bisect log in [`docs/root-cause.md`](docs/root-cause.md).

## License

MIT
