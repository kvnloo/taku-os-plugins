#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Host tests for the z0live-control MCP server, run against fake Android tools.

Usage: python3 plugins/z0live-control/tests/test_server.py
"""
import json
import os
import socket
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

PLUGIN = Path(__file__).resolve().parents[1]
ROOT = PLUGIN.parents[1]

DUMPSYS = """ACTIVITY MANAGER ACTIVITIES (dumpsys activity activities)
Display #0 (activities from top to bottom):
  * Task{1 #1500 type=home}
      topResumedActivity=ActivityRecord{126953312 u0 {person}/.Main t1500}
Display #11 (activities from top to bottom):
      topResumedActivity=ActivityRecord{2 u0 com.agent.only/.Main t9}
"""


def tool(path: Path, name: str, body: str) -> None:
    target = path / name
    target.write_text("#!/bin/sh\n" + body)
    target.chmod(target.stat().st_mode | stat.S_IXUSR)


class Server:
    def __init__(self, displays="0\n11", person="com.android.launcher", installed=True, holder="app.zer0.z0live",
                 am_output="Starting: Intent { act=z0live.action.START }", sockets=None, bridge=None, android=True,
                 agent_display: str | None = "11"):
        self.dir = tempfile.TemporaryDirectory()
        self.bin = Path(self.dir.name) / "bin"
        self.bin.mkdir()
        display_file = Path(self.dir.name) / "display.id"
        if agent_display is not None:
            display_file.write_text(agent_display + "\n")
        self.log = Path(self.dir.name) / "am.log"
        if android:
            tool(self.bin, "cmd", f"""case "$1 $2" in
  "display get-displays") printf '%s\\n' '{displays}' ;;
  "role get-role-holders") printf '%s\\n' '{holder}' ;;
  *) exit 1 ;;
esac\n""")
            tool(self.bin, "dumpsys", "cat <<'EOF'\n" + DUMPSYS.replace("{person}", person) + "EOF\n")
            tool(self.bin, "pm", f"""[ "{'yes' if installed else 'no'}" = yes ] && echo package:app.zer0.z0live; exit 0\n""")
            tool(self.bin, "am", f'echo "$@" >> "{self.log}"; echo "{am_output}"\n')
        self.env = {"PATH": f"{self.bin}:/usr/bin:/bin", "TAKU_MIRROR_SOCKET_DIR": sockets or str(Path(self.dir.name) / "missing"),
                    "TAKU_AGENT_DISPLAY_FILE": str(display_file)}
        if bridge:
            self.env["Z0LIVE_TAKU_BRIDGE_URL"] = bridge

    def run(self, *calls):
        lines = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2024-11-05"}},
                 {"jsonrpc": "2.0", "method": "notifications/initialized"}]
        for index, (name, arguments) in enumerate(calls, start=2):
            lines.append({"jsonrpc": "2.0", "id": index, "method": "tools/call", "params": {"name": name, "arguments": arguments}})
        out = subprocess.run(["/bin/sh", str(PLUGIN / "server.sh")], input="\n".join(map(json.dumps, lines)) + "\n",
                             capture_output=True, text=True, check=True, timeout=10, env=self.env)
        messages = [json.loads(line) for line in out.stdout.splitlines()]
        assert messages[0]["result"]["serverInfo"]["name"] == "z0live-control"
        return messages[1:]

    def close(self):
        self.dir.cleanup()


def structured(message):
    return message["result"]["structuredContent"]


class ScreenOwnerCheck(unittest.TestCase):
    def check(self, server, args=None):
        try:
            return structured(server.run(("screen_owner_check", args or {}))[0])
        finally:
            server.close()

    def test_acts_on_agent_display_never_zero(self):
        result = self.check(Server())["result"]
        self.assertEqual((result["verdict"], result["displayId"]), ("act", 11))
        self.assertEqual(result["displayIds"], [0, 11])
        self.assertEqual(result["personApp"], "com.android.launcher")

    def test_waits_when_app_is_in_front_of_person(self):
        result = self.check(Server(person="com.whatsapp"), {"package": "com.whatsapp"})["result"]
        self.assertEqual((result["verdict"], result["displayId"]), ("wait", 0))

    def test_waits_without_agent_display(self):
        result = self.check(Server(displays="0"))["result"]
        self.assertEqual((result["verdict"], result["displayId"]), ("wait", None))
        self.assertIn("workspaces/launch", result["why"])

    def test_other_virtual_displays_are_not_agent_targets(self):
        # Canary regression: an OEM/casting display (549) exists but Taku has no agent display.
        for agent in (None, "", "0", "77", "11;reboot"):
            result = self.check(Server(displays="0\n549", agent_display=agent))["result"]
            self.assertEqual((result["verdict"], result["displayId"]), ("wait", None), agent)

    def test_unknown_when_displays_unreadable(self):
        result = self.check(Server(displays=""))["result"]
        self.assertEqual((result["verdict"], result["displayId"]), ("unknown", None))

    def test_unsupported_platform_is_an_error(self):
        envelope = self.check(Server(android=False))
        self.assertEqual(envelope["error"]["code"], "UNSUPPORTED_PLATFORM")

    def test_rejects_injection_in_package(self):
        envelope = self.check(Server(), {"package": "x;reboot"})
        self.assertEqual(envelope["error"]["code"], "INVALID_PARAMS")


class Voice(unittest.TestCase):
    def test_status(self):
        server = Server(holder="com.google.android.googlequicksearchbox")
        try:
            result = structured(server.run(("z0live_status", {}))[0])["result"]
        finally:
            server.close()
        self.assertEqual(result, {"package": "app.zer0.z0live", "installed": True, "defaultAssistant": False,
                                  "assistantHolder": "com.google.android.googlequicksearchbox"})

    def test_start_uses_published_intent_only(self):
        server = Server()
        try:
            start, bad = server.run(("z0live_voice", {"action": "start"}), ("z0live_voice", {"action": "end"}))
            sent = server.log.read_text()
        finally:
            server.close()
        self.assertTrue(structured(start)["ok"])
        self.assertEqual(structured(bad)["error"]["code"], "INVALID_PARAMS")
        self.assertEqual(sent.strip(), "start -a z0live.action.START -n app.zer0.z0live/app.lawnchair.zer0.voice.z0live.Z0LiveCommandActivity")

    def test_start_reports_missing_app_and_am_errors(self):
        for server, code in ((Server(installed=False), "APP_NOT_INSTALLED"), (Server(am_output="Error: Activity class does not exist"), "START_FAILED")):
            try:
                message = server.run(("z0live_voice", {"action": "start"}))[0]
            finally:
                server.close()
            self.assertTrue(message["result"]["isError"])
            self.assertEqual(structured(message)["error"]["code"], code)


class Mirror(unittest.TestCase):
    def test_missing_socket_dir_is_unavailable_not_empty(self):
        server = Server()
        try:
            envelope = structured(server.run(("mirror_screens", {}))[0])
        finally:
            server.close()
        self.assertEqual(envelope["error"]["code"], "MIRROR_UNAVAILABLE")

    def test_lists_sockets_with_preview_urls(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as sockets:
            bound = []
            for name in ("taku-mirror", "taku-mirror-w1", "taku-mirror-BAD"):
                sock = socket.socket(socket.AF_UNIX)
                sock.bind(os.path.join(sockets, name))
                bound.append(sock)
            Path(sockets, "taku-mirror-notasocket").write_text("")
            server = Server(sockets=sockets, bridge="http://studio.local:8797/")
            try:
                result = structured(server.run(("mirror_screens", {}))[0])["result"]
            finally:
                server.close()
                for sock in bound:
                    sock.close()
        self.assertTrue(result["previewConfigured"])
        self.assertEqual([s["screenKey"] for s in result["screens"]], ["default", "w1"])
        self.assertEqual(result["screens"][1]["preview"], {"snapshot": "http://studio.local:8797/v1/mirror/w1/frame.jpg",
                                                          "stream": "http://studio.local:8797/v1/mirror/w1/stream",
                                                          "websocket": "ws://studio.local:8797/v1/mirror/w1/ws"})


class Protocol(unittest.TestCase):
    def test_tools_list_and_unknowns(self):
        lines = [{"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
                 {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "rm_rf", "arguments": {}}},
                 {"jsonrpc": "2.0", "id": 3, "method": "nope"}]
        out = subprocess.run(["/bin/sh", str(PLUGIN / "server.sh")], input="\n".join(map(json.dumps, lines)) + "\n",
                             capture_output=True, text=True, check=True, timeout=10)
        listed, unknown_tool, unknown_method = map(json.loads, out.stdout.splitlines())
        self.assertEqual([t["name"] for t in listed["result"]["tools"]], ["screen_owner_check", "z0live_status", "z0live_voice", "mirror_screens"])
        self.assertEqual(unknown_tool["error"]["code"], -32602)
        self.assertEqual(unknown_method["error"]["code"], -32601)


class Manifest(unittest.TestCase):
    def test_codex_manifest_matches_registry_schema_and_layout(self):
        manifest = json.loads((PLUGIN / ".codex-plugin/plugin.json").read_text())
        try:
            import jsonschema
        except ImportError:
            self.skipTest("jsonschema not installed (CI installs it)")
        jsonschema.Draft202012Validator(json.loads((ROOT / "plugins/manifest.schema.json").read_text())).validate(manifest)
        self.assertTrue((PLUGIN / manifest["skills"] / "z0live-control/SKILL.md").is_file())
        self.assertIsInstance(json.loads((PLUGIN / manifest["mcpServers"]).read_text())["mcpServers"], dict)
        self.assertEqual(json.loads((PLUGIN / "taku-plugin.json").read_text())["version"], manifest["version"])


if __name__ == "__main__":
    unittest.main()
