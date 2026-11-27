# Local mail/calendar MCP servers

Replaces the claude.ai account connectors (Gmail, Google Calendar, Microsoft 365)
with MCP servers that run on this machine and keep their OAuth tokens locally.
Nothing mail-related is linked to the claude.ai account.

| | claude.ai connectors (default) | Local MCP servers (this folder) |
|---|---|---|
| Where tokens live | The claude.ai account | This machine (OS keyring / local files) |
| Available on claude.ai web / mobile | Yes | No — Claude Code on this machine only |
| OAuth app | Anthropic's / provider's | Your own Entra app / Google Cloud client |
| Access level here | Full (send, trash, relabel) | Read + draft. No send, delete or move |

**Limit to be aware of:** mail Claude reads still goes to the model as conversation
context. "Local" moves the account link and tokens, not the data flow.

Files in this folder:

| File | Purpose |
|---|---|
| `ms365-tools.txt` | Tool allowlist for the Outlook server (copy to `~/.config/mcp-local/`) |
| `entra-graph-scopes.json` | Delegated Graph permissions for the Entra app registration |
| `verify-ms365.py` | Stdio probe: lists exposed tools, asserts no send/delete/move tool leaked, reads one message |

---

## Step 1 — Hide the claude.ai connectors from Claude Code

Add to `~/.claude/settings.json`:

```json
{ "env": { "ENABLE_CLAUDEAI_MCP_SERVERS": "false" } }
```

Verify (fresh process): `claude mcp list` shows no `claude.ai …` entries. A running
session keeps them until restarted.

This only hides them from Claude Code. To unlink them from the account, disconnect
them in claude.ai → Settings → Connectors (manual, browser only).

Note: plugins can bring their own HTTP MCP entries (e.g. the `design` plugin lists
`plugin:design:gmail`, `plugin:design:slack`, …). Those are not account connectors
and stay inert until authenticated; disable the plugin via `/plugin` if unwanted.

---

## Step 2 — Microsoft 365 / Outlook

Server: [`Softeria/ms-365-mcp-server`](https://github.com/Softeria/ms-365-mcp-server)
(MIT, actively maintained), pinned to `0.191.1`.

Rejected: `ryaker/outlook-mcp` (no license), `elyxlz/microsoft-mcp` (stale).

### 2a. Create your own Entra app

By default the Softeria server signs in through **Softeria's** multi-tenant app.
Use your own so no third-party app holds a consent in your tenant.

```bash
az ad app create \
  --display-name "UAP local MCP - Outlook" \
  --sign-in-audience AzureADMyOrg \
  --is-fallback-public-client true \
  --public-client-redirect-uris "http://localhost" \
  --required-resource-accesses @entra-graph-scopes.json
```

| Setting | Why |
|---|---|
| `AzureADMyOrg` | Single-tenant: only your org's accounts can sign in |
| Public client, `http://localhost`, no secret | Device-code / desktop sign-in; nothing secret to leak |
| `User.Read`, `offline_access`, `Mail.ReadWrite`, `Calendars.Read` (delegated) | Acts as the signed-in user only |
| No `Mail.Send` | The server cannot send even if a send tool were enabled |

`Mail.ReadWrite` is the narrowest Graph scope that allows drafts (there is no
draft-only scope); it technically allows move/delete, so the **tool allowlist** is
what keeps those out. No admin consent is granted: each user consents for
themselves at first sign-in. If the tenant blocks user consent, sign-in fails with
"Need admin approval"; an admin can then run
`az ad app permission admin-consent --id <appId>`.

Check the permissions landed:

```bash
az ad app show --id <appId> --query "requiredResourceAccess[0].resourceAccess[].id" -o tsv
```

### 2b. Register the server with Claude Code

```bash
mkdir -p ~/.config/mcp-local && cp ms365-tools.txt ~/.config/mcp-local/
claude mcp add -s user ms365 \
  -e MS365_MCP_CLIENT_ID=<appId> \
  -e MS365_MCP_TENANT_ID=<tenantId> \
  -- npx -y @softeria/ms-365-mcp-server@0.191.1 --org-mode \
     --enabled-tools-file ~/.config/mcp-local/ms365-tools.txt \
     --extra-scopes User.Read \
     --expected-username <you@yourdomain>
```

| Flag | Why |
|---|---|
| `@0.191.1` | Pinned: an `npx -y` latest would run whatever is published next with your mailbox token |
| `--org-mode` | Work/school account |
| `--enabled-tools-file` | Exposes only 20 tools: read mail/attachments, 4 draft tools, read calendar |
| `--extra-scopes User.Read` | **Required.** The allowlist alone doesn't request `User.Read`, but login verification calls `/me` → `403` without it |
| `--expected-username` | Refuses tokens for any other account (e.g. an admin account cached by mistake) |

Check the effective permissions before signing in:

```bash
npx -y @softeria/ms-365-mcp-server@0.191.1 --org-mode \
  --enabled-tools-file ~/.config/mcp-local/ms365-tools.txt --extra-scopes User.Read \
  --list-permissions
# effectivePermissions should be: Calendars.Read, Mail.ReadWrite (+ User.Read via extra-scopes)
```

### 2c. Sign in once (device code)

Run the same command as in 2b, with `--login` added, directly in a shell with the
two env vars set:

```bash
MS365_MCP_CLIENT_ID=<appId> MS365_MCP_TENANT_ID=<tenantId> \
  npx -y @softeria/ms-365-mcp-server@0.191.1 --org-mode \
  --enabled-tools-file ~/.config/mcp-local/ms365-tools.txt --extra-scopes User.Read \
  --expected-username <you@yourdomain> --login
```

Open `https://login.microsoft.com/device`, enter the code (expires in ~15 min),
sign in as the expected user, accept the consent prompt. Expected output:

```
{"success":true,"message":"Login successful","userData":{...}}
```

The token is cached in the OS credential store (falls back to a file).

### 2d. Verify

```bash
claude mcp list | grep ms365          # ✔ Connected (process starts; not proof of access)
MS365_MCP_CLIENT_ID=<appId> MS365_MCP_TENANT_ID=<tenantId> \
  EXPECTED_USER=<you@yourdomain> python3 -I verify-ms365.py
```

`verify-ms365.py` prints the exposed tool list, fails if `send-mail`,
`send-draft-message`, `delete-mail-message` or `move-mail-message` is exposed, and
reads one message. After restarting Claude Code, `mcp__ms365__verify-login`,
`mcp__ms365__list-mail-messages` and `mcp__ms365__list-calendars` should all work.

### Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `Login successful but Graph API access failed: 403` | `User.Read` not consented. Add `--extra-scopes User.Read` to both the registered command and the `--login` run, sign in again |
| "Need admin approval" at consent | Tenant blocks user consent: admin runs `az ad app permission admin-consent --id <appId>` |
| `✔ Connected` but tools fail | `claude mcp list` only checks the process starts; run `verify-ms365.py` |
| Wrong account signed in | `--logout`, then `--login` again; `--expected-username` blocks the wrong one from being used |

### Maintenance and rollback

- **Upgrade:** bump the pinned version in `claude mcp add` after reading the
  release notes; re-run `--list-permissions` and `verify-ms365.py`.
- **Re-login:** `--login` again (refresh token normally lasts until revoked or idle
  for 90 days).
- **Remove:**
  ```bash
  npx -y @softeria/ms-365-mcp-server@0.191.1 --logout   # clears cached token
  claude mcp remove -s user ms365
  az ad app delete --id <appId>                         # removes the app + consents from the tenant
  ```
- **Restore claude.ai connectors:** delete `ENABLE_CLAUDEAI_MCP_SERVERS` from
  `~/.claude/settings.json` and restart Claude Code.

---

## Step 3 — Gmail (pending)

Server: [`taylorwilsdon/google_workspace_mcp`](https://github.com/taylorwilsdon/google_workspace_mcp)
(MIT, actively maintained), `uvx workspace-mcp==2.7.0`, with
`--tools gmail calendar` and either `--read-only` or per-service permissions for
read + draft. Rejected: `GongRzhe/Gmail-MCP-Server` (archived).

Prerequisite (manual, Google Cloud console):

1. Create a project, enable **Gmail API** and **Google Calendar API**.
2. OAuth consent screen: **External**, leave in **Testing**, add yourself as a test user.
3. Credentials → Create OAuth client ID → **Desktop app** → download the JSON.
4. Save as `~/.config/mcp-local/google-client.json`, `chmod 600`. Never commit it.

Personal `@gmail.com` + Testing mode: refresh tokens expire after **7 days**, so
expect a weekly re-login (or publish the app). Workspace accounts with an
**Internal** app don't have this limit.

Registration and verification steps get added here once it's set up.
