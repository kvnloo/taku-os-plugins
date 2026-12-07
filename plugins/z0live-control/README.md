# z0live Control

A Taku agent plugin for z0live. With it, a spoken phone task such as "reply to Mom on WhatsApp" runs on a Taku background screen and never on display 0. Kevin keeps a live preview of that screen in Ripple Desk or Elements instead of switching apps.

It ships a Codex skill (`skills/z0live-control/SKILL.md`) and a stdio MCP server (`server.sh`, `/system/bin/sh` only) with four tools:

| Tool | What it does |
|---|---|
| `screen_owner_check` | The screen-owner pre-check, run before every phone task. It returns one of three verdicts: `act` (with Taku's agent display id, always above 0), `wait` (the app is in front of the person on display 0, or no agent display exists yet), or `unknown` (display state could not be read). The agent display comes only from `/data/local/agentos/virtual-display/display.id`, the same source the Capability Facade's `displays.status` uses, so casting or OEM virtual displays never count. |
| `z0live_status` | Whether z0live is installed and whether it is the default assistant. Read-only. |
| `z0live_voice` | Starts a z0live call through its published `z0live.action.START` intent. Only use it when asked. |
| `mirror_screens` | Lists background screens that have a `taku-mirror` socket. When `Z0LIVE_TAKU_BRIDGE_URL` points at the taku-os `adapters/z0live-bridge` preview server, each screen also gets snapshot, MJPEG and WebSocket URLs. |

Every tool returns `structuredContent` as `{ok:true,result}` or `{ok:false,error:{code,message,retryable}}`. Unavailable data is an error with a code (`UNSUPPORTED_PLATFORM`, `MIRROR_UNAVAILABLE`, `APP_NOT_INSTALLED`, `START_FAILED`), never an empty or zero answer.

Running the task itself (launching an app on a background workspace and submitting the composer) is the job of Taku's built-in `taku-open-access` skill, or of the bridge's `taku_task_submit` from a desktop broker. This plugin never sends input to any display.

## Test

```sh
python3 plugins/z0live-control/tests/test_server.py   # fake Android tools; jsonschema optional
```

## Packaging

The registry publishes from `examples/<name>/` through `scripts/package-example.py`. Moving this folder there and running the script gives `packages/z0live-control-1.0.0.zip` plus `index/z0live-control/1.0.0.json`. That step was left for the maintainer, so this PR keeps to `plugins/z0live-control/`.
