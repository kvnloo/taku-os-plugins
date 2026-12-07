#!/system/bin/sh
# SPDX-License-Identifier: Apache-2.0
# z0live-control MCP server (stdio, one JSON-RPC message per line).
# Tools:
#   screen_owner_check {package?}   may an agent act now, and on which display? (never display 0 for agents)
#   z0live_status {}                is z0live installed, and is it the default assistant?
#   z0live_voice {action:"start"}   open a z0live voice call (only on an explicit spoken/typed request)
#   mirror_screens {}               background screens that have a taku-mirror socket, plus preview URLs
# Missing data is an error with a code, never an empty or zero answer.

PKG="app.zer0.z0live"
COMPONENT="app.zer0.z0live/app.lawnchair.zer0.voice.z0live.Z0LiveCommandActivity"
SOCKETS="${TAKU_MIRROR_SOCKET_DIR:-/data/local/agentos/runtime/sockets}"
BRIDGE="${Z0LIVE_TAKU_BRIDGE_URL:-}"
AGENT_DISPLAY_FILE="${TAKU_AGENT_DISPLAY_FILE:-/data/local/agentos/virtual-display/display.id}"

esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\r\n\t'; }
reply() { printf '{"jsonrpc":"2.0","id":%s,"result":%s}\n' "$1" "$2"; }
rpc_error() { printf '{"jsonrpc":"2.0","id":%s,"error":{"code":%s,"message":"%s"}}\n' "$1" "$2" "$(esc "$3")"; }
# Tool results: structuredContent carries {ok,result|error}; isError marks failures for the agent.
ok() { reply "$1" "{\"content\":[{\"type\":\"text\",\"text\":\"$(esc "$2")\"}],\"structuredContent\":{\"ok\":true,\"result\":$3}}"; }
fail() { reply "$1" "{\"isError\":true,\"content\":[{\"type\":\"text\",\"text\":\"$2: $(esc "$3")\"}],\"structuredContent\":{\"ok\":false,\"error\":{\"code\":\"$2\",\"message\":\"$(esc "$3")\",\"retryable\":${4:-false}}}}"; }
arg() { printf '%s' "$1" | sed -n "s/.*\"arguments\"[[:space:]]*:[[:space:]]*{[^}]*\"$2\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p"; }
has() { command -v "$1" >/dev/null 2>&1; }

screen_owner_check() {
  id=$1; want=$(arg "$2" package)
  if [ -n "$want" ] && ! printf '%s' "$want" | grep -Eq '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$'; then fail "$id" INVALID_PARAMS 'package must be an Android package name'; return; fi
  has cmd || { fail "$id" UNSUPPORTED_PLATFORM 'cmd is unavailable; display state is unknown'; return; }
  ids=$(cmd display get-displays --ids-only 2>/dev/null | tr -d '\r') || ids=""
  if ! printf '%s\n' "$ids" | grep -q '^0$'; then
    ok "$id" 'unknown: display list could not be read' '{"verdict":"unknown","displayId":null,"why":"Display state could not be read. Treat as unsafe."}'; return
  fi
  # Package in front of the person on display 0 (first topResumedActivity inside the Display #0 block).
  person=$(dumpsys activity activities 2>/dev/null | sed -n '/^Display #0 /,/^Display #[1-9]/p' | sed -n 's/.*topResumedActivity=ActivityRecord{[^ ]* [^ ]* \([^/ ]*\)\/.*/\1/p' | sed -n 1p)
  # Only Taku's own background display counts (same source as the facade's displays.status).
  # Other displays above 0 (casting, OEM virtual displays) are not agent targets.
  agent=""
  if [ -r "$AGENT_DISPLAY_FILE" ]; then
    item=$(tr -d '\r\n ' < "$AGENT_DISPLAY_FILE")
    case "$item" in ''|*[!0-9]*|0) ;; *) printf '%s\n' "$ids" | grep -qx "$item" && agent=$item ;; esac
  fi
  list=$(printf '%s\n' "$ids" | grep -E '^[0-9]+$' | tr '\n' ',' | sed 's/,$//')
  personjson=null; [ -n "$person" ] && personjson="\"$(esc "$person")\""
  if [ -n "$want" ] && [ "$want" = "$person" ]; then
    ok "$id" "wait: $want is on display 0" "{\"verdict\":\"wait\",\"displayId\":0,\"why\":\"$(esc "$want") is already on display 0. Moving it would take the screen from the person.\",\"displayIds\":[$list],\"personApp\":$personjson}"
  elif [ -n "$agent" ]; then
    ok "$id" "act: agent display $agent" "{\"verdict\":\"act\",\"displayId\":$agent,\"why\":\"Agent display $agent is active; display 0 stays with the person.\",\"displayIds\":[$list],\"personApp\":$personjson}"
  else
    ok "$id" 'wait: no agent display yet' "{\"verdict\":\"wait\",\"displayId\":null,\"why\":\"No active agent display is available. Launch the app with workspaces/launch so Taku creates a background screen; never use display 0.\",\"displayIds\":[$list],\"personApp\":$personjson}"
  fi
}

z0live_status() {
  id=$1
  has pm && has cmd || { fail "$id" UNSUPPORTED_PLATFORM 'pm or cmd is unavailable'; return; }
  installed=false; pm list packages "$PKG" 2>/dev/null | grep -qx "package:$PKG" && installed=true
  holder=$(cmd role get-role-holders --user 0 android.app.role.ASSISTANT 2>/dev/null | tr -d '\r\n') || holder=""
  default=false; [ "$holder" = "$PKG" ] && default=true
  holderjson=null; [ -n "$holder" ] && holderjson="\"$(esc "$holder")\""
  ok "$id" "z0live installed=$installed default=$default" "{\"package\":\"$PKG\",\"installed\":$installed,\"defaultAssistant\":$default,\"assistantHolder\":$holderjson}"
}

z0live_voice() {
  id=$1; action=$(arg "$2" action)
  [ "$action" = start ] || { fail "$id" INVALID_PARAMS 'action must be "start"; z0live publishes no other intent'; return; }
  has am && has pm || { fail "$id" UNSUPPORTED_PLATFORM 'am or pm is unavailable'; return; }
  pm list packages "$PKG" 2>/dev/null | grep -qx "package:$PKG" || { fail "$id" APP_NOT_INSTALLED "$PKG is not installed"; return; }
  out=$(am start -a z0live.action.START -n "$COMPONENT" 2>&1)
  case "$out" in
    *Error*|*Exception*) fail "$id" START_FAILED "$(printf '%s' "$out" | sed -n 1p)" true ;;
    *) ok "$id" 'z0live call starting' '{"started":true,"action":"start"}' ;;
  esac
}

mirror_screens() {
  id=$1
  [ -d "$SOCKETS" ] || { fail "$id" MIRROR_UNAVAILABLE "$SOCKETS does not exist; VirtualDisplayHost is not running"; return; }
  items=""; for path in "$SOCKETS"/taku-mirror "$SOCKETS"/taku-mirror-*; do
    [ -S "$path" ] || continue
    name=${path##*/}; key=default; [ "$name" = taku-mirror ] || key=${name#taku-mirror-}
    printf '%s' "$key" | grep -Eq '^(default|[a-z][a-z0-9-]{0,31})$' || continue
    if [ -n "$BRIDGE" ]; then
      base=$(esc "${BRIDGE%/}"); ws=$(printf '%s' "$base" | sed 's/^http/ws/')
      urls="{\"snapshot\":\"$base/v1/mirror/$key/frame.jpg\",\"stream\":\"$base/v1/mirror/$key/stream\",\"websocket\":\"$ws/v1/mirror/$key/ws\"}"
    else urls=null; fi
    items="$items${items:+,}{\"screenKey\":\"$key\",\"socket\":\"$(esc "$path")\",\"preview\":$urls}"
  done
  ok "$id" "mirror screens listed" "{\"screens\":[$items],\"previewConfigured\":$([ -n "$BRIDGE" ] && echo true || echo false)}"
}

TOOLS='[{"name":"screen_owner_check","description":"Before any phone task: may an agent act now, and on which display? Returns act (agent display id > 0), wait, or unknown. Display 0 is the person'"'"'s screen and is never an agent target.","inputSchema":{"type":"object","properties":{"package":{"type":"string","description":"App the task needs, e.g. com.whatsapp"}},"additionalProperties":false}},{"name":"z0live_status","description":"Is the z0live voice assistant installed, and is it the default assistant?","inputSchema":{"type":"object","properties":{},"additionalProperties":false}},{"name":"z0live_voice","description":"Start a z0live voice call. Only when the person explicitly asks for it.","inputSchema":{"type":"object","properties":{"action":{"type":"string","enum":["start"]}},"required":["action"],"additionalProperties":false}},{"name":"mirror_screens","description":"List Taku background screens that stream through taku-mirror, with Ripple/Elements preview URLs when the z0live bridge is configured.","inputSchema":{"type":"object","properties":{},"additionalProperties":false}}]'

while IFS= read -r line; do
  id=$(printf '%s' "$line" | sed -n 's/.*"id"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p')
  [ -n "$id" ] || continue
  case "$line" in
    *'"initialize"'*) reply "$id" '{"protocolVersion":"2024-11-05","capabilities":{"tools":{}},"serverInfo":{"name":"z0live-control","version":"1.0.0"}}' ;;
    *'"tools/list"'*) reply "$id" "{\"tools\":$TOOLS}" ;;
    *'"tools/call"'*)
      tool=$(printf '%s' "$line" | sed -n 's/.*"params"[[:space:]]*:[[:space:]]*{[[:space:]]*"name"[[:space:]]*:[[:space:]]*"\([a-z0-9_]*\)".*/\1/p')
      case "$tool" in
        screen_owner_check|z0live_status|z0live_voice|mirror_screens) "$tool" "$id" "$line" ;;
        *) rpc_error "$id" -32602 'Unknown tool' ;;
      esac ;;
    *) rpc_error "$id" -32601 'Method not found' ;;
  esac
done
