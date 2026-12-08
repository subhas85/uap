#!/usr/bin/env bash
#
# apply.sh — render UAP templates from ~/uap.local/identity.yaml and deploy.
#
# Usage:
#   apply.sh                  # apply every component in identity.components_enabled
#   apply.sh plymouth i3      # apply only the named components
#   apply.sh --dry-run                  # render + show what would change; install nothing
#   apply.sh --no-sudo                  # skip steps that need root
#   apply.sh --force-claude-settings    # overwrite existing ~/.claude/settings.json (claude-settings component only)
#   apply.sh --force-herdr-config       # overwrite existing ~/.config/herdr/config.toml (herdr component only)
#
# See ~/uap/setup/DESIGN.md for the contract.
#
set -euo pipefail

# --- Config / paths -------------------------------------------------------

UAP_DIR="${UAP_DIR:-$HOME/uap}"
LOCAL_DIR="${LOCAL_DIR:-$HOME/uap.local}"
IDENTITY="$LOCAL_DIR/identity.yaml"
RENDER_DIR="$LOCAL_DIR/rendered"
SCHEMA_VERSION=1

DRY_RUN=0
NO_SUDO=0
FORCE_CLAUDE_SETTINGS=0
FORCE_HERDR_CONFIG=0
COMPONENTS_REQUESTED=()

# --- Helpers --------------------------------------------------------------

log()  { printf '\033[1;36m[apply.sh]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[apply.sh]\033[0m WARN: %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[apply.sh]\033[0m ERROR: %s\n' "$*" >&2; exit 1; }

need() {
    command -v "$1" >/dev/null 2>&1 || die "'$1' is required but not installed."
}

run_sudo() {
    if [ "$NO_SUDO" = 1 ]; then
        log "[--no-sudo] would run: sudo $*"
    else
        sudo "$@"
    fi
}

# apt_install — install only the missing packages from the list. Runs
# `apt-get update` exactly once per apply.sh invocation (lazy).
APT_UPDATED=0
apt_install() {
    local pkgs=("$@") missing=()
    local pkg
    for pkg in "${pkgs[@]}"; do
        dpkg -s "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
    done
    [ "${#missing[@]}" -eq 0 ] && return 0

    if [ "$APT_UPDATED" = 0 ]; then
        log "apt-get update (once per run)..."
        run_sudo apt-get update -qq
        APT_UPDATED=1
    fi
    log "apt installing: ${missing[*]}"
    run_sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing[@]}"
}

_resolve_watchdog() {
    # Resolve install_watchdog="auto" to true/false based on sesman policy.
    case "$INSTALL_WATCHDOG" in
        true)  echo "true" ;;
        false) echo "false" ;;
        auto)
            case "$SESMAN_POLICY" in
                U|UB) echo "true" ;;
                *)    echo "false" ;;
            esac ;;
        *)     echo "false" ;;
    esac
}

# Download + install JetBrains Mono Nerd Font (the patched variant) into
# the operator's ~/.local/share/fonts/. The apt package `fonts-jetbrains-mono`
# is the regular (non-patched) font; the Nerd Font ships separately on GitHub.
install_jetbrains_nerd_font() {
    if fc-list 2>/dev/null | grep -qi 'JetBrainsMono Nerd'; then
        log "fonts: JetBrainsMono Nerd Font already installed"
        return 0
    fi
    log "fonts: downloading JetBrainsMono Nerd Font from GitHub releases"
    local dest="$HOME_DIR/.local/share/fonts/JetBrainsMono"
    install -d "$dest"
    local tmpzip
    tmpzip=$(mktemp --suffix=.zip)
    curl -fsSL -o "$tmpzip" \
        https://github.com/ryanoasis/nerd-fonts/releases/latest/download/JetBrainsMono.zip
    apt_install unzip
    unzip -oq "$tmpzip" -d "$dest"
    rm -f "$tmpzip"
    fc-cache -f "$dest" >/dev/null
    log "fonts: JetBrainsMono Nerd Font installed to $dest"
}

# Parse args
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)                DRY_RUN=1;                shift ;;
        --no-sudo)                NO_SUDO=1;                shift ;;
        --force-claude-settings)  FORCE_CLAUDE_SETTINGS=1;  shift ;;
        --force-herdr-config)     FORCE_HERDR_CONFIG=1;     shift ;;
        -h|--help)                sed -n '3,13p' "$0";      exit 0 ;;
        --*)        die "unknown flag: $1" ;;
        *)          COMPONENTS_REQUESTED+=("$1"); shift ;;
    esac
done

# --- Prereqs --------------------------------------------------------------

need envsubst
need yq
[ -f "$IDENTITY" ] || die "no identity file at $IDENTITY. Run the wizard first."

# Validate schema version
file_schema=$(yq '.schema_version' "$IDENTITY")
[ "$file_schema" = "$SCHEMA_VERSION" ] \
    || die "identity.yaml schema_version is '$file_schema', apply.sh expects '$SCHEMA_VERSION'."

# --- Export identity values as env vars for envsubst ---------------------

export OS_NAME OS_NAME_LOWER TAGLINE HOSTNAME HOME_DIR
export USERNAME OPERATOR_EMAIL OPERATOR_ROLE
export PALETTE FONT_NAME FONT_SIZE
export BG_HEX BG_ALT_HEX BG_R BG_G BG_B
export FG_HEX FG_DIM_HEX
export ACCENT_HEX URGENT_HEX GREEN_HEX YELLOW_HEX PURPLE_HEX CYAN_HEX
export BORDER_HEX INACTIVE_HEX
export MOD_KEY WORKSPACE_COUNT GTK_THEME
export WORKSPACE_HUB_NAME PERMISSION_MODE
export RDP_LCID SESMAN_POLICY INSTALL_RECONNECTWM INSTALL_WATCHDOG WATCHDOG_INTERVAL_SECONDS WATCHDOG_CLIPBOARD_ACTIVE_PROBE TCP_KEEPALIVE MAX_BPP
export SUBWORKSPACES_BLOCK HUB_LAYOUT_NOTE

OS_NAME=$(yq         '.os.name'              "$IDENTITY")
OS_NAME_LOWER=$(yq   '.os.name_lower'        "$IDENTITY")
TAGLINE=$(yq         '.os.tagline'           "$IDENTITY")
HOSTNAME=$(yq        '.os.hostname'          "$IDENTITY")

USERNAME=$(yq        '.operator.username'    "$IDENTITY")
OPERATOR_EMAIL=$(yq  '.operator.email'       "$IDENTITY")
OPERATOR_ROLE=$(yq   '.operator.role'        "$IDENTITY")
HOME_DIR="/home/${USERNAME}"

PALETTE=$(yq         '.theme.palette'        "$IDENTITY")
FONT_NAME=$(yq       '.theme.font'           "$IDENTITY")
FONT_SIZE=$(yq       '.theme.font_size'      "$IDENTITY")
BG_HEX=$(yq          '.theme.bg_hex'         "$IDENTITY")
BG_ALT_HEX=$(yq      '.theme.bg_alt_hex'     "$IDENTITY")
BG_R=$(yq            '.theme.bg_r'           "$IDENTITY")
BG_G=$(yq            '.theme.bg_g'           "$IDENTITY")
BG_B=$(yq            '.theme.bg_b'           "$IDENTITY")
FG_HEX=$(yq          '.theme.fg_hex'         "$IDENTITY")
FG_DIM_HEX=$(yq      '.theme.fg_dim_hex'     "$IDENTITY")
ACCENT_HEX=$(yq      '.theme.accent_hex'     "$IDENTITY")
URGENT_HEX=$(yq      '.theme.urgent_hex'     "$IDENTITY")
GREEN_HEX=$(yq       '.theme.green_hex'      "$IDENTITY")
YELLOW_HEX=$(yq      '.theme.yellow_hex'     "$IDENTITY")
PURPLE_HEX=$(yq      '.theme.purple_hex'     "$IDENTITY")
CYAN_HEX=$(yq        '.theme.cyan_hex'       "$IDENTITY")
BORDER_HEX=$(yq      '.theme.border_hex'     "$IDENTITY")
INACTIVE_HEX=$(yq    '.theme.inactive_hex'   "$IDENTITY")

MOD_KEY=$(yq           '.wm.mod_key'                  "$IDENTITY")
WORKSPACE_COUNT=$(yq   '.wm.workspace_count'          "$IDENTITY")
GTK_THEME=$(yq         '.theme.gtk_theme'             "$IDENTITY")

WORKSPACE_HUB_NAME=$(yq '.ai.workspace_hub_name'      "$IDENTITY")
PERMISSION_MODE=$(yq    '.ai.permission_mode'         "$IDENTITY")

RDP_LCID=$(yq             '.locale.rdp_lcid'             "$IDENTITY")
SESMAN_POLICY=$(yq        '.xrdp.sesman_policy'          "$IDENTITY")
INSTALL_RECONNECTWM=$(yq  '.xrdp.install_reconnectwm'    "$IDENTITY")
INSTALL_WATCHDOG=$(yq          '.xrdp.install_watchdog // "auto"'         "$IDENTITY")
WATCHDOG_INTERVAL_SECONDS=$(yq '.xrdp.watchdog_interval_seconds // 30'    "$IDENTITY")
WATCHDOG_CLIPBOARD_ACTIVE_PROBE=$(yq '.xrdp.watchdog_clipboard_active_probe // false' "$IDENTITY")
TCP_KEEPALIVE=$(yq             '.xrdp.tcp_keepalive // true'              "$IDENTITY")
MAX_BPP=$(yq                   '.xrdp.max_bpp // 24'                      "$IDENTITY")

# Who may reach 3389. Enforced by install_xrdp via ufw (see configure_rdp_firewall).
#   tailscale-only — only the tailnet interface (default; UAP's intended posture)
#   lan            — only the primary interface's own subnet
#   any            — anywhere. No firewall is enabled.
RDP_SCOPE=$(yq '.network.rdp_scope // "tailscale-only"' "$IDENTITY")
case "$RDP_SCOPE" in
    tailscale-only|lan|any) ;;
    *) die "identity.network.rdp_scope must be 'tailscale-only', 'lan' or 'any' (got '$RDP_SCOPE')" ;;
esac

# How subworkspaces are materialised inside the hub (QUESTIONNAIRE Q7.6):
#   create  — real directories under ~/<hub>/ (default; the hub IS the layout)
#   symlink — link pre-existing ~/<ws> folders into the hub (migrating operators)
# ~/uap is always a symlink regardless of mode: it's the only top-level folder UAP owns.
SUBWORKSPACE_MODE=$(yq '.ai.subworkspace_mode // "create"' "$IDENTITY")
case "$SUBWORKSPACE_MODE" in
    create|symlink) ;;
    *) echo "identity.ai.subworkspace_mode must be 'create' or 'symlink' (got '$SUBWORKSPACE_MODE')" >&2; exit 1 ;;
esac

# Generate the subworkspace markdown block from identity.ai.subworkspaces[]
SUBWORKSPACES_BLOCK=$(
    while IFS= read -r ws; do
        [ -z "$ws" ] && continue
        if [ "$ws" = "uap" ] || [ "$SUBWORKSPACE_MODE" = "symlink" ]; then
            printf "  %-9s → ~/%s\n" "${ws}/" "${ws}"
        else
            printf "  %s\n" "${ws}/"
        fi
    done < <(yq '.ai.subworkspaces[]' "$IDENTITY")
)

# One-line note under the layout block, true for whichever mode is active.
if [ "$SUBWORKSPACE_MODE" = "symlink" ]; then
    HUB_LAYOUT_NOTE="The subworkspaces are symlinks to real folders one level up in \$HOME — paths like \`${HOME_DIR}/<subworkspace>/...\` still work everywhere; this hub just gives the agent a clean entry point that excludes user dotfiles by default."
else
    HUB_LAYOUT_NOTE="The subworkspaces are real directories inside the hub — everything you work on lives under \`${HOME_DIR}/${WORKSPACE_HUB_NAME}/\`, so the agent gets a clean entry point that excludes user dotfiles by default. \`uap/\` is the exception: it's a symlink to \`${HOME_DIR}/uap\`, the framework repo."
fi

# Allow-list of variables that envsubst will substitute. Anything else (literal $foo, $PATH, etc.) is left alone.
TEMPLATE_VARS='${OS_NAME} ${OS_NAME_LOWER} ${TAGLINE} ${HOSTNAME} ${HOME_DIR} ${USERNAME} ${OPERATOR_EMAIL} ${OPERATOR_ROLE} ${FONT_NAME} ${FONT_SIZE} ${BG_HEX} ${BG_ALT_HEX} ${BG_R} ${BG_G} ${BG_B} ${FG_HEX} ${FG_DIM_HEX} ${ACCENT_HEX} ${URGENT_HEX} ${GREEN_HEX} ${YELLOW_HEX} ${PURPLE_HEX} ${CYAN_HEX} ${BORDER_HEX} ${INACTIVE_HEX} ${MOD_KEY} ${WORKSPACE_COUNT} ${WORKSPACE_HUB_NAME} ${PERMISSION_MODE} ${RDP_LCID} ${WATCHDOG_INTERVAL_SECONDS} ${GTK_THEME} ${SUBWORKSPACES_BLOCK} ${HUB_LAYOUT_NOTE}'

# --- Generic render: walk configs/<component>/, produce rendered/<component>/

# Resolve a component name to its source directory. Components live under one
# of the top-level scopes: os/, ai/, workflows/.  Search in that order.
component_source_dir() {
    local component="$1"
    for scope in os ai workflows; do
        if [ -d "$UAP_DIR/$scope/$component" ]; then
            printf '%s' "$UAP_DIR/$scope/$component"
            return 0
        fi
    done
    return 1
}

render_component() {
    local component="$1"
    local src
    src=$(component_source_dir "$component") || die "component '$component': not found under uap/{os,ai,workflows}/"
    local dst="$RENDER_DIR/$component"
    mkdir -p "$dst"

    while IFS= read -r -d '' file; do
        local rel="${file#"$src"/}"
        if [[ "$rel" == *.tmpl ]]; then
            local out_rel="${rel%.tmpl}"
            # Rename theme-named files so they match OS_NAME_LOWER
            out_rel="${out_rel//uap./${OS_NAME_LOWER}.}"
            mkdir -p "$(dirname "$dst/$out_rel")"
            envsubst "$TEMPLATE_VARS" < "$file" > "$dst/$out_rel"
        else
            mkdir -p "$(dirname "$dst/$rel")"
            cp -f "$file" "$dst/$rel"
        fi
    done < <(find "$src" -type f -print0)

    # If identity provides an asset override (e.g. assets.logo for plymouth), use it.
    if [ "$component" = "plymouth" ]; then
        local logo_rel
        logo_rel=$(yq '.assets.logo // ""' "$IDENTITY")
        if [ -n "$logo_rel" ] && [ -f "$LOCAL_DIR/$logo_rel" ]; then
            cp -f "$LOCAL_DIR/$logo_rel" "$dst/logo.png"
        fi
    fi

    log "$component: rendered into $dst"
}

# --- Component install hooks ---------------------------------------------

install_workspace_hub() {
    local render="$RENDER_DIR/workspace-hub"
    local hub="$HOME_DIR/$WORKSPACE_HUB_NAME"

    if [ "$DRY_RUN" = 1 ]; then
        log "workspace-hub: DRY-RUN — would install AGENTS.md + CLAUDE.md at $hub (existing differing files → .uap-bak), subworkspaces in '$SUBWORKSPACE_MODE' mode"
        return 0
    fi

    install -d "$hub"

    # Materialise each declared subworkspace inside the hub.
    #   uap          → always a symlink to ~/uap (the framework repo UAP owns)
    #   symlink mode → link a pre-existing ~/<ws> in (migrating operators)
    #   create mode  → a real directory under the hub (default)
    while IFS= read -r ws; do
        [ -z "$ws" ] && continue

        if [ "$ws" = "uap" ] || [ "$SUBWORKSPACE_MODE" = "symlink" ]; then
            if [ -d "$HOME_DIR/$ws" ]; then
                ln -sfn "$HOME_DIR/$ws" "$hub/$ws"
            else
                warn "workspace-hub: ~/$ws not found — symlink skipped"
            fi
            continue
        fi

        # create mode: never clobber an existing symlink left by a previous
        # symlink-mode run — that would orphan the operator's real folder.
        if [ -L "$hub/$ws" ]; then
            warn "workspace-hub: $hub/$ws is an existing symlink to $(readlink -f "$hub/$ws") — left as-is (mode is 'create'; remove the link by hand to convert)"
            continue
        fi
        install -d "$hub/$ws"
    done < <(yq '.ai.subworkspaces[]' "$IDENTITY")

    # AGENTS.md holds the instructions; CLAUDE.md is a one-line import of it.
    local f
    for f in AGENTS.md CLAUDE.md; do
        if [ -f "$hub/$f" ] && ! cmp -s "$render/$f" "$hub/$f"; then
            cp -f "$hub/$f" "$hub/$f.uap-bak"
            log "workspace-hub: backed up existing $f to $hub/$f.uap-bak"
        fi
        install -m 644 "$render/$f" "$hub/$f"
    done
    log "workspace-hub: installed AGENTS.md + CLAUDE.md + subworkspaces ($SUBWORKSPACE_MODE mode) at $hub"
}

install_i3() {
    local render="$RENDER_DIR/i3"
    local target="$HOME_DIR/.config/i3"

    if [ "$DRY_RUN" = 1 ]; then
        log "i3: DRY-RUN — would apt install i3 i3-wm i3status i3lock xdotool"
        log "i3: DRY-RUN — would install JetBrains Mono Nerd Font if missing"
        log "i3: DRY-RUN — would install $target/config + $target/i3status.conf (no i3-msg reload)"
        return 0
    fi

    apt_install i3 i3-wm i3status i3lock xdotool xclip fonts-jetbrains-mono
    install_jetbrains_nerd_font

    install -d "$target"
    install -m 644 "$render/i3-config"      "$target/config"
    install -m 644 "$render/i3status.conf"  "$target/i3status.conf"

    # clip-flatten: Ctrl+Shift+X collapses a wrapped/multi-line command in the
    # clipboard to one clean line (needs xclip; binding lives in i3-config)
    install -d "$HOME_DIR/.local/bin"
    install -m 755 "$render/clip-flatten"   "$HOME_DIR/.local/bin/clip-flatten"

    # Live reload (safe — preserves session/windows)
    DISPLAY="${DISPLAY:-:10}" i3-msg reload >/dev/null 2>&1 || true
    log "i3: installed config + i3status.conf, sent reload"
}

install_typora_themes() {
    local render="$RENDER_DIR/typora-themes"
    local target="$HOME_DIR/.config/Typora/themes"

    if [ "$DRY_RUN" = 1 ]; then
        log "typora-themes: DRY-RUN — would copy rendered themes to $target/"
        return 0
    fi

    install -d "$target"
    cp -r "$render"/* "$target/"
    log "typora-themes: copied themes to $target/"
}

install_workspace_title_daemon() {
    local render="$RENDER_DIR/workspace-title-daemon"

    if [ "$DRY_RUN" = 1 ]; then
        log "workspace-title-daemon: DRY-RUN — would install $HOME_DIR/.local/bin/i3-workspace-title"
        return 0
    fi

    install -d "$HOME_DIR/.local/bin"
    install -m 755 "$render/i3-workspace-title" "$HOME_DIR/.local/bin/i3-workspace-title"
    log "workspace-title-daemon: installed ${HOME_DIR}/.local/bin/i3-workspace-title (i3 will exec_always launch it)"
}

install_agent_desktop() {
    local render="$RENDER_DIR/agent-desktop"

    if [ "$DRY_RUN" = 1 ]; then
        log "agent-desktop: DRY-RUN — would install Xvnc/noVNC packages and $HOME_DIR/.local/bin/agent-desktop"
        return 0
    fi

    apt_install tigervnc-standalone-server tigervnc-tools novnc websockify i3-wm xdotool
    install -d "$HOME_DIR/.local/bin" "$HOME_DIR/.config/agent-desktop"
    install -m 755 "$render/agent-desktop" "$HOME_DIR/.local/bin/agent-desktop"
    install -m 644 "$render/i3.conf" "$HOME_DIR/.config/agent-desktop/i3.conf"
    install -m 644 "$render/agent_desktop_tokens.py" "$HOME_DIR/.config/agent-desktop/agent_desktop_tokens.py"
    # Site list is per box (secret names only): keep it in uap.local, link it into place.
    if [ -f "$LOCAL_DIR/agent-desktop/sites.conf" ]; then
        ln -sf "$LOCAL_DIR/agent-desktop/sites.conf" "$HOME_DIR/.config/agent-desktop/sites.conf"
    elif [ ! -e "$HOME_DIR/.config/agent-desktop/sites.conf" ]; then
        install -m 644 "$render/sites.conf.example" "$HOME_DIR/.config/agent-desktop/sites.conf"
    fi
    log "agent-desktop: installed (run 'agent-desktop' for usage)"
}

install_desktop_entries() {
    local render="$RENDER_DIR/desktop-entries"

    if [ "$DRY_RUN" = 1 ]; then
        log "desktop-entries: DRY-RUN — would install claude-workspace.desktop, herdr-workspace.desktop + claude.png under $HOME_DIR/.local/share/{applications,icons/claude}/ and pre-seed rofi drun cache"
        return 0
    fi

    install -d "$HOME_DIR/.local/share/applications" "$HOME_DIR/.local/share/icons/claude"

    # The Herdr launcher is a first-class UAP entry. Keep it from rendering a
    # dead Alt+d item on fresh installs where the separate herdr component has
    # not been run explicitly.
    if ! command -v herdr >/dev/null 2>&1; then
        _install_herdr_binary
    fi

    install -m 644 "$render/claude-workspace.desktop" \
        "$HOME_DIR/.local/share/applications/claude-workspace.desktop"
    install -m 644 "$render/herdr-workspace.desktop" \
        "$HOME_DIR/.local/share/applications/herdr-workspace.desktop"
    install -m 644 "$render/claude.png" \
        "$HOME_DIR/.local/share/icons/claude/claude.png"

    update-desktop-database "$HOME_DIR/.local/share/applications" 2>/dev/null || true

    # Pre-seed rofi drun cache to keep Claude at top until usage history accumulates
    local cache="$HOME_DIR/.cache/rofi3.druncache"
    if [ -f "$cache" ] && ! grep -q 'claude-workspace.desktop' "$cache"; then
        echo "20 claude-workspace.desktop" | cat - "$cache" > "$cache.new" && mv "$cache.new" "$cache"
        log "desktop-entries: pre-seeded rofi cache"
    fi
    if [ -f "$cache" ] && ! grep -q 'herdr-workspace.desktop' "$cache"; then
        echo "25 herdr-workspace.desktop" | cat - "$cache" > "$cache.new" && mv "$cache.new" "$cache"
        log "desktop-entries: pre-seeded rofi cache for Herdr"
    fi

    log "desktop-entries: installed Claude + Herdr launchers"
}

# Minimum Herdr version the tracked config.toml + plugin set assume.
# 0.9.1: sidebar token rules + ui.window_title in the tracked config.toml (0.7.4 was the popup pane type).
HERDR_MIN_VERSION="0.9.1"

_herdr_version() { herdr --version 2>/dev/null | awk '{print $2}'; }

# _herdr_version_ok <have> — true if installed Herdr >= HERDR_MIN_VERSION.
_herdr_version_ok() {
    local have="$1"
    [ -n "$have" ] || return 1
    [ "$(printf '%s\n%s\n' "$HERDR_MIN_VERSION" "$have" | sort -V | head -1)" = "$HERDR_MIN_VERSION" ]
}

# Binary only. Split out so desktop-entries can guarantee the Alt+d launcher
# resolves without dragging in the whole config/plugin layer.
_install_herdr_binary() {
    install -d "$HOME_DIR/.local/bin"
    if command -v herdr >/dev/null 2>&1; then
        log "herdr: already installed at $(command -v herdr) ($(_herdr_version))"
    else
        log "herdr: installing latest stable release from upstream manifest"
        HERDR_INSTALL_DIR="$HOME_DIR/.local/bin" sh -c 'curl -fsSL https://herdr.dev/install.sh | sh'
    fi
}

install_herdr() {
    local render="$RENDER_DIR/herdr"
    local cfg_dir="$HOME_DIR/.config/herdr"
    local cfg="$cfg_dir/config.toml"
    local unit_dir="$HOME_DIR/.config/systemd/user"

    if [ "$DRY_RUN" = 1 ]; then
        log "herdr: DRY-RUN — would install/update ~/.local/bin/herdr from https://herdr.dev/install.sh if missing"
        log "herdr: DRY-RUN — would install $render/config.toml to $cfg (existing file → .uap-proposed unless --force-herdr-config)"
        log "herdr: DRY-RUN — would install plugins from $render/plugins.list via install-plugins.sh"
        log "herdr: DRY-RUN — would install sysmeter to $HOME_DIR/.local/bin/herdr-sysmeter + enable herdr-sysmeter.service (user)"
        return 0
    fi

    _install_herdr_binary

    # Everything below assumes a Herdr new enough for the tracked config. Bail
    # out of the config layer rather than half-applying it against an old build.
    local have
    have=$(_herdr_version)
    if ! _herdr_version_ok "$have"; then
        warn "herdr: installed version '${have:-unknown}' < $HERDR_MIN_VERSION — skipping config, plugins and sysmeter. Update Herdr, then rerun: apply.sh herdr"
        return 0
    fi

    # ---- config.toml ----
    # Herdr rewrites parts of this file itself (onboarding state, plugin
    # registry), so never clobber an operator's file silently — same contract
    # as claude-settings.
    install -d "$cfg_dir"
    if [ -f "$cfg" ] && [ "$FORCE_HERDR_CONFIG" != 1 ]; then
        if cmp -s "$render/config.toml" "$cfg"; then
            log "herdr: $cfg already matches the tracked config"
        else
            install -m 644 "$render/config.toml" "$cfg.uap-proposed"
            warn "herdr: $cfg already exists and differs; wrote proposed to $cfg.uap-proposed — diff and merge manually, or rerun with --force-herdr-config to overwrite."
        fi
    else
        local how=""
        if [ -f "$cfg" ]; then
            cp -f "$cfg" "$cfg.uap-bak"
            how=" (overwrote existing; previous saved to $cfg.uap-bak)"
        fi
        install -m 644 "$render/config.toml" "$cfg"
        log "herdr: installed $cfg$how"
    fi

    # ---- plugins ----
    # plugins.list/.lock are the declarative intent; install-plugins.sh is the
    # lazy-free fallback that works on a bare box.
    if [ -x "$render/install-plugins.sh" ]; then
        if "$render/install-plugins.sh"; then
            log "herdr: plugin set installed from plugins.list"
        else
            warn "herdr: install-plugins.sh failed — install manually with 'herdr plugin install <owner>/<repo>'"
        fi
    fi

    # ---- sysmeter (CPU/RAM sidebar row) ----
    install -m 755 "$render/sysmeter.sh" "$HOME_DIR/.local/bin/herdr-sysmeter"
    install -d "$unit_dir"
    install -m 644 "$render/herdr-sysmeter.service" "$unit_dir/herdr-sysmeter.service"

    if systemctl --user show-environment >/dev/null 2>&1; then
        systemctl --user daemon-reload
        if systemctl --user enable --now herdr-sysmeter.service 2>/dev/null; then
            log "herdr: sysmeter installed and enabled (systemctl --user status herdr-sysmeter)"
        else
            warn "herdr: sysmeter unit installed but 'systemctl --user enable --now herdr-sysmeter' failed — check 'systemctl --user status herdr-sysmeter'."
        fi
    else
        warn "herdr: no user systemd session — unit installed but not enabled. Run 'systemctl --user enable --now herdr-sysmeter' from a login session."
    fi

    log "herdr: config, plugins and sysmeter applied. Reload a running server with 'herdr server reload-config'."
}

# Enforce identity.network.rdp_scope on port 3389 with ufw.
#
# Design note — this deliberately fails OPEN. UAP boxes are normally reached over
# RDP, so a rule that is wrong locks the operator out of the machine they are
# configuring. Every path that cannot be made safe warns loudly and leaves access
# as it was, rather than half-applying a restriction.
configure_rdp_firewall() {
    if ! command -v ufw >/dev/null 2>&1; then
        warn "xrdp: ufw not installed — rdp_scope='$RDP_SCOPE' is NOT enforced; 3389 is reachable from anywhere"
        return 0
    fi

    if [ "$RDP_SCOPE" = "any" ]; then
        run_sudo ufw allow 3389/tcp >/dev/null 2>&1 || true
        log "xrdp: rdp_scope=any — 3389/tcp allowed from all sources (no firewall enabled)"
        return 0
    fi

    # Work out the source restriction for the chosen scope.
    local rule_desc
    local -a rule_args
    case "$RDP_SCOPE" in
        tailscale-only)
            local ts_if
            ts_if=$(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | grep -m1 '^tailscale') || true
            if [ -z "$ts_if" ]; then
                warn "xrdp: rdp_scope=tailscale-only but no tailscale interface exists on this host."
                warn "xrdp: refusing to firewall 3389 — doing so would cut off RDP entirely. Join the"
                warn "xrdp: tailnet ('tailscale up'), then re-run: ~/uap/setup/apply.sh xrdp"
                return 0
            fi
            rule_args=(allow in on "$ts_if" to any port 3389 proto tcp)
            rule_desc="only via $ts_if (tailnet)"
            ;;
        lan)
            local dev cidr
            dev=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
            cidr=$(ip -4 -o addr show dev "$dev" 2>/dev/null | awk '{print $4; exit}')
            if [ -z "${cidr:-}" ]; then
                warn "xrdp: rdp_scope=lan but the primary subnet could not be determined; leaving 3389 unrestricted"
                return 0
            fi
            # normalise a host address to its network: 192.0.2.41/24 -> 192.0.2.0/24
            cidr=$(python3 -c "import ipaddress,sys; print(ipaddress.ip_network(sys.argv[1], strict=False))" "$cidr" 2>/dev/null) || {
                warn "xrdp: could not normalise subnet for rdp_scope=lan; leaving 3389 unrestricted"; return 0; }
            rule_args=(allow from "$cidr" to any port 3389 proto tcp)
            rule_desc="only from $cidr"
            ;;
    esac

    # Never enable a firewall without an SSH way back in first.
    local ssh_ports
    ssh_ports=$(run_sudo sshd -T 2>/dev/null | awk '/^port /{print $2}')
    if [ -z "$ssh_ports" ]; then
        warn "xrdp: could not determine the sshd port; refusing to enable ufw (lockout risk). 3389 left unrestricted"
        return 0
    fi
    local p
    for p in $ssh_ports; do
        run_sudo ufw allow "$p"/tcp >/dev/null 2>&1 || true
    done

    # Drop any blanket 3389 allow left by an older apply.sh, or this scope is moot.
    run_sudo ufw delete allow 3389/tcp >/dev/null 2>&1 || true

    run_sudo ufw "${rule_args[@]}" >/dev/null 2>&1 || {
        warn "xrdp: failed to add the scoped 3389 rule; leaving the firewall as it was"; return 0; }

    # ufw permits ESTABLISHED/RELATED, so enabling will not drop the session
    # running this script.
    if ! run_sudo ufw status 2>/dev/null | grep -qE "^Status: active"; then
        run_sudo ufw --force enable >/dev/null 2>&1 || {
            warn "xrdp: 'ufw enable' failed — rules are staged but NOT in force"; return 0; }
        log "xrdp: ufw enabled (ssh on ${ssh_ports// /, } kept open)"
    fi

    log "xrdp: rdp_scope=$RDP_SCOPE — 3389/tcp reachable $rule_desc"
}

install_xrdp() {
    local render="$RENDER_DIR/xrdp"

    if [ "$DRY_RUN" = 1 ]; then
        log "xrdp: DRY-RUN — would apt install xrdp xorgxrdp"
        log "xrdp: DRY-RUN — would patch /etc/xrdp/sesman.ini Policy to ${SESMAN_POLICY}"
        [ "$TCP_KEEPALIVE" = "true" ] && log "xrdp: DRY-RUN — would ensure tcp_keepalive=true in xrdp.ini [Globals]"
        [ -n "$MAX_BPP" ] && log "xrdp: DRY-RUN — would set max_bpp=${MAX_BPP} in xrdp.ini [Globals]"
        [ "$INSTALL_RECONNECTWM" = "true" ] && log "xrdp: DRY-RUN — would install /etc/xrdp/reconnectwm.sh"
        local _wd_dry
        _wd_dry=$(_resolve_watchdog)
        if [ "$_wd_dry" = "true" ]; then
            log "xrdp: DRY-RUN — would install xrdp-watchdog (interval=${WATCHDOG_INTERVAL_SECONDS}s)"
        else
            log "xrdp: DRY-RUN — would ensure xrdp-watchdog NOT installed"
        fi
        if [ -n "$RDP_LCID" ] && [ "$RDP_LCID" != "0x00000409" ]; then
            local lcid_lower="${RDP_LCID#0x}"
            lcid_lower="${lcid_lower,,}"
            log "xrdp: DRY-RUN — would mirror /etc/xrdp/km-00000409.ini to km-${lcid_lower}.ini"
        fi
        log "xrdp: DRY-RUN — would systemctl enable --now xrdp, chmod 644 /etc/xrdp/key.pem"
        log "xrdp: DRY-RUN — would enforce rdp_scope=$RDP_SCOPE on 3389/tcp via ufw"
        [ -d /etc/needrestart ] && log "xrdp: DRY-RUN — would install needrestart drop-in (xrdp excluded from auto-restart)"
        [ -d /etc/apt/apt.conf.d ] && log "xrdp: DRY-RUN — would install apt drop-in (X/xrdp stack excluded from unattended-upgrades)"
        return 0
    fi

    # 1. apt install xrdp + xorgxrdp
    apt_install xrdp xorgxrdp

    # 2. Patch /etc/xrdp/sesman.ini's Policy line to our chosen value (idempotent)
    if [ -f /etc/xrdp/sesman.ini ]; then
        local current
        current=$(grep -E '^Policy=' /etc/xrdp/sesman.ini | head -1 || true)
        local desired="Policy=${SESMAN_POLICY}"
        if [ "$current" != "$desired" ]; then
            run_sudo sed -i "s/^Policy=.*/${desired}/" /etc/xrdp/sesman.ini
            log "xrdp: sesman.ini Policy set to ${SESMAN_POLICY} (was: ${current:-absent})"
        else
            log "xrdp: sesman.ini Policy already ${SESMAN_POLICY}"
        fi
    else
        warn "xrdp: /etc/xrdp/sesman.ini not found even after apt install — skipping Policy patch"
    fi

    # 2b. Patch /etc/xrdp/xrdp.ini [Globals] tcp_keepalive (idempotent)
    if [ "$TCP_KEEPALIVE" = "true" ] && [ -f /etc/xrdp/xrdp.ini ]; then
        if ! grep -qE '^tcp_keepalive=true' /etc/xrdp/xrdp.ini; then
            if grep -qE '^tcp_keepalive=' /etc/xrdp/xrdp.ini; then
                run_sudo sed -i 's/^tcp_keepalive=.*/tcp_keepalive=true/' /etc/xrdp/xrdp.ini
            else
                # Insert after [Globals] header (first line matching exactly that)
                run_sudo sed -i '/^\[Globals\]$/a tcp_keepalive=true' /etc/xrdp/xrdp.ini
            fi
            log "xrdp: xrdp.ini tcp_keepalive=true patched"
        else
            log "xrdp: xrdp.ini tcp_keepalive already true"
        fi
    fi

    # 2c. Patch /etc/xrdp/xrdp.ini [Globals] max_bpp (idempotent) — pins color
    #     depth so Policy=Default reattaches regardless of client. The bpp key
    #     can never be turned off in sesman's policy, so we hold it constant.
    if [ -n "$MAX_BPP" ] && [ -f /etc/xrdp/xrdp.ini ]; then
        if ! grep -qE "^max_bpp=${MAX_BPP}$" /etc/xrdp/xrdp.ini; then
            if grep -qE '^max_bpp=' /etc/xrdp/xrdp.ini; then
                run_sudo sed -i "s/^max_bpp=.*/max_bpp=${MAX_BPP}/" /etc/xrdp/xrdp.ini
            else
                # Insert after [Globals] header (first line matching exactly that)
                run_sudo sed -i "/^\[Globals\]\$/a max_bpp=${MAX_BPP}" /etc/xrdp/xrdp.ini
            fi
            log "xrdp: xrdp.ini max_bpp set to ${MAX_BPP}"
        else
            log "xrdp: xrdp.ini max_bpp already ${MAX_BPP}"
        fi
    fi

    # 3. Install reconnectwm.sh (stuck-modifier release after RDP reconnect)
    if [ "$INSTALL_RECONNECTWM" = "true" ] && [ -f "$render/reconnectwm.sh" ]; then
        run_sudo install -m 755 -o root -g root "$render/reconnectwm.sh" /etc/xrdp/reconnectwm.sh
        log "xrdp: installed /etc/xrdp/reconnectwm.sh"
    fi

    # 4. If RDP client locale is non-US-English and matching keymap is missing, mirror the US keymap.
    if [ -n "$RDP_LCID" ] && [ "$RDP_LCID" != "0x00000409" ]; then
        local lcid_short="${RDP_LCID#0x}"
        local lcid_lower="${lcid_short,,}"
        local km_file="/etc/xrdp/km-${lcid_lower}.ini"
        if [ ! -f "$km_file" ] && [ -f /etc/xrdp/km-00000409.ini ]; then
            run_sudo cp /etc/xrdp/km-00000409.ini "$km_file"
            log "xrdp: created $km_file from km-00000409.ini (US fallback)"
        fi
    fi

    # 4b. Drop-in: run xrdp in the foreground (Type=simple) so systemd tracks the
    #     main PID. The packaged Type=forking unit races its own PID file on
    #     24.04 and strands the unit in `activating`. See the file for detail.
    if [ -f "$UAP_DIR/os/xrdp/xrdp-nodaemon.conf" ]; then
        run_sudo install -d -m 755 /etc/systemd/system/xrdp.service.d
        run_sudo install -m 644 -o root -g root "$UAP_DIR/os/xrdp/xrdp-nodaemon.conf" \
            /etc/systemd/system/xrdp.service.d/10-uap-nodaemon.conf
        run_sudo systemctl daemon-reload >/dev/null 2>&1 || true
        log "xrdp: installed nodaemon drop-in (Type=simple; systemd tracks the main PID)"
    fi

    # 5. Enable + start xrdp; restart sesman so the new Policy takes effect.
    #    restart (not just enable --now) so the drop-in above takes effect on a re-run.
    run_sudo systemctl enable xrdp >/dev/null 2>&1 || true
    run_sudo systemctl restart xrdp-sesman >/dev/null 2>&1 || true
    run_sudo systemctl restart xrdp >/dev/null 2>&1 || true

    # 6. Restrict who can reach 3389, per identity.network.rdp_scope.
    configure_rdp_firewall

    # 7. Fix /etc/xrdp/key.pem perms so xrdp can use TLS.
    if [ -f /etc/xrdp/key.pem ]; then
        run_sudo chmod 644 /etc/xrdp/key.pem
    fi

    # 7b. needrestart: never auto-restart xrdp on library upgrades. A sesman
    #     restart wipes its in-memory session registry and orphans the live RDP
    #     desktop (reconnect lands on a blank NEW session). Libs still patch;
    #     operator restarts xrdp manually when ready.
    if [ -d /etc/needrestart ] && [ -f "$UAP_DIR/os/needrestart/xrdp-no-autorestart.conf" ]; then
        run_sudo install -m 644 -o root -g root "$UAP_DIR/os/needrestart/xrdp-no-autorestart.conf" /etc/needrestart/conf.d/xrdp-no-autorestart.conf
        log "xrdp: installed needrestart drop-in (xrdp excluded from auto-restart)"
    fi

    # 7c. apt: keep the X server + xrdp stack out of unattended-upgrades. Swapping
    #     xserver-xorg-core / xrdp under a LIVE session restarts the stack and
    #     orphans the running desktop (reconnect lands on a blank NEW session) —
    #     and this path bypasses the needrestart override (it's a package upgrade,
    #     not a lib-change restart). Apply these manually at a reboot instead.
    if [ -d /etc/apt/apt.conf.d ] && [ -f "$UAP_DIR/os/apt/52-uap-unattended-holds" ]; then
        run_sudo install -m 644 -o root -g root "$UAP_DIR/os/apt/52-uap-unattended-holds" /etc/apt/apt.conf.d/52-uap-unattended-holds
        log "xrdp: installed apt drop-in (X/xrdp stack excluded from unattended-upgrades)"
    fi

    # 8. xrdp-watchdog (idempotent install/uninstall based on identity)
    local watchdog_state
    watchdog_state=$(_resolve_watchdog)

    if [ "$watchdog_state" = "true" ]; then
        run_sudo install -m 755 -o root -g root "$UAP_DIR/os/xrdp/xrdp-watchdog" /usr/local/bin/xrdp-watchdog
        run_sudo install -m 644 -o root -g root "$render/xrdp-watchdog.service" /etc/systemd/system/xrdp-watchdog.service
        run_sudo install -m 644 -o root -g root "$render/xrdp-watchdog.timer"   /etc/systemd/system/xrdp-watchdog.timer
        run_sudo systemctl daemon-reload
        run_sudo systemctl enable --now xrdp-watchdog.timer >/dev/null 2>&1
        log "xrdp: xrdp-watchdog installed and enabled (every ${WATCHDOG_INTERVAL_SECONDS}s)"
    else
        # Uninstall if previously installed (idempotent)
        if [ -f /etc/systemd/system/xrdp-watchdog.timer ]; then
            run_sudo systemctl disable --now xrdp-watchdog.timer >/dev/null 2>&1 || true
            run_sudo rm -f /etc/systemd/system/xrdp-watchdog.timer \
                           /etc/systemd/system/xrdp-watchdog.service \
                           /usr/local/bin/xrdp-watchdog
            run_sudo systemctl daemon-reload
            log "xrdp: xrdp-watchdog uninstalled (per identity)"
        fi
    fi

    # 9. Watchdog smoke test (skip in dry-run; only when just-installed)
    if [ "$DRY_RUN" = 0 ] && [ "$watchdog_state" = "true" ]; then
        /usr/local/bin/xrdp-watchdog --check >/dev/null 2>&1
        local rc=$?
        case "$rc" in
            0) log "xrdp: xrdp-watchdog --check passed cleanly" ;;
            1) log "xrdp: xrdp-watchdog --check reports findings (rc=1); install kept, see journalctl -u xrdp-watchdog" ;;
            *)
                warn "xrdp: xrdp-watchdog --check failed (rc=$rc); rolling back install"
                run_sudo systemctl disable --now xrdp-watchdog.timer >/dev/null 2>&1 || true
                run_sudo rm -f /etc/systemd/system/xrdp-watchdog.timer \
                               /etc/systemd/system/xrdp-watchdog.service \
                               /usr/local/bin/xrdp-watchdog
                return 1
                ;;
        esac
    fi

    # 8. Verify rather than assume. Everything above can succeed while the unit
    #    fails to come up; reporting success regardless is how the Type=forking
    #    PID race went unnoticed.
    local xrdp_state sesman_state
    xrdp_state=$(systemctl is-active xrdp 2>/dev/null || true)
    sesman_state=$(systemctl is-active xrdp-sesman 2>/dev/null || true)
    if [ "$xrdp_state" = "active" ] && [ "$sesman_state" = "active" ]; then
        log "xrdp: service enabled and active (sesman active), key.pem perms set"
    else
        warn "xrdp: finished, but xrdp=$xrdp_state sesman=$sesman_state — expected both 'active'."
        warn "xrdp: check 'journalctl -u xrdp -u xrdp-sesman -n50'. RDP may not accept connections."
    fi
}

install_xinitrc() {
    local render="$RENDER_DIR/xinitrc"

    if [ "$DRY_RUN" = 1 ]; then
        log "xinitrc: DRY-RUN — would apt install xorg xinit feh"
        log "xinitrc: DRY-RUN — would install $HOME_DIR/.xinitrc + symlink .xsession"
        return 0
    fi

    apt_install xorg xinit feh
    install -m 755 "$render/xinitrc" "$HOME_DIR/.xinitrc"
    ln -sf "$HOME_DIR/.xinitrc" "$HOME_DIR/.xsession"
    log "xinitrc: installed to $HOME_DIR/.xinitrc (+ .xsession symlink)"
}

install_claude_settings() {
    local render="$RENDER_DIR/claude-settings"

    # Map the role label to its template filename. Three of four match directly;
    # the personal-lab tier carries role: personal in identity.yaml for
    # historical reasons (consumed by other tools too).
    local role="$OPERATOR_ROLE"
    [ "$role" = "personal" ] && role="personal-lab"

    local src="$render/${role}.settings.json"
    [ -f "$src" ] || die "claude-settings: no rendered file at $src (role: $role)"

    local global="$HOME_DIR/.claude/settings.json"
    local hub="$HOME_DIR/$WORKSPACE_HUB_NAME"
    local overlay="$hub/.claude/settings.json"

    if [ "$DRY_RUN" = 1 ]; then
        log "claude-settings: DRY-RUN — would install $src to $global ($role tier)"
        log "claude-settings: DRY-RUN — would install workspace overlay to $overlay"
        return 0
    fi

    # ---- Global file: ~/.claude/settings.json ----
    install -d "$HOME_DIR/.claude"

    if [ -f "$global" ] && [ "$FORCE_CLAUDE_SETTINGS" != 1 ]; then
        install -m 644 "$src" "$global.uap-proposed"
        warn "claude-settings: $global already exists; wrote proposed to $global.uap-proposed — diff and merge manually, or rerun with --force-claude-settings to overwrite."
    else
        install -m 644 "$src" "$global"
        log "claude-settings: installed $global ($role tier)"
    fi

    # ---- Per-workspace overlay: ~/<hub>/.claude/settings.json ----
    install -d "$hub/.claude"

    if [ -f "$overlay" ] && [ "$FORCE_CLAUDE_SETTINGS" != 1 ]; then
        install -m 644 "$render/workspace-overlay.settings.json" "$overlay.uap-proposed"
        warn "claude-settings: $overlay already exists; wrote proposed to $overlay.uap-proposed — diff and merge manually."
    else
        install -m 644 "$render/workspace-overlay.settings.json" "$overlay"
        log "claude-settings: installed workspace overlay at $overlay"
    fi
}

install_gtk_theme() {
    local render="$RENDER_DIR/gtk-theme"

    if [ "$DRY_RUN" = 1 ]; then
        log "gtk-theme: DRY-RUN — would apt install gnome-themes-extra qt5-style-plugins"
        log "gtk-theme: DRY-RUN — would install $HOME_DIR/.config/gtk-{3.0,4.0}/settings.ini and set gsettings color-scheme=prefer-dark + gtk-theme=$GTK_THEME"
        return 0
    fi

    apt_install gnome-themes-extra qt5-style-plugins
    for v in 3.0 4.0; do
        install -d "$HOME_DIR/.config/gtk-$v"
        install -m 644 "$render/gtk-$v/settings.ini" "$HOME_DIR/.config/gtk-$v/settings.ini"
    done
    # Apply via gsettings too (idempotent — gsettings tolerates same value)
    gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark' 2>/dev/null || true
    gsettings set org.gnome.desktop.interface gtk-theme "$GTK_THEME"      2>/dev/null || true
    log "gtk-theme: installed gtk-{3.0,4.0}/settings.ini + gsettings"
}

install_alacritty() {
    local render="$RENDER_DIR/alacritty"
    local target="$HOME_DIR/.config/alacritty"

    if [ "$DRY_RUN" = 1 ]; then
        log "alacritty: DRY-RUN — would add ppa:aslatter/ppa and apt install alacritty"
        log "alacritty: DRY-RUN — would install $target/alacritty.toml"
        return 0
    fi

    # Ubuntu archive ships alacritty <= 0.13.x, whose kitty-keyboard-protocol
    # implementation sends Backspace release events as a second bare 0x7f
    # (alacritty/alacritty#8385, fixed in 0.15) — doubles every backspace in
    # apps that request release events (herdr, modern TUIs). The PPA tracks
    # a fixed release.
    if ! grep -rq "aslatter/ppa" /etc/apt/sources.list.d/ 2>/dev/null; then
        run_sudo add-apt-repository -y ppa:aslatter/ppa
        run_sudo apt-get update -qq
        log "alacritty: added ppa:aslatter/ppa (archive 0.13.x has backspace-doubling bug)"
    fi
    apt_install alacritty
    install -d "$target"
    install -m 644 "$render/alacritty.toml" "$target/alacritty.toml"
    log "alacritty: installed config to $target/alacritty.toml"
}

install_tmux() {
    local render="$RENDER_DIR/tmux"
    local target="$HOME_DIR/.tmux.conf"
    local tpm="$HOME_DIR/.tmux/plugins/tpm"

    if [ "$DRY_RUN" = 1 ]; then
        log "tmux: DRY-RUN — would apt install tmux, clone TPM to $tpm, install $target (existing differing file → .uap-bak)"
        return 0
    fi

    apt_install tmux git
    # The config's last line runs TPM; without it every tmux start errors.
    [ -d "$tpm" ] || git clone -q https://github.com/tmux-plugins/tpm "$tpm"
    if [ -f "$target" ] && ! cmp -s "$render/tmux.conf" "$target"; then
        cp -f "$target" "$target.uap-bak"
        log "tmux: backed up existing config to $target.uap-bak"
    fi
    install -m 644 "$render/tmux.conf" "$target"
    log "tmux: installed $target (plugins: prefix + I inside tmux)"
}

install_wezterm_package() {
    if dpkg -s wezterm >/dev/null 2>&1; then
        log "wezterm: package already installed"
        return 0
    fi

    local version="20240203-110809-5046fc22"
    local deb="wezterm-${version}.Ubuntu22.04.deb"
    local base="https://github.com/wez/wezterm/releases/download/${version}"
    local tmpdir
    tmpdir=$(mktemp -d)

    log "wezterm: downloading upstream Ubuntu .deb"
    curl -fsSL -o "$tmpdir/$deb" "$base/$deb"
    curl -fsSL -o "$tmpdir/$deb.sha256" "$base/$deb.sha256"
    (cd "$tmpdir" && sha256sum -c "$deb.sha256")
    run_sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$tmpdir/$deb"
    rm -rf "$tmpdir"
}

install_wezterm() {
    local render="$RENDER_DIR/wezterm"
    local target="$HOME_DIR/.config/wezterm"

    if [ "$DRY_RUN" = 1 ]; then
        log "wezterm: DRY-RUN — would install upstream WezTerm .deb"
        log "wezterm: DRY-RUN — would install $target/wezterm.lua"
        return 0
    fi

    install_wezterm_package
    install -d "$target"
    install -m 644 "$render/wezterm.lua" "$target/wezterm.lua"
    log "wezterm: installed config to $target/wezterm.lua"
}

install_rofi() {
    local render="$RENDER_DIR/rofi"
    local target="$HOME_DIR/.config/rofi"

    if [ "$DRY_RUN" = 1 ]; then
        log "rofi: DRY-RUN — would apt install rofi"
        log "rofi: DRY-RUN — would install $target/tokyo-night.rasi"
        return 0
    fi

    apt_install rofi
    install -d "$target"
    install -m 644 "$render/tokyo-night.rasi" "$target/tokyo-night.rasi"
    log "rofi: installed theme to $target/tokyo-night.rasi"
}

install_plymouth() {
    local theme="$OS_NAME_LOWER"
    local render="$RENDER_DIR/plymouth"
    local target="/usr/share/plymouth/themes/$theme"

    if [ "$DRY_RUN" = 1 ]; then
        log "plymouth: DRY-RUN — would apt install plymouth-themes plymouth-label"
        log "plymouth: DRY-RUN — would install $render/* to $target/"
        diff -q "$render/${theme}.plymouth" "$target/${theme}.plymouth" 2>/dev/null \
            && log "plymouth: .plymouth identical to live" \
            || log "plymouth: .plymouth would change"
        return 0
    fi

    apt_install plymouth-themes plymouth-label
    run_sudo install -d "$target"
    run_sudo install -m 644 "$render/${theme}.plymouth" "$target/${theme}.plymouth"
    run_sudo install -m 644 "$render/${theme}.script"   "$target/${theme}.script"
    run_sudo install -m 644 "$render/logo.png"          "$target/logo.png"

    run_sudo update-alternatives --install \
        /usr/share/plymouth/themes/default.plymouth default.plymouth \
        "$target/${theme}.plymouth" 100 >/dev/null

    run_sudo update-alternatives --set default.plymouth "$target/${theme}.plymouth"

    run_sudo update-initramfs -u >/dev/null
    log "plymouth: installed theme '$theme' and regenerated initramfs"
}

install_m365_admin_tools() {
    if [ "$DRY_RUN" = 1 ]; then
        log "m365-admin-tools: DRY-RUN — would install Microsoft packages repo, PowerShell, MicrosoftTeams + Microsoft.Graph.Teams modules, and librsvg2-bin"
        return 0
    fi

    if ! dpkg -s packages-microsoft-prod >/dev/null 2>&1; then
        log "m365-admin-tools: setting up Microsoft Ubuntu 24.04 packages repo"
        local tmpdir
        tmpdir=$(mktemp -d)
        curl -fsSL -o "$tmpdir/packages-microsoft-prod.deb" \
            https://packages.microsoft.com/config/ubuntu/24.04/packages-microsoft-prod.deb
        run_sudo dpkg -i "$tmpdir/packages-microsoft-prod.deb"
        rm -rf "$tmpdir"
        APT_UPDATED=0
    fi

    apt_install powershell librsvg2-bin

    log "m365-admin-tools: installing/updating MicrosoftTeams + Microsoft.Graph.Teams + ExchangeOnlineManagement PowerShell modules for ${USERNAME}"
    pwsh -NoLogo -NoProfile -Command \
        'Set-PSRepository -Name PSGallery -InstallationPolicy Trusted; Install-Module MicrosoftTeams -Scope CurrentUser -Force -AllowClobber -Repository PSGallery; Install-Module Microsoft.Graph.Teams -Scope CurrentUser -Force -AllowClobber -Repository PSGallery; Install-Module ExchangeOnlineManagement -Scope CurrentUser -Force -AllowClobber -Repository PSGallery' >/dev/null

    log "m365-admin-tools: installed pwsh + MicrosoftTeams + Microsoft.Graph.Teams + ExchangeOnlineManagement + librsvg2-bin"
}

# --- install_apps: operator-facing apps from identity.apps.* --------------
# Browsers, markdown editor, file manager, screenshot tool, terminal tools.
# Browsers come from upstream apt repos (chrome, edge, firefox); snap is only
# used as a fallback for tools without a clean deb path.

install_edge() {
    if dpkg -s microsoft-edge-stable >/dev/null 2>&1; then
        log "apps: microsoft-edge-stable already installed"; return 0
    fi
    log "apps: setting up Microsoft Edge repo + installing edge"
    curl -fsSL https://packages.microsoft.com/keys/microsoft.asc \
        | run_sudo gpg --dearmor -o /usr/share/keyrings/microsoft.gpg
    echo "deb [signed-by=/usr/share/keyrings/microsoft.gpg arch=amd64] https://packages.microsoft.com/repos/edge stable main" \
        | run_sudo tee /etc/apt/sources.list.d/microsoft-edge.list >/dev/null
    APT_UPDATED=0   # force re-update so the new repo is seen
    apt_install microsoft-edge-stable
}

install_chrome() {
    if dpkg -s google-chrome-stable >/dev/null 2>&1; then
        log "apps: google-chrome-stable already installed"; return 0
    fi
    log "apps: setting up Google Chrome repo + installing chrome"
    curl -fsSL https://dl.google.com/linux/linux_signing_key.pub \
        | run_sudo gpg --dearmor -o /usr/share/keyrings/google-chrome.gpg
    echo "deb [signed-by=/usr/share/keyrings/google-chrome.gpg arch=amd64] https://dl.google.com/linux/chrome/deb/ stable main" \
        | run_sudo tee /etc/apt/sources.list.d/google-chrome.list >/dev/null
    APT_UPDATED=0
    apt_install google-chrome-stable
}

install_firefox() {
    # Set up Mozilla's apt repo (idempotent). Mozilla's deb is preferred over
    # the Ubuntu transitional snap pkg via a Pin-Priority of 1000.
    if [ ! -f /etc/apt/sources.list.d/mozilla.list ] || [ ! -f /etc/apt/preferences.d/mozilla ]; then
        log "apps: setting up Mozilla apt repo"
        run_sudo install -d -m 0755 /etc/apt/keyrings
        curl -fsSL https://packages.mozilla.org/apt/repo-signing-key.gpg \
            | run_sudo tee /etc/apt/keyrings/packages.mozilla.org.asc >/dev/null
        echo "deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main" \
            | run_sudo tee /etc/apt/sources.list.d/mozilla.list >/dev/null
        cat <<'PIN' | run_sudo tee /etc/apt/preferences.d/mozilla >/dev/null
Package: *
Pin: origin packages.mozilla.org
Pin-Priority: 1000
PIN
        APT_UPDATED=0
    fi

    # The Ubuntu "firefox" deb is a transitional snap wrapper with version 1:1snap*.
    # If that's what's installed, force an upgrade to the Mozilla deb (apt_install
    # alone would no-op since the package name is already present).
    local ver
    ver=$(dpkg-query -W -f='${Version}' firefox 2>/dev/null || true)
    case "$ver" in
        ""|1:1snap*) ;;  # not installed, or snap transitional — proceed
        *)           log "apps: firefox already installed from mozilla apt repo (v$ver)"; return 0 ;;
    esac

    log "apps: installing firefox from mozilla apt repo"
    if [ "$APT_UPDATED" = 0 ]; then
        log "apt-get update (once per run)..."
        run_sudo apt-get update -qq
        APT_UPDATED=1
    fi
    # --allow-downgrades: the Ubuntu snap-transitional pkg has epoch "1:" baked
    # into its version (e.g. 1:1snap1-0ubuntu5), which apt sees as newer than
    # the Mozilla deb (e.g. 150.0.3~build1). The pin still forces Mozilla; this
    # flag just suppresses apt's safety prompt about the version-number drop.
    run_sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --allow-downgrades firefox
}

install_typora() {
    if dpkg -s typora >/dev/null 2>&1; then
        log "apps: typora already installed"; return 0
    fi
    log "apps: setting up Typora repo + installing typora"
    curl -fsSL https://typora.io/linux/public-key.asc \
        | run_sudo gpg --dearmor -o /usr/share/keyrings/typora.gpg
    echo "deb [signed-by=/usr/share/keyrings/typora.gpg] https://typora.io/linux ./" \
        | run_sudo tee /etc/apt/sources.list.d/typora.list >/dev/null
    APT_UPDATED=0
    apt_install typora
    # Inconsolata for the monospace theme (Typora monospace theme expects it).
    apt_install fonts-inconsolata
}

install_apps() {
    # Pull the apps lists from identity.yaml.
    local -a browsers terminal_tools
    mapfile -t browsers       < <(yq '.apps.browsers[]'        "$IDENTITY" 2>/dev/null)
    mapfile -t terminal_tools < <(yq '.apps.terminal_tools[]'  "$IDENTITY" 2>/dev/null)
    local markdown_editor file_manager screenshot
    markdown_editor=$(yq '.apps.markdown_editor // ""' "$IDENTITY")
    file_manager=$(yq    '.apps.file_manager    // ""' "$IDENTITY")
    screenshot=$(yq      '.apps.screenshot      // ""' "$IDENTITY")

    if [ "$DRY_RUN" = 1 ]; then
        log "apps: DRY-RUN — would install browsers=[${browsers[*]}] editor=$markdown_editor tools=[${terminal_tools[*]}] file-mgr=$file_manager screenshot=$screenshot"
        return 0
    fi

    # Browsers
    local b
    for b in "${browsers[@]}"; do
        case "$b" in
            edge)     install_edge ;;
            chrome)   install_chrome ;;
            chromium) warn "apps: chromium snap install is no longer supported — use 'chrome' or add a chromium PPA manually" ;;
            firefox)  install_firefox ;;
            brave|"") : ;;
            *)        warn "apps: unknown browser '$b' — skipping" ;;
        esac
    done

    # Markdown editor
    case "$markdown_editor" in
        typora) install_typora ;;
        none|"") : ;;
        *)      warn "apps: unknown markdown_editor '$markdown_editor' — skipping" ;;
    esac

    # Terminal tools
    local t
    for t in "${terminal_tools[@]}"; do
        case "$t" in
            btop|bat|vim|tmux|jq|fd-find|ripgrep|neovim|htop) apt_install "$t" ;;
            glow)    run_sudo snap install glow ;;
            "")      : ;;
            *)       apt_install "$t" ;;
        esac
    done

    # File manager
    case "$file_manager" in
        thunar|nautilus|dolphin|pcmanfm) apt_install "$file_manager" ;;
        none|"") : ;;
        *)       warn "apps: unknown file_manager '$file_manager' — skipping" ;;
    esac

    # Screenshot tool
    case "$screenshot" in
        flameshot) apt_install flameshot ;;
        scrot)     apt_install scrot ;;
        gnome-screenshot) apt_install gnome-screenshot ;;
        none|"")   : ;;
        *)         warn "apps: unknown screenshot tool '$screenshot' — skipping" ;;
    esac

    log "apps: installed selected operator apps from identity.apps.*"
}

# --- install_vm_guest: guest-only tweaks, no-op on bare metal --------------

install_vm_guest() {
    local virt
    virt=$(systemd-detect-virt 2>/dev/null || echo none)
    if [ "$virt" = none ]; then
        log "vm-guest: not a VM (systemd-detect-virt=none) — nothing to do"
        return 0
    fi

    if [ "$DRY_RUN" = 1 ]; then
        log "vm-guest: DRY-RUN — would disable fwupd-refresh.timer (virt=$virt)"
        return 0
    fi

    # fwupd treats the guest's Secure Boot db/dbx EFI vars as updatable
    # firmware and nags in the SSH MOTD. See os/vm-guest/README.md.
    if systemctl list-unit-files fwupd-refresh.timer >/dev/null 2>&1; then
        run_sudo systemctl disable --now fwupd-refresh.timer >/dev/null 2>&1 || true
        run_sudo rm -f /run/motd.d/85-fwupd
        log "vm-guest: disabled fwupd-refresh.timer (virt=$virt) — firmware MOTD nag silenced"
    fi
}

# --- Drive components -----------------------------------------------------

# Pick the list of components to run
if [ "${#COMPONENTS_REQUESTED[@]}" -gt 0 ]; then
    COMPONENTS=("${COMPONENTS_REQUESTED[@]}")
else
    mapfile -t COMPONENTS < <(yq '.components_enabled[]' "$IDENTITY")
fi

[ "${#COMPONENTS[@]}" -eq 0 ] && die "no components selected (identity.components_enabled is empty?)."

log "identity: ${OS_NAME} (${OS_NAME_LOWER}) — '${TAGLINE}' — operator ${USERNAME}"
log "components: ${COMPONENTS[*]}"

for component in "${COMPONENTS[@]}"; do
    render_component "$component"
    install_hook="install_${component//-/_}"
    if declare -F "$install_hook" >/dev/null; then
        "$install_hook"
    else
        warn "$component: no install_$component() hook defined yet — rendered only, not installed."
    fi
done

log "done."
