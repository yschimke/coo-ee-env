
# ===========================================================================
#  module: agent-plugins — the Compose agent plugins, installed into the agent
#    type     : agent plugins (NOT Nix packages, NOT bare skills): installed from
#               a plugin marketplace, by default yschimke/compose-agent-plugins,
#               through the agent's own plugin CLI.
#    software : the compose-render, android-simulator and compose-ui-builder agent plugins.
#               Claude Code: `claude plugin marketplace add` + `claude plugin
#               install <plugin>@<marketplace> --scope user`, which enables each
#               in ~/.claude/settings.json and fills the plugin cache, so the
#               session that starts after the setup script loads them. Without
#               the `claude` CLI, the same `extraKnownMarketplaces` and
#               `enabledPlugins` entries are written for Claude Code to install
#               at startup. Codex, when it is on the box — `codex plugin
#               marketplace add` + `codex plugin add`.
#    params   : the plugins to install, e.g. `agent-plugins[compose-render,android-simulator]`.
#               Default: compose-render, android-simulator, compose-ui-builder.
#               COOEE_AGENT_PLUGINS (space-separated, `none` for none) overrides
#               the list, so an implied install can be narrowed or turned off.
#    hosts    : github.com (the marketplace clone)
#  The plugins bring their MCP servers and skills, not their CLIs: the
#  `compose-render` plugin starts `compose-render mcp serve` (the `compose`
#  module installs it) and `android-simulator` starts `android-simulator mcp
#  serve` (the `android-simulator` module). `compose` implies both modules.
# ===========================================================================
register_module agent-plugins
need_host github.com "git clone of the agent plugin marketplace (yschimke/compose-agent-plugins)"
want_host preview.coo.ee "the hosted catalog + UI Builder MCP server the compose-ui-builder plugin connects to"

COOEE_AGENT_PLUGINS_MARKETPLACE="${COOEE_AGENT_PLUGINS_MARKETPLACE:-yschimke/compose-agent-plugins}"
# The marketplace's own name (its .claude-plugin/marketplace.json `name`), which
# every `<plugin>@<marketplace>` id carries.
COOEE_AGENT_PLUGINS_MARKETPLACE_NAME="${COOEE_AGENT_PLUGINS_MARKETPLACE_NAME:-compose-agent-plugins}"
COOEE_AGENT_PLUGINS_DEFAULT="compose-render android-simulator compose-ui-builder"
# The combined plugin: it carries what the three targeted ones do, so installing
# both loads every server and skill twice (compose-agent-plugins says to
# uninstall it first). A box that already has it enabled keeps it.
COOEE_AGENT_PLUGINS_COMBINED="compose-preview"

# The plugins to install, one per line: COOEE_AGENT_PLUGINS, else the request's
# params, else the default set. Names only — anything else is dropped.
cooee_agent_plugins_list() {  # [param ...]
  local list
  if [[ -n "${COOEE_AGENT_PLUGINS:-}" ]]; then
    list="$COOEE_AGENT_PLUGINS"
  elif (( $# )); then
    list="$*"
  else
    list="$COOEE_AGENT_PLUGINS_DEFAULT"
  fi
  local p
  for p in ${list//,/ }; do
    [[ "$p" == none ]] && continue
    [[ "$p" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || { warn "agent-plugins: ignoring '$p' (not a plugin name)."; continue; }
    printf '%s\n' "$p"
  done
}

# True when Claude Code has <plugin>@<marketplace> enabled AND in its plugin cache
# — enabled alone means it is still to be downloaded at the next startup.
cooee_claude_plugin_installed() {  # <plugin>
  local id="$1@$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME" key
  while IFS= read -r key; do
    [[ "$key" == "$id" ]] || continue
    compgen -G "$(cooee_global_claude_dir)/plugins/cache/$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME/$1/*" >/dev/null
    return
  done < <(cooee_claude_enabled_plugins)
  return 1
}

# Declare the marketplace and enable <plugin>... in the global settings without
# the CLI, merging into what is there. Claude Code adds a marketplace declared in
# `extraKnownMarketplaces` and installs the plugins `enabledPlugins` names when it
# starts. Same JSON-tool ladder as the SessionStart hook merge.
cooee_claude_plugins_declare() {  # <plugin> ...
  local settings dir name="$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME" repo="$COOEE_AGENT_PLUGINS_MARKETPLACE"
  dir="$(cooee_global_claude_dir)"; settings="$dir/settings.json"
  mkdir -p "$dir"
  [[ -s "$settings" ]] || printf '{}\n' > "$settings"
  local ids; ids="$(printf '%s\n' "$@" | sed "s/\$/@$name/")"
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$settings" "$name" "$repo" "$ids" <<'PY' && return 0
import json, sys
path, name, repo, ids = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4].split()
with open(path) as f: d = json.load(f)
d.setdefault("extraKnownMarketplaces", {})[name] = {"source": {"source": "github", "repo": repo}}
enabled = d.setdefault("enabledPlugins", {})
for i in ids: enabled[i] = True
with open(path, "w") as f:
    json.dump(d, f, indent=2); f.write("\n")
PY
  elif command -v jq >/dev/null 2>&1; then
    local tmp; tmp="$(mktemp)"
    jq --arg n "$name" --arg r "$repo" --arg ids "$ids" '
        .extraKnownMarketplaces[$n] = {source: {source: "github", repo: $r}}
        | reduce ($ids | split("\n")[] | select(length > 0)) as $i (.; .enabledPlugins[$i] = true)' \
      "$settings" > "$tmp" && mv "$tmp" "$settings" && return 0
    rm -f "$tmp"
  elif command -v node >/dev/null 2>&1; then
    node -e '
      const fs = require("fs"), [p, n, r, ids] = process.argv.slice(1);
      const d = JSON.parse(fs.readFileSync(p, "utf8"));
      (d.extraKnownMarketplaces ||= {})[n] = { source: { source: "github", repo: r } };
      d.enabledPlugins ||= {};
      for (const i of ids.split("\n").filter(Boolean)) d.enabledPlugins[i] = true;
      fs.writeFileSync(p, JSON.stringify(d, null, 2) + "\n");' "$settings" "$name" "$repo" "$ids" && return 0
  fi
  warn "agent-plugins: could not update ${settings/#$HOME/\~} (no python3/jq/node); install with /plugin in Claude Code."
  return 1
}

cooee_claude_plugins_install() {  # <plugin> ...
  local name="$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME" p
  local -a want=()
  if cooee_claude_enabled_plugins | grep -qxF "$COOEE_AGENT_PLUGINS_COMBINED@$name"; then
    for p in "$@"; do
      if [[ "$p" == "$COOEE_AGENT_PLUGINS_COMBINED" ]]; then want+=("$p"); continue; fi
      log "agent-plugins: $p skipped — the combined $COOEE_AGENT_PLUGINS_COMBINED@$name is enabled and already carries it (uninstall that one to switch)."
    done
  else
    want=("$@")
  fi
  local -a missing=()
  for p in "${want[@]}"; do
    if cooee_claude_plugin_installed "$p"; then ok "agent-plugins: $p@$name already installed (Claude Code)."
    else missing+=("$p"); fi
  done
  (( ${#missing[@]} )) || return 0

  if ! command -v claude >/dev/null 2>&1; then
    cooee_claude_plugins_declare "${missing[@]}" \
      && ok "agent-plugins: enabled ${missing[*]} from $name in ${COOEE_AGENT_PLUGINS_MARKETPLACE}; Claude Code installs them when it starts."
    return 0
  fi
  # stdin from /dev/null: never wait on a prompt. Run from $HOME so a project's
  # .claude/settings.json is not the scope written to.
  if ! (cd "$HOME" && claude plugin marketplace add "$COOEE_AGENT_PLUGINS_MARKETPLACE" </dev/null >/dev/null 2>&1); then
    warn "agent-plugins: 'claude plugin marketplace add $COOEE_AGENT_PLUGINS_MARKETPLACE' failed (is github.com reachable?); declaring the plugins for Claude Code to install at startup."
    cooee_claude_plugins_declare "${missing[@]}"
    return 0
  fi
  for p in "${missing[@]}"; do
    if (cd "$HOME" && claude plugin install "$p@$name" --scope user </dev/null >/dev/null 2>&1); then
      ok "agent-plugins: installed $p@$name (Claude Code)."
    else
      warn "agent-plugins: 'claude plugin install $p@$name' failed; declaring it for Claude Code to install at startup."
      cooee_claude_plugins_declare "$p"
    fi
  done
}

# Codex reads the same marketplace (.claude-plugin/marketplace.json) through its
# own plugin CLI. Best effort: an older Codex without `plugin` just warns.
cooee_codex_plugins_install() {  # <plugin> ...
  cooee_agent_present codex || return 0
  if ! command -v codex >/dev/null 2>&1; then
    log "agent-plugins: Codex has no 'codex' CLI on PATH here; add the marketplace with 'codex plugin marketplace add $COOEE_AGENT_PLUGINS_MARKETPLACE'."
    return 0
  fi
  local name="$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME" p
  if ! codex plugin marketplace add "$COOEE_AGENT_PLUGINS_MARKETPLACE" </dev/null >/dev/null 2>&1 \
     && ! codex plugin list </dev/null 2>/dev/null | grep -q "@$name"; then
    warn "agent-plugins: 'codex plugin marketplace add $COOEE_AGENT_PLUGINS_MARKETPLACE' failed; enable the plugins from /plugins in Codex."
    return 0
  fi
  for p in "$@"; do
    if codex plugin add "$p@$name" </dev/null >/dev/null 2>&1; then
      ok "agent-plugins: installed $p@$name (Codex)."
    else
      warn "agent-plugins: 'codex plugin add $p@$name' failed; enable it from /plugins in Codex."
    fi
  done
}

# Fast-path presence: every requested plugin is installed for Claude Code. (A
# plugin only declared, waiting for Claude Code's startup to fetch it, is not —
# so the next session's hook finishes the install with the CLI.)
cooee_present_agent-plugins() {
  local p
  local -a params=()
  [[ -n "${_MODULE_PARAMS[agent-plugins]:-}" ]] && IFS=',' read -r -a params <<< "${_MODULE_PARAMS[agent-plugins]}"
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    cooee_claude_plugin_installed "$p" && continue
    cooee_claude_enabled_plugins | grep -qxF "$COOEE_AGENT_PLUGINS_COMBINED@$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME" && continue
    return 1
  done < <(cooee_agent_plugins_list "${params[@]}")
  return 0
}

module_agent-plugins() {
  local -a plugins=()
  mapfile -t plugins < <(cooee_agent_plugins_list "$@")
  if (( ! ${#plugins[@]} )); then
    log "agent-plugins: no plugins requested (COOEE_AGENT_PLUGINS=${COOEE_AGENT_PLUGINS:-})."
    return 0
  fi
  log "agent-plugins: ${plugins[*]} from ${COOEE_AGENT_PLUGINS_MARKETPLACE}"
  cooee_claude_plugins_install "${plugins[@]}"
  cooee_codex_plugins_install "${plugins[@]}"

  # A plugin brings its MCP server's config, not the command it runs.
  local p
  for p in "${plugins[@]}"; do
    case "$p" in
      compose-render)
        command -v compose-render >/dev/null 2>&1 || command -v compose-preview >/dev/null 2>&1 \
          || cooee_module_requested compose \
          || log "agent-plugins: compose-render needs the compose-render CLI — add the 'compose' module, or let the plugin's setup skill install it." ;;
      android-simulator)
        command -v android-simulator >/dev/null 2>&1 || cooee_module_requested android-simulator \
          || log "agent-plugins: android-simulator needs the android-simulator CLI — add the 'android-simulator' module, or let the plugin's setup skill install it." ;;
    esac
  done
  return 0
}
