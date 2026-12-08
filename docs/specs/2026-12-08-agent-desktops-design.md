# Agent desktops: one small virtual desktop for each agent, on the agent's own box

Status: built 2026-12-08 as component `os/agent-desktop` (`apply.sh agent-desktop`). Tested on the reference box: two desktops at once (496 MB and 289 MB), CDP control, the profile lock, a download into the shared `~/Downloads`, a clean stop. The viewer needs a VNC password (`agent-desktop password`) and listens on localhost only.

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

## What others run (research, 2026-12-08)

| Project | Display | WM / desktop | Viewer | Browser model | Notes |
|---|---|---|---|---|---|
| Anthropic computer-use demo | Xvfb | mutter + tint2 | noVNC | one per container | reference for Claude computer use |
| E2B Desktop (and its Surf agent) | Xvfb | XFCE | x11vnc + noVNC, stream URL | one per sandbox | hosted; screenshot-action loop |
| Modal Browser Use example | Xvfb 1280x720 | none stated | x11vnc + websockify + noVNC | one sandbox per task, ends after the task | headless by default, headed only to watch |
| Vercel AI SDK computer-use template | Xvnc | openbox | noVNC + websockify | one per sandbox | same shape as option A |
| Kernel `kernel-images` (Apache-2.0) | headful Chromium | openbox + tint2 | noVNC, or WebRTC from Neko ("much faster than VNC") | one per deployment | asks for 8 GB per image; records MP4 |
| "Deck" (klymentiev.com, one 32 GB server) | Xvfb `:20`, `:21`… | Fluxbox | VNC per deck in a dashboard | one Chrome profile per agent | ~300 MB per deck, 8 decks; API, then CDP, then vision |
| WrapVM | Xvfb | XFCE | web viewer on 6080 | one shared Chrome, CDP 9222 | `agent-browser` for CDP, `agent-desktop` for AT-SPI |
| Manus-style open sandboxes (ai-manus, AIO) | Xvfb | — | x11vnc + websockify | one per sandbox | downloads read back through a file API |

Findings:

1. The common stack is a virtual X display, a small window manager, Chrome with CDP and noVNC. Option A is this stack with fewer parts: Xvnc does the work of Xvfb plus x11vnc in one process.
2. XFCE appears in hosted products, where the cost is the customer's. Self-hosters on one server use Fluxbox, openbox or mutter.
3. Most projects give each agent its own browser. A shared Chrome (WrapVM) saves RAM but agents collide.
4. Container projects need a file API to get downloads back. Option A does not, because the agent and the browser share one disk.
5. Tokens cost more than RAM. Accessibility-tree snapshots over CDP (Playwright MCP, `agent-browser`) use far fewer tokens than screenshots. Agents should use screenshots only when the DOM route fails.
6. Problems that others reported with long-lived Chrome: restore banners after a crash, self-updates, and MV3 extension service workers that stop.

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
- **Control order (from the "Deck" project):** a CLI or API when one exists, then CDP with accessibility snapshots, then screenshots with `xdotool`. Each step costs more tokens than the one before.
- **Chrome hygiene:** start each Chrome with `--no-first-run --no-default-browser-check --disable-session-crashed-bubble --hide-crash-restore-bubble`. Updates come only from apt, and needrestart must not restart a running desktop.
- **Viewer upgrade path:** noVNC first. If the view lags, change to WebRTC (Neko, as in `kernel-images`). Nothing else in the design changes.
- **Herdr link:** label the agent's terminal with its viewer URL (`hc label <t> desktop=<url>`). The Herdr app has no web view (not in the docs, checked 2026-12-08), so the URL opens in a normal browser tab.

Limits:

- Soft isolation only. All desktops run as one Linux user, so an agent can read another agent's browser profile. Do not sign a shared profile into an account that only one agent may use. Use option D when strong isolation is needed.
- Same-host browsers share a fingerprint (fonts, screen size, hardware). This matters only for sites that block automation.

## User experience: learned from OpenAI dots, xAI Grok Bot and Meta Muse (2026-12-08)

| Product | Computer | Watching | Sign-in |
|---|---|---|---|
| OpenAI dots | one cloud computer per agent | "Your dot's browser" opens a split pane; "Take over", then "Done" | a private sign-in form, outside the conversation; optional saved passwords, asked before reuse |
| xAI Grok Bot | one Linux VM per account, shared by all bots; one screen per bot | agent-computer view; take control, hand back | the person takes over for passwords, 2FA and CAPTCHAs; masked "secure secret request" |
| Meta Muse | one Linux VM per user ("you and your Muse share") | Chromium you can "watch and take over at any point" | passwords in a locked container; the "Sentinel" agent swaps stand-in tokens for real credentials on the way out |

What agent-desktop copies:

1. **One link, no client.** The agent runs `agent-desktop url <name>` and gives the person the link. The link opens the live desktop in a browser tab from any device on the tailnet. The person can take control at any time and tells the agent when they are done. This is the "take over / Done" flow, with chat as the hand-back.
2. **Credentials never enter the conversation.** `agent-desktop login <desktop> <site>` reads secrets from the vault inside its own process and gives the browser a session cookie (Cloudflare Access) or types into the login form over CDP. The agent sees only "signed in" or an error. This is the Muse "Sentinel" pattern with a vault in place of a locked container.
3. **The person does the steps that need a human:** MFA, passkeys, CAPTCHAs, first sign-in to an SSO account. They do these through the same link.
4. **Shared files, separate screens,** as in Grok Bot: one box and one `~/Downloads`, one screen and browser profile for each agent. As Grok Bot warns, separate agents are not a security boundary.
5. **Idle browsers cost nothing:** dots put an idle browser to sleep. Here, stop the desktop. The profile and sessions stay.

## Sign-in design

- Site list: `~/.config/agent-desktop/sites.conf` (on this box, a link to `~/uap.local/agent-desktop/sites.conf`). It holds secret names, never secrets. Format: `sites.conf.example`.
- Kinds: `cf-access` (service token to `CF_Authorization` cookie) and `form` (username and password typed into the page). Several lines with one site name run in order, for example `cf-access` then `form`.
- Agent profiles do not save passwords (`credentials_enable_service: false`). Sessions (cookies) stay in the profile until the site ends them. Run `login` again then.
- The viewer listens only on the Tailscale address (not the LAN).
- **Links expire.** `agent-desktop url <name> [--ttl 1h]` makes a new random token for each link; a websockify token plugin (`agent_desktop_tokens.py`) refuses it after the TTL. A watcher in the desktop closes open viewers within 15 s once no link is valid. `agent-desktop revoke <name>` ends every link at once. Tested 2026-12-08: a 20 s link connected, was dropped at 34 s, and did not reconnect; an unknown token got no screen.
- Keep agent credentials in a vault of their own, apart from staff passwords, so they can be shared with the people who build and test with agents without sharing anything else.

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
- E2B Desktop template: https://e2b.dev/docs/template/examples/desktop
- Modal, Browser Use over VNC: https://modal.com/docs/examples/computer_use_vnc
- Vercel AI SDK computer-use template: https://vercel.com/templates/other/ai-sdk-computer-use
- Kernel images: https://github.com/kernel/kernel-images
- WrapVM: https://www.everydev.ai/tools/wrapvm
- Manus-style sandbox: https://docsearch.algolia.com/mcp/docs/repo/simpleyyt/ai-manus
- Browser MCP token costs: https://testdino.com/blog/playwright-mcp-token-cost
- Cloud browser comparison: https://browser-use.com/posts/best-browser-infrastructure-for-ai-agents
