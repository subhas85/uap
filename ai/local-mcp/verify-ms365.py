"""Probe the local ms365 MCP server over stdio.

Env: MS365_MCP_CLIENT_ID, MS365_MCP_TENANT_ID, EXPECTED_USER, optional MS365_TOOLS_FILE.
Run: python3 -I verify-ms365.py
"""
import json, os, subprocess

TOOLS_FILE = os.environ.get("MS365_TOOLS_FILE", os.path.expanduser("~/.config/mcp-local/ms365-tools.txt"))
FORBIDDEN = {"send-mail", "send-draft-message", "delete-mail-message", "move-mail-message"}
cmd = ["npx", "-y", "@softeria/ms-365-mcp-server@0.191.1", "--org-mode",
       "--enabled-tools-file", TOOLS_FILE, "--extra-scopes", "User.Read",
       "--expected-username", os.environ["EXPECTED_USER"]]
p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL, text=True)

def rpc(i, method, params=None):
    msg = {"jsonrpc": "2.0", "method": method, "params": params or {}}
    if i is not None:
        msg["id"] = i
    p.stdin.write(json.dumps(msg) + "\n"); p.stdin.flush()
    while i is not None:
        r = json.loads(p.stdout.readline())
        if r.get("id") == i:
            return r

try:
    rpc(1, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                          "clientInfo": {"name": "verify-ms365", "version": "1"}})
    rpc(None, "notifications/initialized")
    names = sorted(t["name"] for t in rpc(2, "tools/list")["result"]["tools"])
    print(f"{len(names)} tools: {', '.join(names)}")
    leaked = FORBIDDEN & set(names)
    assert not leaked, f"write tools exposed: {leaked}"
    r = rpc(3, "tools/call", {"name": "list-mail-messages",
                              "arguments": {"top": 1, "select": ["receivedDateTime"]}})
    res = r.get("result", {})
    assert "error" not in r and not res.get("isError"), r
    v = json.loads(res["content"][0]["text"]).get("value", [])
    assert v, "no messages returned"
    print("OK: read 1 message, received", v[0]["receivedDateTime"])
finally:
    p.kill()
