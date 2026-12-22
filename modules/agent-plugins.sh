
# ===========================================================================
#  module: agent-plugins — the Compose agent plugins, installed into the agent
#    type     : agent plugins: installed from
#               a plugin marketplace, by default yschimke/compose-agent-plugins,
#               through the agent's own plugin CLI.
#    software : the compose-render, android-simulator, compose-ui-builder and pr-watch agent plugins.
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
#    params   : the plugins to install, e.g. `agent-plugins[compose-render,android-simulator]`.
#               Default: compose-render, android-simulator, compose-ui-builder, pr-watch.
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
COOEE_AGENT_PLUGINS_DEFAULT="compose-render android-simulator compose-ui-builder pr-watch"
# The combined plugin: it carries what the three Compose ones do, so installing
# both loads every server and skill twice (compose-agent-plugins says to
# uninstall it first). A box that already has it enabled keeps it; standalone
# plugins not carried by it (like pr-watch) still install.
COOEE_AGENT_PLUGINS_COMBINED="compose-preview"

cooee_plugin_in_combined() {  # <plugin>
  case "$1" in
    compose-render|android-simulator|compose-ui-builder) return 0 ;;
    *) return 1 ;;
  esac
}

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
  cooee_incomplete "agent-plugins: could not update ${settings/#$HOME/\~} (no python3/jq/node); install with /plugin in Claude Code."
  return 1
}

cooee_claude_plugins_install() {  # <plugin> ...
  local name="$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME" p
  local -a want=()
  if cooee_claude_enabled_plugins | grep -qxF "$COOEE_AGENT_PLUGINS_COMBINED@$name"; then
    for p in "$@"; do
      if ! cooee_plugin_in_combined "$p"; then want+=("$p"); continue; fi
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

# Shared local cache & owned data dirs for cloud/headless plugin installs (where
# the host's plugin CLI is absent and hooks/skills are installed directly).
cooee_agent_plugins_cache_dir() {
  printf '%s\n' "${XDG_CACHE_HOME:-$HOME/.cache}/coo-ee/agent-plugins/$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME"
}

cooee_agent_plugins_data_dir() {
  printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/cooee/agent-plugins"
}

cooee_agent_plugins_fetch_marketplace() {
  if [[ -n "${COOEE_AGENT_PLUGINS_SOURCE_DIR:-}" && -d "$COOEE_AGENT_PLUGINS_SOURCE_DIR" ]]; then
    printf '%s\n' "$COOEE_AGENT_PLUGINS_SOURCE_DIR"
    return 0
  fi
  command -v git >/dev/null 2>&1 || return 1
  local dest; dest="$(cooee_agent_plugins_cache_dir)"
  mkdir -p "$(dirname "$dest")"
  if [[ -d "$dest/.git" ]]; then
    git -C "$dest" fetch --quiet --depth 1 origin HEAD </dev/null >/dev/null 2>&1 \
      && git -C "$dest" reset --quiet --hard FETCH_HEAD </dev/null >/dev/null 2>&1 || true
  else
    git clone --quiet --depth 1 "https://github.com/$COOEE_AGENT_PLUGINS_MARKETPLACE.git" "$dest" </dev/null >/dev/null 2>&1 || return 1
  fi
  printf '%s\n' "$dest"
}

# Copy a plugin's scripts into our owned data dir (idempotent).
cooee_agent_plugins_stage_scripts() {  # <plugin_dir> <plugin>
  local plugin_dir="$1" p="$2"
  local target_scripts; target_scripts="$(cooee_agent_plugins_data_dir)/$p/scripts"
  if [[ -d "$plugin_dir/scripts" ]]; then
    mkdir -p "$target_scripts"
    cp -R "$plugin_dir/scripts/." "$target_scripts/"
    chmod +x "$target_scripts"/* 2>/dev/null || true
  fi
  printf '%s\n' "$target_scripts"
}

# Safely install a plugin's skills into <skills_dest_root> via symlink from our
# owned data dir, preserving any existing directory or external symlink owned by
# the user or another installer.
cooee_agent_plugins_link_skills() {  # <plugin_dir> <plugin> <skills_dest_root>
  local plugin_dir="$1" p="$2" dest_root="$3"
  [[ -d "$plugin_dir/skills" ]] || return 1
  local data_root; data_root="$(cooee_agent_plugins_data_dir)"
  local installed=1 skill_dir skill_name staged target existing_target
  for skill_dir in "$plugin_dir/skills"/*; do
    [[ -d "$skill_dir" ]] || continue
    skill_name="$(basename "$skill_dir")"
    staged="$data_root/$p/skills/$skill_name"
    mkdir -p "$staged"
    cp -R "$skill_dir/." "$staged/"
    mkdir -p "$dest_root"
    target="$dest_root/$skill_name"
    if [[ -L "$target" ]]; then
      existing_target="$(readlink "$target" 2>/dev/null || true)"
      if [[ "$existing_target" != "$data_root/"* ]]; then
        warn "agent-plugins: kept ${target/#$HOME/\~}, symlink owned by something else."
        continue
      fi
    elif [[ -e "$target" ]]; then
      warn "agent-plugins: kept ${target/#$HOME/\~}, installed by something else."
      continue
    fi
    ln -sfn "$staged" "$target"
    installed=0
  done
  return "$installed"
}

# Merge hook config JSON into <dst_path> in either "antigravity" format
# ({ "<plugin>": { Event: [...] } }) or "codex" format ({ "hooks": { Event: [...] } }),
# rewriting plugin-relative `./scripts/...` or `${CLAUDE_PLUGIN_ROOT}/scripts/...`
# executables to shell-quoted absolute paths under <scripts_dir>.
cooee_agent_plugins_merge_hooks() {  # <mode:antigravity|codex> <src_json> <dst_json> <scripts_dir>
  local mode="$1" src_json="$2" dst_json="$3" scripts_dir="$4"
  mkdir -p "$(dirname "$dst_json")"
  [[ -s "$dst_json" ]] || printf '{}\n' > "$dst_json"
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$mode" "$src_json" "$dst_json" "$scripts_dir" <<'PY' && return 0
import json, re, shlex, sys

mode, src_path, dst_path, scripts_dir = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4].rstrip("/")
src = json.load(open(src_path, encoding="utf-8"))
dst = json.load(open(dst_path, encoding="utf-8"))
if not isinstance(dst, dict):
    dst = {}

CMD_RE = re.compile(
    r'^(?:"\$\{CLAUDE_PLUGIN_ROOT\}/scripts/([^"]+)"|\$\{CLAUDE_PLUGIN_ROOT\}/scripts/(\S+)|\./scripts/(\S+))(.*)$'
)

def rewrite_cmd(cmd):
    m = CMD_RE.match(cmd)
    if not m:
        return cmd
    rel = m.group(1) or m.group(2) or m.group(3)
    rest = m.group(4) or ""
    return shlex.quote(f"{scripts_dir}/{rel}") + rest

def rewrite(value):
    if isinstance(value, dict):
        out = {}
        for k, v in value.items():
            if k == "command" and isinstance(v, str):
                out[k] = rewrite_cmd(v)
            else:
                out[k] = rewrite(v)
        return out
    if isinstance(value, list):
        return [rewrite(item) for item in value]
    return value

rewritten = rewrite(src)
if mode == "antigravity":
    for key, val in rewritten.items():
        dst[key] = val
elif mode == "codex":
    src_hooks = rewritten.get("hooks") if isinstance(rewritten.get("hooks"), dict) else {}
    dst_hooks = dst.setdefault("hooks", {})
    if not isinstance(dst_hooks, dict):
        dst_hooks = {}
        dst["hooks"] = dst_hooks
    for event_name, entries in src_hooks.items():
        if not isinstance(entries, list):
            continue
        existing = dst_hooks.setdefault(event_name, [])
        if not isinstance(existing, list):
            existing = []
            dst_hooks[event_name] = existing
        seen_entries = {json.dumps(item, sort_keys=True) for item in existing}
        for entry in entries:
            sig = json.dumps(entry, sort_keys=True)
            if sig in seen_entries:
                continue
            existing.append(entry)
            seen_entries.add(sig)

with open(dst_path, "w", encoding="utf-8") as fh:
    json.dump(dst, fh, indent=2)
    fh.write("\n")
PY
  elif command -v node >/dev/null 2>&1; then
    node -e '
      const fs = require("fs");
      const [mode, srcPath, dstPath, scriptsDir] = process.argv.slice(1);
      const base = scriptsDir.replace(/\/+$/, "");
      const src = JSON.parse(fs.readFileSync(srcPath, "utf8"));
      let dst = JSON.parse(fs.readFileSync(dstPath, "utf8"));
      if (!dst || typeof dst !== "object" || Array.isArray(dst)) dst = {};
      const shellQuote = (s) => (/^[A-Za-z0-9_@%+=:,./-]+$/.test(s) ? s : "'"'"'" + s.replace(/'\''/g, "'"'"'\\'"'"''"'"'") + "'"'"'");
      const cmdRe = /^(?:"\$\{CLAUDE_PLUGIN_ROOT\}\/scripts\/([^"]+)"|\$\{CLAUDE_PLUGIN_ROOT\}\/scripts\/(\S+)|\.\/scripts\/(\S+))(.*)$/;
      const rewriteCmd = (cmd) => {
        const m = cmdRe.exec(cmd);
        if (!m) return cmd;
        const rel = m[1] || m[2] || m[3];
        const rest = m[4] || "";
        return shellQuote(`${base}/${rel}`) + rest;
      };
      const rewrite = (v) => {
        if (Array.isArray(v)) return v.map(rewrite);
        if (v && typeof v === "object") {
          const out = {};
          for (const [k, val] of Object.entries(v)) {
            out[k] = k === "command" && typeof val === "string" ? rewriteCmd(val) : rewrite(val);
          }
          return out;
        }
        return v;
      };
      const canonical = (v) => {
        if (Array.isArray(v)) return "[" + v.map(canonical).join(",") + "]";
        if (v && typeof v === "object") {
          return "{" + Object.keys(v).sort().map((k) => JSON.stringify(k) + ":" + canonical(v[k])).join(",") + "}";
        }
        return JSON.stringify(v);
      };
      const rewritten = rewrite(src);
      if (mode === "antigravity") {
        for (const [k, v] of Object.entries(rewritten)) dst[k] = v;
      } else if (mode === "codex") {
        const srcHooks = rewritten && typeof rewritten.hooks === "object" && !Array.isArray(rewritten.hooks) ? rewritten.hooks : {};
        if (!dst.hooks || typeof dst.hooks !== "object" || Array.isArray(dst.hooks)) dst.hooks = {};
        for (const [ev, entries] of Object.entries(srcHooks)) {
          if (!Array.isArray(entries)) continue;
          if (!Array.isArray(dst.hooks[ev])) dst.hooks[ev] = [];
          const existing = dst.hooks[ev];
          const seen = new Set(existing.map(canonical));
          for (const entry of entries) {
            const sig = canonical(entry);
            if (seen.has(sig)) continue;
            existing.push(entry);
            seen.add(sig);
          }
        }
      }
      fs.writeFileSync(dstPath, JSON.stringify(dst, null, 2) + "\n");' \
      "$mode" "$src_json" "$dst_json" "$scripts_dir" && return 0
  fi
  cooee_incomplete "agent-plugins: could not merge hooks into ${dst_json/#$HOME/\~} (no python3/node)."
  return 1
}

# Codex reads the same marketplace (.claude-plugin/marketplace.json) through its
# own plugin CLI. In cloud/headless sandboxes without `codex` on PATH, install
# each plugin's `hooks/codex-hooks.json` into `$CODEX_HOME/hooks.json` and link
# its skills into `~/.agents/skills/`.
cooee_codex_plugin_installed() {  # <plugin>
  local p="$1" name="$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME"
  if command -v codex >/dev/null 2>&1; then
    # The catalog includes available plugins with status "not installed".
    codex plugin list </dev/null 2>/dev/null | awk -v id="$p@$name" '
      $1 == id && ($2 == "installed" || ($2 == "installed," && $3 == "enabled") || $2 == "enabled") { found=1 }
      END { exit !found }'
    return
  fi
  local codex_home="${CODEX_HOME:-$HOME/.codex}"
  [[ -f "$codex_home/.cooee-plugins/$p" ]]
}

cooee_codex_cloud_install_plugin() {  # <source_dir> <plugin>
  local src_root="$1" p="$2"
  local plugin_dir="$src_root/plugins/$p"
  if [[ ! -d "$plugin_dir" ]]; then
    cooee_incomplete "agent-plugins: plugin '$p' not found in $COOEE_AGENT_PLUGINS_MARKETPLACE (Codex)."
    return 1
  fi
  local installed_any=0 hooks_ok=1 target_scripts codex_home hooks_src
  target_scripts="$(cooee_agent_plugins_stage_scripts "$plugin_dir" "$p")"
  codex_home="${CODEX_HOME:-$HOME/.codex}"

  hooks_src=""
  if [[ -f "$plugin_dir/hooks/codex-hooks.json" ]]; then
    hooks_src="$plugin_dir/hooks/codex-hooks.json"
  elif [[ -f "$plugin_dir/hooks/hooks.json" ]]; then
    hooks_src="$plugin_dir/hooks/hooks.json"
  fi
  if [[ -n "$hooks_src" ]]; then
    if cooee_agent_plugins_merge_hooks codex "$hooks_src" "$codex_home/hooks.json" "$target_scripts"; then
      installed_any=1
    else
      hooks_ok=0
    fi
  fi

  if cooee_agent_plugins_link_skills "$plugin_dir" "$p" "$HOME/.agents/skills"; then
    installed_any=1
  fi

  if (( installed_any && hooks_ok )); then
    mkdir -p "$codex_home/.cooee-plugins"
    : > "$codex_home/.cooee-plugins/$p"
    ok "agent-plugins: installed $p into ${codex_home/#$HOME/\~}/ (Codex cloud)."
  else
    return 1
  fi
}

cooee_codex_plugins_install() {  # <plugin> ...
  cooee_agent_present codex || return 0
  local failed=0
  if ! command -v codex >/dev/null 2>&1; then
    local src_dir p
    if ! src_dir="$(cooee_agent_plugins_fetch_marketplace)"; then
      log "agent-plugins: Codex has no 'codex' CLI on PATH here; add the marketplace with 'codex plugin marketplace add $COOEE_AGENT_PLUGINS_MARKETPLACE'."
      return 1
    fi
    for p in "$@"; do
      cooee_codex_cloud_install_plugin "$src_dir" "$p" || failed=1
    done
    return "$failed"
  fi
  local name="$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME" p
  if ! codex plugin marketplace add "$COOEE_AGENT_PLUGINS_MARKETPLACE" </dev/null >/dev/null 2>&1 \
     && ! codex plugin list </dev/null 2>/dev/null | grep -q "@$name"; then
    cooee_incomplete "agent-plugins: 'codex plugin marketplace add $COOEE_AGENT_PLUGINS_MARKETPLACE' failed; enable the plugins from /plugins in Codex."
    return 1
  fi
  for p in "$@"; do
    cooee_codex_plugin_installed "$p" && continue
    if codex plugin add "$p@$name" </dev/null >/dev/null && cooee_codex_plugin_installed "$p"; then
      ok "agent-plugins: installed $p@$name (Codex)."
    else
      cooee_incomplete "agent-plugins: 'codex plugin add $p@$name' failed; enable it from /plugins in Codex."
      failed=1
    fi
  done
  return "$failed"
}

# Antigravity: use `agy plugin install` + `enable` when the CLI is present; in
# cloud VMs (Remote Agents) without `agy`, install each plugin's root
# `hooks.json` (rewriting plugin-relative `./scripts/...` paths to shell-quoted
# absolute paths) into `~/.gemini/config/hooks.json` and `~/.agents/hooks.json`,
# link its skills into `~/.gemini/config/skills/` and `~/.agents/skills/`, and
# install any `rules/AGENTS.md` as a managed block in `~/.gemini/GEMINI.md`.
# Antigravity Remote discovers `~/.agents/skills/` and `~/.gemini/GEMINI.md`
# rather than `~/.gemini/config/`.
cooee_antigravity_hooks_has_plugin() {  # <hooks_file> <plugin>
  local hooks_file="$1" p="$2"
  [[ -f "$hooks_file" ]] || return 1
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$hooks_file" "$p" <<'PY' 2>/dev/null
import json, sys
data = json.load(open(sys.argv[1]))
sys.exit(0 if isinstance(data, dict) and sys.argv[2] in data else 1)
PY
    return
  fi
  return 1
}

cooee_antigravity_plugin_installed() {  # <plugin>
  local p="$1"
  if command -v agy >/dev/null 2>&1; then
    agy plugin list </dev/null 2>/dev/null | grep -qE "(^|[[:space:]])${p}([[:space:]]|$)"
    return
  fi
  if cooee_antigravity_hooks_has_plugin "$HOME/.gemini/config/hooks.json" "$p" \
     && cooee_antigravity_hooks_has_plugin "$HOME/.agents/hooks.json" "$p"; then
    return 0
  fi
  [[ -d "$HOME/.gemini/config/skills/$p" && -d "$HOME/.agents/skills/$p" ]]
}

# Write a plugin's rules/AGENTS.md as a delimited managed block into each Gemini
# context file (normally ~/.gemini/GEMINI.md) so Antigravity Remote loads the
# plugin's always-on rules even without `agy plugin install`.
cooee_antigravity_install_plugin_rules() {  # <plugin_dir> <plugin>
  local plugin_dir="$1" p="$2"
  local rules_src="$plugin_dir/rules/AGENTS.md"
  [[ -f "$rules_src" ]] || return 1
  local mark_start="<!-- coo.ee/env:plugin-${p}:start -->"
  local mark_end="<!-- coo.ee/env:plugin-${p}:end -->"
  local gemini_name md dir tmp wrote=1
  while IFS= read -r gemini_name; do
    [[ -n "$gemini_name" ]] || continue
    md="$HOME/.gemini/$gemini_name"
    dir="$(dirname "$md")"
    mkdir -p "$dir" || continue
    tmp="$(mktemp "${TMPDIR:-/tmp}/cooee-plugin-rules.XXXXXX")" || continue
    if [[ -f "$md" ]]; then
      if ! awk -v s="$mark_start" -v e="$mark_end" '
            $0 == s { skip = 1; next }
            skip    { if ($0 == e) skip = 0; next }
            { print }' "$md" > "$tmp"; then
        rm -f "$tmp"
        continue
      fi
      printf '%s\n' "$(cat "$tmp")" > "$tmp.trim" && mv "$tmp.trim" "$tmp"
      [[ -s "$tmp" ]] && printf '\n' >> "$tmp"
    fi
    {
      printf '%s\n' "$mark_start"
      cat "$rules_src"
      printf '\n%s\n' "$mark_end"
    } >> "$tmp"
    if mv "$tmp" "$md"; then
      wrote=0
    else
      rm -f "$tmp"
    fi
  done < <(cooee_gemini_context_files)
  return "$wrote"
}

cooee_antigravity_cloud_install_plugin() {  # <source_dir> <plugin>
  local src_root="$1" p="$2"
  local plugin_dir="$src_root/plugins/$p"
  if [[ ! -d "$plugin_dir" ]]; then
    cooee_incomplete "agent-plugins: plugin '$p' not found in $COOEE_AGENT_PLUGINS_MARKETPLACE (Antigravity)."
    return 1
  fi
  local installed_any=0 target_scripts
  target_scripts="$(cooee_agent_plugins_stage_scripts "$plugin_dir" "$p")"

  if [[ -f "$plugin_dir/hooks.json" ]]; then
    cooee_agent_plugins_merge_hooks antigravity "$plugin_dir/hooks.json" "$HOME/.gemini/config/hooks.json" "$target_scripts" && installed_any=1
    cooee_agent_plugins_merge_hooks antigravity "$plugin_dir/hooks.json" "$HOME/.agents/hooks.json" "$target_scripts" && installed_any=1
  fi

  if cooee_agent_plugins_link_skills "$plugin_dir" "$p" "$HOME/.gemini/config/skills"; then
    installed_any=1
  fi
  if cooee_agent_plugins_link_skills "$plugin_dir" "$p" "$HOME/.agents/skills"; then
    installed_any=1
  fi

  if cooee_antigravity_install_plugin_rules "$plugin_dir" "$p"; then
    installed_any=1
  fi

  if (( installed_any )); then
    ok "agent-plugins: installed $p into ~/.gemini/config/ and ~/.agents/ (Antigravity cloud)."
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
        cooee_incomplete "agent-plugins: 'agy plugin install $p' failed."
      fi
    done
    return 0
  fi

  local src_dir
  if ! src_dir="$(cooee_agent_plugins_fetch_marketplace)"; then
    cooee_incomplete "agent-plugins: could not fetch $COOEE_AGENT_PLUGINS_MARKETPLACE for Antigravity cloud hooks/skills."
    return 0
  fi
  for p in "$@"; do
    cooee_antigravity_cloud_install_plugin "$src_dir" "$p" || true
  done
}

# Fast-path presence: every requested plugin is installed for Claude Code (and
# for Antigravity / Codex when present). A plugin only declared, waiting for
# Claude Code's startup to fetch it, is not — so the next session's hook finishes it.
cooee_present_agent-plugins() {
  local p check_ag=0 check_codex=0
  if cooee_agent_present gemini || command -v agy >/dev/null 2>&1; then
    check_ag=1
  fi
  if cooee_agent_present codex; then
    check_codex=1
  fi
  local -a params=()
  [[ -n "${_MODULE_PARAMS[agent-plugins]:-}" ]] && IFS=',' read -r -a params <<< "${_MODULE_PARAMS[agent-plugins]}"
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    if (( check_ag )) && ! cooee_antigravity_plugin_installed "$p"; then
      return 1
    fi
    if (( check_codex )) && ! cooee_codex_plugin_installed "$p"; then
      return 1
    fi
    cooee_claude_plugin_installed "$p" && continue
    if cooee_plugin_in_combined "$p" \
      && cooee_claude_enabled_plugins | grep -qxF "$COOEE_AGENT_PLUGINS_COMBINED@$COOEE_AGENT_PLUGINS_MARKETPLACE_NAME"; then
      continue
    fi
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
