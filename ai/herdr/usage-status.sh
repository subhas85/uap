#!/usr/bin/env bash
# herdr tab-bar status (ui.tab_bar_right): Claude Session/Week % + CPU/RAM, read from the
# tokens the claude-usage plugin and sysmeter.sh publish on the "Claude" space.
# Prefixes ⚠ when Week >= 70% (replaces the sidebar colour rule, which can't apply here).
"${HERDR_BIN_PATH:-herdr}" workspace list 2>/dev/null | python3 -c '
import json, re, sys
ws = json.load(sys.stdin)["result"]["workspaces"]
t = next((w.get("tokens") or {} for w in ws if (w.get("tokens") or {}).get("claude_usage")), {})
u, s = t.get("claude_usage", ""), t.get("sys", "")
m = re.search(r"Week (\d+)", u)
warn = "⚠ " if m and int(m.group(1)) >= 70 else ""
print(" · ".join(x for x in (warn + u.replace(" | ", " · "), s) if x.strip()))
'
