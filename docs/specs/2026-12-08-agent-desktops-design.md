# Agent desktops: one small virtual desktop for each agent, on the agent's own box

Status: proposed, 2026-12-08. Not built yet. `tigervnc-standalone-server` and `xvfb` are installed on the reference box (for the benchmark); `apply.sh` does not install them yet.

## Goal

- Agents run on one always-on Linux box. The operator connects from Windows, macOS or Linux (Herdr desktop app for terminals).
- An agent that needs a browser or a small GUI app gets its own virtual desktop on the same box. The browser downloads land on the same disk as the agent, so the agent can use the files at once.
- The operator can watch any agent desktop from any OS, with no client install.
- Smallest RAM and disk cost for the most capability.

## Measurements on the reference box (2026-12-08)

Ubuntu 24.04, 4 vCPU, 16 GB. PSS (proportional set size, shared libraries counted fairly). Chrome 157, one tab (`en.wikipedia.org/wiki/Linux`), 20 s after load, two runs each. Script: `bench.sh` in the session scratchpad, logic copied below.

| Part | PSS |
|---|---|
| Xvnc display, 1600x1000x24 (TigerVNC 1.13, VNC built in) | 53 MB |
| Xvfb display, same size (no viewer) | 52 MB |
| i3 with a 2-line config | 2 MB |
| Chrome, visible, one tab | 550–580 MB |
| Chrome `--headless=new`, same tab | 453–481 MB |
| Current human desktop: xrdp + sesman + chansrv + Xorg | about 41 MB |
| One Claude Code session | 150–420 MB |

Results:

1. A visible desktop costs about 130 MB more for each agent than headless Chrome (display + WM + headed Chrome).
2. Xvnc costs the same as Xvfb. Use Xvnc: the VNC viewer comes free.
3. The browser is 90% of the cost. The window manager choice (i3, XFCE, none) is noise. XFCE adds 200–450 MB for a full session, which is the only big desktop-layer cost.
4. RDP is not heavy (41 MB). Remove it for reliability (blank-session bugs on reconnect), not for RAM.

## Options

| Option | RAM for each agent | Viewer from any OS | Downloads on agent's disk | Isolation | Setup |
|---|---|---|---|---|---|
| **A. Xvnc + i3-min + Chrome profile, noVNC viewer (recommended)** | ~600 MB | Browser tab (noVNC) | Yes | Soft (same user) | Ubuntu packages: `tigervnc-standalone-server`, `novnc`, `websockify` |
| B. KasmVNC instead of Xvnc + noVNC | ~600 MB (est.) | Browser tab, better encoding | Yes | Soft | `.deb` from GitHub, not in Ubuntu repo; breaks the RFB spec |
| C. Headless Chrome + CDP only, no display | ~470 MB | None (screencast via CDP only) | Yes | Soft | Nothing new |
| D. Container per agent (`trycua/cua-xfce`, webtop) | ~1 GB+ | Browser tab | Only with a bind mount | Strong | 7.35 GB image; Docker |
| E. One shared Chrome, a tab for each agent | ~150 MB per tab | One view | Yes | None | Agents fight over focus and pop-ups; shared cookies |
| F. Xpra seamless + HTML5 client | ~600 MB (est.) | Browser tab | Yes | Soft | HTML5 file transfer is limited; more parts |

## Recommended design (option A)

```
operator (Win / Mac / Linux)
  ├── Herdr desktop app ──ssh──> herdr-core on the box ──> agent terminals (hc)
  └── browser tab ──tailnet https──> noVNC (websockify) ──> Xvnc :N
                                                               └── i3-min ── Chrome (profile N)
                                                                              └── ~/Downloads (shared)
```

One command, `agent-desktop`, owns the life of each desktop:

| Command | Effect |
|---|---|
| `agent-desktop start <name>` | Pick a free display `:2x`. Start Xvnc on localhost only, i3 with the agent config, Chrome with profile `~/.agent-desktops/<name>/chrome`, CDP (Chrome DevTools Protocol) on a free local port. Print `DISPLAY`, the CDP port and the viewer URL. |
| `agent-desktop ls` | Name, display, RAM, age, viewer URL. |
| `agent-desktop stop <name>` | Stop Chrome, i3 and Xvnc. Keep the profile (sign-ins stay). |

Rules:

- **Start on demand, stop when done.** A desktop that is not running costs 0 MB. Budget on a 16 GB box: 4–6 desktops at the same time next to about 10 agent sessions.
- **Downloads are shared.** Every profile sets `download.default_directory` to `~/Downloads`. An agent that needs its own folder passes a subfolder.
- **Two ways to drive the browser.** CDP (Playwright, chrome-devtools MCP) for DOM work, which is fast and cheap. `DISPLAY=:N` with `xdotool` and screenshots for pixel work and non-browser apps.
- **Viewer stays on the tailnet.** Xvnc and websockify listen on `127.0.0.1`. `tailscale serve` publishes the noVNC page over HTTPS to the tailnet only. No public port.
- **i3-min config:** no bar, no keybindings for agents to trip on, pop-ups and dialogs float (same rules as `os/i3/i3-config.tmpl`).
- **Herdr link:** label the agent's terminal with its viewer URL (`hc label <t> desktop=<url>`). The Herdr app has no web view (not in the docs, checked 2026-12-08), so the URL opens in a normal browser tab.

Limits:

- Soft isolation only. All desktops run as one Linux user, so an agent can read another agent's browser profile. Do not sign a shared profile into an account that only one agent may use. Use option D when strong isolation is needed.
- Same-host browsers share a fingerprint (fonts, screen size, hardware). This matters only for sites that block automation.

## RDP

1. Keep xrdp until agent desktops have run for two weeks.
2. Then decide: remove xrdp and i3 for the human, or keep them for manual admin. For a human view, start a desktop named `operator` with the same command.
3. Removing xrdp ends the blank-session and `xrdp-sesman` restart problems in `docs/RUNBOOK.md`.

## Not chosen

- XFCE: highest desktop RAM and no agent capability that i3 lacks. AT-SPI (accessibility bus) already runs under i3.
- Containers: right for strong isolation or many machines. Too heavy for one operator's box. The 7.35 GB image alone is a problem on a 115 GB disk.

## Benchmark logic

For each mode: start the display, start i3 with `default_border pixel 1`, start Chrome with a fresh profile on the test URL, wait 20 s, sum `Pss:` from `/proc/<pid>/smaps_rollup` for the server, the WM and the whole Chrome process tree.

## Sources

- Ubuntu 26.04 desktop RAM test: https://computingforgeeks.com/desktop-environment-ram-usage/
- cua XFCE container: https://cua.ai/docs/cua/reference/desktop-sandbox/linux-container/xfce
- Anthropic computer-use demo stack (Xvfb, mutter, tint2, noVNC): https://ndurner.github.io/anthropic-computer-use-agent
- One display, profile and VNC port for each agent (~300 MB each): https://klymentiev.com/blog/virtual-desktops-for-ai-agents
- KasmVNC differences from TigerVNC: https://github.com/kasmtech/KasmVNC
- Xpra HTML5 client: https://github.com/Xpra-org/xpra-html5
- Herdr docs (no web or VNC view): https://herdr.dev/llms.txt
