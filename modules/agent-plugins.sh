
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
#               marketplace add` + `codex plugin add`. Antigravity — `agy plugin
#               install` + `agy plugin enable` when `agy` is on PATH, or in
#               cloud sandboxes without `agy`, installs the plugin's `hooks.json`
#               (with absolute script paths) and skills into `~/.gemini/config/`.
#    params   : the plugins to install, e.g. `agent-plugins[compose-render,android-simulator,pr-watch]`.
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

# Antigravity: use `agy plugin install` + `enable` when the CLI is present; in
# cloud VMs (Remote Agents) without `agy`, install each plugin's root
# `hooks.json` (rewriting plugin-relative `./scripts/...` paths to absolute
# paths under ~/.local/share/cooee/agent-plugins/<plugin>/scripts/) into
# `~/.gemini/config/hooks.json` and copy its skills into `~/.gemini/config/skills/`.
cooee_antigravity_cache_dir() {
  printf '%s\n' "${XDG_CACHE_HOME:-$HOME/.cache}/coo-ee/agent-plugins/$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME"
}

cooee_antigravity_data_dir() {
  printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/cooee/agent-plugins"
}

cooee_antigravity_plugin_installed() {  # <plugin>
  local p="$1"
  if command -v agy >/dev/null 2>&1; then
    agy plugin list </dev/null 2>/dev/null | grep -qE "(^|[[:space:]])${p}([[:space:]]|$)"
    return
  fi
  local hooks_file="$HOME/.gemini/config/hooks.json"
  if [[ -f "$hooks_file" ]]; then
    if command -v python3 >/dev/null 2>&1; then
      python3 - "$hooks_file" "$p" <<'PY' 2>/dev/null && return 0
import json, sys
data = json.load(open(sys.argv[1]))
sys.exit(0 if isinstance(data, dict) and sys.argv[2] in data else 1)
PY
    fi
  fi
  [[ -d "$HOME/.gemini/config/skills/$p" ]]
}

cooee_antigravity_fetch_marketplace() {
  if [[ -n "${COOEE_AGENT_PLUGINS_SOURCE_DIR:-}" && -d "$COOEE_AGENT_PLUGINS_SOURCE_DIR" ]]; then
    printf '%s\n' "$COOEE_AGENT_PLUGINS_SOURCE_DIR"
    return 0
  fi
  command -v git >/dev/null 2>&1 || return 1
  local dest; dest="$(cooee_antigravity_cache_dir)"
  mkdir -p "$(dirname "$dest")"
  if [[ -d "$dest/.git" ]]; then
    git -C "$dest" fetch --quiet --depth 1 origin HEAD </dev/null >/dev/null 2>&1 \
      && git -C "$dest" reset --quiet --hard FETCH_HEAD </dev/null >/dev/null 2>&1 || true
  else
    git clone --quiet --depth 1 "https://github.com/$COOEE_AGENT_PLUGINS_MARKETPLACE.git" "$dest" </dev/null >/dev/null 2>&1 || return 1
  fi
  printf '%s\n' "$dest"
}

cooee_antigravity_cloud_install_plugin() {  # <source_dir> <plugin>
  local src_root="$1" p="$2"
  local plugin_dir="$src_root/plugins/$p"
  if [[ ! -d "$plugin_dir" ]]; then
    warn "agent-plugins: plugin '$p' not found in $COOEE_AGENT_PLUGINS_MARKETPLACE (Antigravity)."
    return 1
  fi
  local installed_any=0

  if [[ -d "$plugin_dir/scripts" ]]; then
    local target_scripts; target_scripts="$(cooee_antigravity_data_dir)/$p/scripts"
    mkdir -p "$target_scripts"
    cp -R "$plugin_dir/scripts/." "$target_scripts/"
    chmod +x "$target_scripts"/* 2>/dev/null || true
  fi

  if [[ -f "$plugin_dir/hooks.json" ]]; then
    local hooks_dest="$HOME/.gemini/config/hooks.json"
    local target_scripts; target_scripts="$(cooee_antigravity_data_dir)/$p/scripts"
    mkdir -p "$(dirname "$hooks_dest")"
    [[ -s "$hooks_dest" ]] || printf '{}\n' > "$hooks_dest"
    if command -v python3 >/dev/null 2>&1; then
      python3 - "$plugin_dir/hooks.json" "$hooks_dest" "$target_scripts" <<'PY' && installed_any=1
import json, sys
src_path, dst_path, scripts_dir = sys.argv[1], sys.argv[2], sys.argv[3].rstrip("/")
src = json.load(open(src_path, encoding="utf-8"))
dst = json.load(open(dst_path, encoding="utf-8"))
if not isinstance(dst, dict):
    dst = {}

def rewrite(value):
    if isinstance(value, dict):
        out = {}
        for k, v in value.items():
            if k == "command" and isinstance(v, str) and v.startswith("./scripts/"):
                out[k] = scripts_dir + "/" + v[len("./scripts/"):]
            else:
                out[k] = rewrite(v)
        return out
    if isinstance(value, list):
        return [rewrite(item) for item in value]
    return value

for key, val in src.items():
    dst[key] = rewrite(val)
with open(dst_path, "w", encoding="utf-8") as fh:
    json.dump(dst, fh, indent=2)
    fh.write("\n")
PY
    elif command -v node >/dev/null 2>&1; then
      node -e '
        const fs = require("fs");
        const [srcPath, dstPath, scriptsDir] = process.argv.slice(1);
        const prefix = scriptsDir.replace(/\/+$/, "") + "/";
        const src = JSON.parse(fs.readFileSync(srcPath, "utf8"));
        let dst = JSON.parse(fs.readFileSync(dstPath, "utf8"));
        if (!dst || typeof dst !== "object" || Array.isArray(dst)) dst = {};
        const rewrite = (v) => {
          if (Array.isArray(v)) return v.map(rewrite);
          if (v && typeof v === "object") {
            const out = {};
            for (const [k, val] of Object.entries(v)) {
              out[k] = k === "command" && typeof val === "string" && val.startsWith("./scripts/")
                ? prefix + val.slice("./scripts/".length)
                : rewrite(val);
            }
            return out;
          }
          return v;
        };
        for (const [k, v] of Object.entries(src)) dst[k] = rewrite(v);
        fs.writeFileSync(dstPath, JSON.stringify(dst, null, 2) + "\n");' \
        "$plugin_dir/hooks.json" "$hooks_dest" "$target_scripts" && installed_any=1
    else
      warn "agent-plugins: could not merge $p hooks into ~/.gemini/config/hooks.json (no python3/node)."
    fi
  fi

  if [[ -d "$plugin_dir/skills" ]]; then
    local skill_dir skill_name
    for skill_dir in "$plugin_dir/skills"/*; do
      [[ -d "$skill_dir" ]] || continue
      skill_name="$(basename "$skill_dir")"
      mkdir -p "$HOME/.gemini/config/skills/$skill_name"
      cp -R "$skill_dir/." "$HOME/.gemini/config/skills/$skill_name/"
      installed_any=1
    done
  fi

  if (( installed_any )); then
    ok "agent-plugins: installed $p into ~/.gemini/config/ (Antigravity cloud)."
  fi
}

cooee_antigravity_plugins_install() {  # <plugin> ...
  if ! cooee_agent_present gemini && ! command -v agy >/dev/null 2>&1; then
    return 0
  fi
  local p
  if command -v agy >/dev/null 2>&1; then
    local listed
    listed="$(agy plugin list </dev/null 2>/dev/null || true)"
    for p in "$@"; do
      if printf '%s\n' "$listed" | grep -qE "(^|[[:space:]])${p}([[:space:]]|$)"; then
        ok "agent-plugins: $p already installed (Antigravity)."
        continue
      fi
      if agy plugin install "https://github.com/$COOEE_AGENT_PLUGINS_MARKETPLACE/tree/main/plugins/$p" </dev/null >/dev/null 2>&1 \
         && agy plugin enable "$p" </dev/null >/dev/null 2>&1; then
        ok "agent-plugins: installed $p (Antigravity)."
      else
        warn "agent-plugins: 'agy plugin install $p' failed."
      fi
    done
    return 0
  fi

  local src_dir
  if ! src_dir="$(cooee_antigravity_fetch_marketplace)"; then
    warn "agent-plugins: could not fetch $COOEE_AGENT_PLUGINS_MARKETPLACE for Antigravity cloud hooks/skills."
    return 0
  fi
  for p in "$@"; do
    cooee_antigravity_cloud_install_plugin "$src_dir" "$p" || true
  done
}

# Fast-path presence: every requested plugin is installed for Claude Code (and
# for Antigravity when present). A plugin only declared, waiting for Claude
# Code's startup to fetch it, is not — so the next session's hook finishes it.
cooee_present_agent-plugins() {
  local p check_ag=0
  if cooee_agent_present gemini || command -v agy >/dev/null 2>&1; then
    check_ag=1
  fi
  local -a params=()
  [[ -n "${_MODULE_PARAMS[agent-plugins]:-}" ]] && IFS=',' read -r -a params <<< "${_MODULE_PARAMS[agent-plugins]}"
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    if (( check_ag )) && ! cooee_antigravity_plugin_installed "$p"; then
      return 1
    fi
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
  cooee_antigravity_plugins_install "${plugins[@]}"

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
