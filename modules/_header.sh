#!/usr/bin/env bash
# ===========================================================================
#  coo.ee/env — composable dev-environment bootstrapper
# ---------------------------------------------------------------------------
#  This is the HEADER fragment. The hosted service concatenates:
#       _header.sh  +  <module>.sh ...  +  _footer.sh
#  to produce the script served at  https://env.coo.ee/<modules>.
#  The checked-in file  java,android  is one such rendering.
#  Edit fragments here; do not hand-edit the rendered artifact.
#  See README.md.
# ===========================================================================
set -euo pipefail

COOEE_VERSION="0.1.0"

# ---- GitHub Actions awareness ---------------------------------------------
# GitHub is just another cloud target, but it has its own log + env protocol.
# Inside a runner we mirror our output into the workflow log: collapsible
# ::group:: sections per module (see _footer) and ::warning::/::error::
# annotations that surface on the run summary. No-op everywhere else.
COOEE_GHA=0
[[ "${GITHUB_ACTIONS:-}" == "true" ]] && COOEE_GHA=1
gha_group()    { [[ $COOEE_GHA == 1 ]] && printf '::group::%s\n' "$*" >&2 || true; }
gha_endgroup() { [[ $COOEE_GHA == 1 ]] && printf '::endgroup::\n'     >&2 || true; }

# ---- logging --------------------------------------------------------------
if [[ -t 2 ]]; then
  _c_red=$'\033[31m'; _c_yel=$'\033[33m'; _c_grn=$'\033[32m'
  _c_blu=$'\033[34m'; _c_rst=$'\033[0m'
else
  _c_red=; _c_yel=; _c_grn=; _c_blu=; _c_rst=
fi
log()  { printf '%s[coo.ee]%s %s\n'   "$_c_blu" "$_c_rst" "$*" >&2; }
ok()   { printf '%s[coo.ee] OK%s %s\n' "$_c_grn" "$_c_rst" "$*" >&2; }
warn() { printf '%s[coo.ee] !!%s %s\n' "$_c_yel" "$_c_rst" "$*" >&2
         [[ $COOEE_GHA == 1 ]] && printf '::warning::%s\n' "$*" >&2 || true; }
die()  { printf '%s[coo.ee] XX%s %s\n' "$_c_red" "$_c_rst" "$*" >&2
         [[ $COOEE_GHA == 1 ]] && printf '::error::%s\n' "$*" >&2 || true; exit 1; }

# ---- persisted environment ------------------------------------------------
# Everything we export is also written to a profile file so a *new* shell can
# pick it up, and forwarded to the host harness env files when present
# (Claude Code SessionStart: $CLAUDE_ENV_FILE, GitHub Actions: $GITHUB_ENV).
#
# Two files are kept: COOEE_PROFILE is `export KEY=value` (source-able in a
# shell), COOEE_HARNESS_ENV is raw `KEY=value` (the format harness env files
# want). They are truncated lazily — only when we actually (re)provision — so
# the already-provisioned short-circuit can replay the PREVIOUS run's values.
COOEE_PROFILE="${COOEE_PROFILE:-$HOME/.config/coo-ee/env.sh}"
COOEE_HARNESS_ENV="${COOEE_HARNESS_ENV:-$HOME/.config/coo-ee/env.harness}"
mkdir -p "$(dirname "$COOEE_PROFILE")"

cooee_init_profile() { : > "$COOEE_PROFILE"; : > "$COOEE_HARNESS_ENV"; }

# Upsert a raw KEY=value line into whichever harness env files this run has
# (Claude Code's $CLAUDE_ENV_FILE, GitHub Actions' $GITHUB_ENV). Claude Code
# re-runs this whole bootstrap on every SessionStart — including resume and
# compact — and inlines $CLAUDE_ENV_FILE into the preamble of *every* Bash
# call. A naive `>>` re-appends the same lines on each re-fire, so the file —
# and thus every spawned command string — grows without bound until it trips
# the ~128 KiB argv limit (E2BIG) even though the resulting environment is
# tiny (hundreds of duplicate lines collapse to the same few vars). Upsert
# instead: rewrite the target so each key appears exactly once, which both
# caps growth and heals a file already bloated by the old append behaviour.
cooee_forward_to_harness() {  # cooee_forward_to_harness KEY=value
  local kv=$1 key=${1%%=*}
  cooee_env_file_upsert "${CLAUDE_ENV_FILE:-}" "$key" "$kv"
  cooee_env_file_upsert "${GITHUB_ENV:-}"     "$key" "$kv"
  return 0
}

# The counterpart: drop every `KEY=…` line from the harness env files, for a
# variable a PREVIOUS run forwarded and this one has decided must not be set.
# Harness files are upserted rather than rebuilt (see above), so without this a
# retired value outlives the run that retired it — and since Claude Code replays
# the file as the preamble of every Bash call, it would keep poisoning every
# command in the session. No-op when the key isn't there.
cooee_unforward_from_harness() {  # cooee_unforward_from_harness KEY
  cooee_env_file_delete "${CLAUDE_ENV_FILE:-}" "$1"
  cooee_env_file_delete "${GITHUB_ENV:-}"      "$1"
  return 0
}

# Heal a harness env file another tool poisoned. yschimke/skills' installer
# (before it learned to quote) appended two kinds of line to it:
#   * `JAVA_TOOL_OPTIONS=-D… -D…` unquoted, so every Bash call Claude Code makes
#     ran the second flag as a command ("-Dhttps.proxyPort=…: command not
#     found"), one more copy per container start; and
#   * `PATH=~/.local/bin:<jdk>/bin:$PATH`, which put whichever JDK it found
#     ahead of the one JAVA_HOME names, so `java` and JAVA_HOME disagreed.
# This script writes neither (JAVA_TOOL_OPTIONS is shell-only, and its PATH lines
# are expanded, never a literal $PATH), so such lines are someone else's breakage.
cooee_heal_harness_env() {
  local file="${CLAUDE_ENV_FILE:-}" tmp
  local jto="^JAVA_TOOL_OPTIONS=[^'\"][^ ]* "
  local jdk="^PATH=${HOME}/\.local/bin:[^:]*(jvm|jdk|java)[^:]*/bin:.*\\\$PATH\$"
  [[ -n "$file" && -f "$file" ]] || return 0
  grep -qE -- "$jto|$jdk" "$file" 2>/dev/null || return 0
  tmp=$(mktemp "${file}.cooee.XXXXXX" 2>/dev/null) || return 0
  grep -vE -- "$jto|$jdk" "$file" > "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$file"
  ok "Removed lines another installer left in the Claude Code env file (an unquoted JAVA_TOOL_OPTIONS ran as commands in every shell; a PATH entry put a different JDK ahead of JAVA_HOME's)."
}

# Remove every `KEY=…` line from FILE, atomically. No-op when FILE is empty
# (harness absent), missing, or carries no such key.
cooee_env_file_delete() {  # cooee_env_file_delete FILE KEY
  local file=$1 key=$2
  [[ -n "$file" && -e "$file" ]] || return 0
  grep -q -- "^${key}=" "$file" 2>/dev/null || return 0
  local tmp
  tmp=$(mktemp "${file}.cooee.XXXXXX" 2>/dev/null) || return 0
  grep -v -- "^${key}=" "$file" > "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$file"
}

# Replace every existing `KEY=…` line in FILE with LINE (appending if none was
# present), leaving all other lines — including keys written by other harness
# hooks — untouched. No-op when FILE is empty (harness absent). Atomic via a
# sibling temp file + rename so a concurrent reader never sees a torn file.
cooee_env_file_upsert() {  # cooee_env_file_upsert FILE KEY LINE
  local file=$1 key=$2 line=$3
  [[ -n "$file" ]] || return 0
  if [[ ! -e "$file" ]]; then
    printf '%s\n' "$line" >> "$file"
    return 0
  fi
  local tmp
  tmp=$(mktemp "${file}.cooee.XXXXXX" 2>/dev/null) || {
    # Couldn't stage a rewrite — fall back to a plain append so the value is at
    # least present, rather than silently dropping it.
    printf '%s\n' "$line" >> "$file"
    return 0
  }
  grep -v -- "^${key}=" "$file" > "$tmp" 2>/dev/null || true
  printf '%s\n' "$line" >> "$tmp"
  mv -f "$tmp" "$file"
}

add_env() {  # add_env KEY VALUE — export now and persist for later shells
  local key=$1 val=$2
  export "${key}=${val}"
  printf 'export %s=%q\n' "$key" "$val" >> "$COOEE_PROFILE"
  cooee_env_is_shell_only "$key" && return 0
  printf '%s=%s\n'        "$key" "$val" >> "$COOEE_HARNESS_ENV"
  cooee_forward_to_harness "${key}=${val}"
}

# Variables that must NOT reach a harness env file, because harnesses replay
# those files as *unquoted shell*, one `KEY=value` line at a time.
#
# A value containing whitespace then stops being one assignment. Claude Code
# inlines the file as the preamble of every Bash call, so
#
#   JAVA_TOOL_OPTIONS=-Dhttp.proxyHost=p -Dhttp.proxyPort=8080 -Dhttp.nonProxyHosts=a|b
#
# assigns only the first token, runs `-Dhttp.proxyPort=8080` as a command, and
# then splits the pipe-separated nonProxyHosts list into a pipeline of more
# bogus commands — spraying dozens of "command not found" lines into the result
# of *every* command the agent runs, for the rest of the session. The variable
# is still set correctly in the shell; the damage is pure output pollution, and
# it drowns real output. (`cooee_trust_cas_in_jdk` already worked around one
# instance of this by keeping its own option whitespace-free; this generalises
# the rule instead of re-discovering it per option.)
#
# Skipped keys are still exported for this run and still written to
# $COOEE_PROFILE (`export KEY=%q`, properly quoted), so a shell that sources the
# profile gets them. What replaces the harness path for Gradle — the consumer
# that actually needs these flags — is $GRADLE_USER_HOME/gradle.properties; see
# cooee_gradle_props_jvm_flags.
COOEE_ENV_SHELL_ONLY="${COOEE_ENV_SHELL_ONLY:-JAVA_TOOL_OPTIONS}"

cooee_env_is_shell_only() {  # <key>
  local k
  for k in $COOEE_ENV_SHELL_ONLY; do [[ "$1" == "$k" ]] && return 0; done
  return 1
}

# JAVA_TOOL_OPTIONS as it was when this script started, so the footer can put it
# back before exiting. Claude Code derives its replay file from the *difference*
# this hook makes to the environment, so a variable we leave exactly as we found
# it never enters the preamble at all — which is the only way to keep the
# container's own (equally space-laden) value out of it too.
COOEE_ORIG_JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS-}"
COOEE_ORIG_JAVA_TOOL_OPTIONS_SET=0
[[ -n "${JAVA_TOOL_OPTIONS+x}" ]] && COOEE_ORIG_JAVA_TOOL_OPTIONS_SET=1

# Restore JAVA_TOOL_OPTIONS to its entry value. Called from the footer once all
# provisioning (which legitimately needs the enriched value for its own JVM
# calls) is done.
cooee_restore_java_tool_options() {
  if (( COOEE_ORIG_JAVA_TOOL_OPTIONS_SET )); then
    export JAVA_TOOL_OPTIONS="$COOEE_ORIG_JAVA_TOOL_OPTIONS"
  else
    unset JAVA_TOOL_OPTIONS
  fi
}

# Every JVM flag the cloud fixes added this run, so the java module can also pin
# them through Gradle's own channel (systemProp lines in the user-dir
# gradle.properties). That file is read by the Gradle client and its daemon,
# needs no environment inheritance, and — unlike a harness env file — is not
# parsed as shell, so spaces and pipes in a value are simply fine. Every flag
# must be a -D system property: that is all the channel can carry.
COOEE_JVM_FLAGS=""

# Append <flags> to JAVA_TOOL_OPTIONS (for this run and the persisted profile)
# and record them for the Gradle-properties pin. Single entry point so a new
# cloud fix can't add a flag that reaches one channel but not the other.
cooee_add_jvm_flag() {  # <flag> [<flag> ...]
  local flags="$*"
  [[ -n "$flags" ]] || return 0
  add_env JAVA_TOOL_OPTIONS "${JAVA_TOOL_OPTIONS:+$JAVA_TOOL_OPTIONS }$flags"
  COOEE_JVM_FLAGS="${COOEE_JVM_FLAGS:+$COOEE_JVM_FLAGS }$flags"
}

# Short-circuit replay: re-export the last run's env into THIS session without
# reinstalling anything.
cooee_forward_persisted_env() {
  # shellcheck disable=SC1090
  [[ -f "$COOEE_PROFILE" ]] && . "$COOEE_PROFILE" || true
  if [[ -f "$COOEE_HARNESS_ENV" ]]; then
    local line
    while IFS= read -r line; do
      [[ -n "$line" ]] && cooee_forward_to_harness "$line"
    done < "$COOEE_HARNESS_ENV"
  fi
}

# ---- activation: make the env auto-apply without a manual `source` ----------
# Persisting the env to a file isn't enough on its own — a future shell or agent
# session still has to load it. So, as part of a normal run, we wire that up:
#   * append a guarded line to the common shell rc files (every future shell
#     sources the persisted env), and
#   * install/merge a Claude Code SessionStart hook into the *consuming* project
#     so future web sessions re-run this same bootstrap (idempotent, cheap).
# This is generic plumbing for whatever project pulls in coo.ee/env — never tied
# to one repo. GitHub Actions has its own activation ($GITHUB_ENV/$GITHUB_PATH),
# so we skip it there; COOEE_NO_ACTIVATE=1 opts out everywhere.
COOEE_BASE_URL="${COOEE_BASE_URL:-https://env.coo.ee}"

# Rebuild the canonical request segment (modules + their params) so a hook can
# re-run exactly what was asked for, e.g. "java[17,21],android[34]".
cooee_request_segment() {
  local m seg=() p
  for m in "${MODULES[@]}"; do
    [[ "$m" == base ]] && continue
    p="${_MODULE_PARAMS[$m]:-}"
    if [[ -n "$p" ]]; then seg+=("$m[$p]"); else seg+=("$m"); fi
  done
  local IFS=,; printf '%s' "${seg[*]}"
}

# ---- cumulative requests ---------------------------------------------------
# A box is usually provisioned more than once with *different* requests: the
# environment's setup asked for `java,android`, then a Ruby project asks for
# `ruby,postgres`. Each request used to behave as if it were the whole box — it
# truncated the persisted env (fresh shells lost JAVA_HOME), wrote a stamp naming
# only itself, and added a second SessionStart hook beside the first — after
# which the two hooks invalidated each other's stamp on every session, so
# neither ever took the fast path. So the box's request is cumulative: a new
# request is merged with the previous one (per module, the newer request's
# params win), the merged request is what the stamp and the one SessionStart
# hook carry, and the env the previous modules persisted is kept. COOEE_REPLACE=1
# makes a request replace the previous one instead (to drop modules).
COOEE_REQUEST_FILE="${COOEE_REQUEST_FILE:-$HOME/.config/coo-ee/request}"

# The previous request segment: the one recorded by the last full run, else the
# one an older run baked into the global SessionStart hook. Empty on a fresh box
# or with COOEE_REPLACE=1.
cooee_previous_segment() {
  [[ "${COOEE_REPLACE:-0}" == 1 ]] && return 0
  if [[ -s "$COOEE_REQUEST_FILE" ]]; then
    head -1 "$COOEE_REQUEST_FILE"; return 0
  fi
  local settings; settings="$(cooee_global_claude_dir)/settings.json"
  [[ -f "$settings" ]] || return 0
  local pfx="curl -fsSL ${COOEE_BASE_URL}/" line seg
  while IFS= read -r line || [[ -n "$line" ]]; do   # a last line may lack its newline
    [[ "$line" == *"$pfx"* ]] || continue
    seg=${line#*"$pfx"}; seg=${seg%%[ \\\"?|]*}
    [[ -n "$seg" ]] && { printf '%s' "$seg"; return 0; }
  done < "$settings"
  return 0
}

# Split a segment on its top-level commas: "java[17,21],node" -> java[17,21] / node.
cooee_segment_tokens() {  # cooee_segment_tokens <segment>  (one token per line)
  local seg=$1 tok="" depth=0 i c
  for (( i = 0; i < ${#seg}; i++ )); do
    c=${seg:i:1}
    case "$c" in
      "[") depth=$((depth + 1)); tok+=$c ;;
      "]") depth=$((depth - 1)); tok+=$c ;;
      ",") if (( depth == 0 )); then [[ -n "$tok" ]] && printf '%s\n' "$tok"; tok=""; else tok+=$c; fi ;;
      *)   tok+=$c ;;
    esac
  done
  [[ -n "$tok" ]] && printf '%s\n' "$tok"
  return 0
}

# Union two segments by module name, the newer one's token winning for a module
# both name; sorted by name, `base` dropped (it is always implied).
cooee_merge_segments() {  # cooee_merge_segments <older> <newer>
  declare -A tokens=()
  local tok name
  while IFS= read -r tok; do
    [[ -n "$tok" ]] || continue
    name=${tok%%\[*}; [[ "$name" == base ]] && continue
    tokens[$name]=$tok
  done < <(cooee_segment_tokens "$1"; cooee_segment_tokens "$2")
  local out="" n
  for n in $(printf '%s\n' "${!tokens[@]}" | LC_ALL=C sort); do out+="${out:+,}${tokens[$n]}"; done
  printf '%s' "$out"
}

# The segment the SessionStart hook re-runs: the merged request once main has
# worked it out (COOEE_HOOK_SEGMENT), else this run's own.
cooee_hook_segment() {
  if [[ -n "${COOEE_HOOK_SEGMENT:-}" ]]; then printf '%s' "$COOEE_HOOK_SEGMENT"
  else cooee_request_segment; fi
}

# Append a guarded activation block to the usual shell rc files. Idempotent via
# marker lines; touches ~/.zshrc only when zsh is actually in play.
cooee_install_shell_rc() {
  local begin='# >>> coo.ee/env >>>' end='# <<< coo.ee/env <<<'
  local block="${begin}
[ -f \"${COOEE_PROFILE}\" ] && . \"${COOEE_PROFILE}\"
${end}"
  local -a rcs=("$HOME/.bashrc" "$HOME/.profile")
  [[ -f "$HOME/.zshrc" || "${SHELL:-}" == *zsh || -n "${ZSH_VERSION:-}" ]] && rcs+=("$HOME/.zshrc")
  local rc updated=0
  for rc in "${rcs[@]}"; do
    if [[ -f "$rc" ]] && grep -qF "$begin" "$rc" 2>/dev/null; then
      updated=1; continue   # already activated here
    fi
    printf '\n%s\n' "$block" >> "$rc" && { ok "activation: ${rc/#$HOME/\~} now sources the persisted env."; updated=1; }
  done
  (( updated )) || warn "activation: could not update any shell rc file."
}

# The global Claude config dir — $HOME/.claude — is the *environment's* settings
# home, not a project's. Overridable with CLAUDE_CONFIG_DIR (Claude Code's own
# override) so a non-default config location is still targeted correctly.
cooee_global_claude_dir() {
  printf '%s' "${CLAUDE_CONFIG_DIR:-${HOME%/}/.claude}"
}

# ---- Agent homes ----------------------------------------------------------
# Skills and environment-wide rules only help an agent that reads them, and
# each agent reads its own home:
#
#   Claude Code   skills  ~/.claude/skills    rules  ~/.claude/CLAUDE.md
#   Codex         skills  ~/.agents/skills    rules  $CODEX_HOME/AGENTS.md
#   Gemini CLI /  skills  ~/.agents/skills    rules  ~/.gemini/GEMINI.md
#   Antigravity
#
# OpenCode reads ~/.claude/skills and ~/.claude/CLAUDE.md itself, so it needs
# nothing extra. It also scans ~/.agents/skills, so on a box that has OpenCode
# beside Codex or Gemini it sees each skill twice; COOEE_AGENTS=none avoids that
# at the cost of the other agents' copy. Claude Code is always targeted — it is what the SessionStart hook
# re-provisions. Codex and Gemini count when their CLI is on PATH, their config
# dir exists, or they are the provider this run detected; COOEE_AGENTS (e.g.
# `codex,gemini`, or `none`) replaces that detection.
cooee_agent_present() {  # cooee_agent_present <codex|gemini>
  if [[ -n "${COOEE_AGENTS:-}" ]]; then
    [[ ",${COOEE_AGENTS}," == *",$1,"* ]]; return
  fi
  case "$1" in
    codex)  [[ "$COOEE_PROVIDER" == codex ]] || command -v codex >/dev/null 2>&1 \
              || [[ -d "${CODEX_HOME:-$HOME/.codex}" ]] ;;
    gemini) [[ "$COOEE_PROVIDER" == gemini ]] || command -v gemini >/dev/null 2>&1 \
              || [[ -d "$HOME/.gemini" ]] ;;
    *) return 1 ;;
  esac
}

# Every skills dir to link into, one per line.
cooee_skill_dirs() {
  printf '%s\n' "$HOME/.claude/skills"
  if cooee_agent_present codex || cooee_agent_present gemini; then
    printf '%s\n' "$HOME/.agents/skills"
  fi
}

# Every global rules file to write an environment-wide guide into, one per line.
cooee_agent_rules_files() {
  printf '%s\n' "$(cooee_global_claude_dir)/CLAUDE.md"
  if cooee_agent_present codex; then
    # Codex reads only the first non-empty of AGENTS.override.md, AGENTS.md.
    local codex="${CODEX_HOME:-$HOME/.codex}"
    if [[ -s "$codex/AGENTS.override.md" ]]; then
      printf '%s\n' "$codex/AGENTS.override.md"
    else
      printf '%s\n' "$codex/AGENTS.md"
    fi
  fi
  if cooee_agent_present gemini; then
    local gemini_name
    while IFS= read -r gemini_name; do
      printf '%s\n' "$HOME/.gemini/$gemini_name"
    done < <(cooee_gemini_context_files)
  fi
}

# The global context file(s) to write for Gemini, one per line. Gemini CLI loads
# the names in `context.fileName` (a string or a list; older releases used a
# top-level `contextFileName`), defaulting to GEMINI.md, and the effective value
# comes from the highest-priority settings layer that sets it: a checkout's
# .gemini/settings.json or the system settings outrank ~/.gemini/settings.json.
# A project override cannot be known here (it differs per checkout), so GEMINI.md
# is always written as the fallback, and the system then user settings name a
# second file when they choose another one. With a list, GEMINI.md is kept when
# it is in it, else the first name is taken. A whole-string `$VAR`, `${VAR}` or
# `${VAR:-default}` is expanded the way Gemini expands it; anything that is not
# then a plain file name, or settings we cannot parse (no jq/python3/node, or
# JSON with comments), adds nothing beyond GEMINI.md.
cooee_gemini_context_files() {
  printf 'GEMINI.md\n'
  local settings name=""
  for settings in "${GEMINI_CLI_SYSTEM_SETTINGS_PATH:-/etc/gemini-cli/settings.json}" \
                  "$HOME/.gemini/settings.json"; do
    name=$(cooee_gemini_settings_file_name "$settings")
    [[ -n "$name" ]] && break
  done
  if [[ "$name" =~ ^\$\{?([A-Za-z_][A-Za-z0-9_]*)(:-([^}]*))?\}?$ ]]; then
    local var="${BASH_REMATCH[1]}" def="${BASH_REMATCH[3]}"
    name="${!var:-$def}"
  fi
  case "$name" in
    ""|GEMINI.md|*/*|*'$'*|.|..) : ;;
    *) printf '%s\n' "$name" ;;
  esac
}

# The `context.fileName` one settings file sets, or nothing.
cooee_gemini_settings_file_name() {  # <settings.json>
  local settings="$1"
  [[ -f "$settings" ]] || return 0
  if command -v jq >/dev/null 2>&1; then
    jq -r '(.context.fileName // .contextFileName // empty)
           | if type == "array" then (if index("GEMINI.md") then "GEMINI.md" else .[0] end)
             else . end // empty' "$settings" 2>/dev/null
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
v = (d.get("context") or {}).get("fileName") or d.get("contextFileName")
if isinstance(v, list):
    v = "GEMINI.md" if "GEMINI.md" in v else (v[0] if v else None)
if isinstance(v, str):
    print(v)' "$settings" 2>/dev/null
  elif command -v node >/dev/null 2>&1; then
    node -e '
      const d = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
      let v = (d.context || {}).fileName || d.contextFileName;
      if (Array.isArray(v)) v = v.includes("GEMINI.md") ? "GEMINI.md" : v[0];
      if (typeof v === "string") console.log(v);' "$settings" 2>/dev/null
  fi
  return 0
}

# Symlink one skill directory into every agent's skills dir, so a re-run that
# re-pulls the repo updates them all. A real directory already there belongs to
# another installer (npx skills, the compose-preview installer) and is kept:
# `ln -sfn` would otherwise link *inside* it.
#
# Claude Code is skipped for a skill an enabled Claude plugin already ships
# (yschimke/skills' `compose-skills` bundle, say): a second copy under
# ~/.claude/skills would load every skill twice. A link an earlier run left there
# is removed; anything else is left alone.
cooee_link_skill() {  # cooee_link_skill <skill dir>
  local src="$1" name d; name=$(basename "$src")
  while IFS= read -r d; do
    if [[ "$d" == "$HOME/.claude/skills" ]] && cooee_claude_plugin_provides "$name"; then
      cooee_is_cooee_link "$d/$name" && rm -f "$d/$name"
      log "skill: $name comes from an enabled Claude plugin; not linking it into ~/.claude/skills."
      continue
    fi
    mkdir -p "$d" || { warn "skill: couldn't create $d"; continue; }
    if [[ -d "$d/$name" && ! -L "$d/$name" ]]; then
      warn "skill: kept ${d/#$HOME/\~}/$name, installed by something else."
      continue
    fi
    ln -sfn "$src" "$d/$name"
  done < <(cooee_skill_dirs)
}

# Every skill directory in a cloned repo, one per skill name. A skills repo can
# carry the same skill twice — yschimke/skills keeps `skills/<name>` and a
# generated copy under `plugins/<bundle>/skills/<name>` for its marketplace —
# so prefer a path outside a `plugins/` dir and drop later duplicates. With a
# <name>, print only that skill.
cooee_find_skills() {  # cooee_find_skills <repo dir> [name]
  local dir="$1" only="${2:-}"
  find "$dir" -name SKILL.md -not -path '*/.git/*' 2>/dev/null \
    | awk '{ print (index($0, "/plugins/") ? 1 : 0) "\t" $0 }' | sort \
    | while IFS=$'\t' read -r _ md; do
        local d; d=$(dirname "$md")
        printf '%s\t%s\n' "$(basename "$d")" "$d"
      done \
    | awk -F'\t' -v only="$only" '(only == "" || $1 == only) && !seen[$1]++ { print $2 }'
}

# True when <name> is linked (or otherwise installed) in every agent's skills dir.
# For Claude Code, an enabled plugin that ships the skill counts, unless a
# coo.ee link to the same skill is still there: then the box is not provisioned
# (the plugin was enabled after the link was made), so the next run takes the
# full path and cooee_link_skill removes the duplicate.
cooee_skill_linked() {  # cooee_skill_linked <name>
  local d
  while IFS= read -r d; do
    if [[ "$d" == "$HOME/.claude/skills" ]] && cooee_claude_plugin_provides "$1"; then
      cooee_is_cooee_link "$d/$1" && return 1
      continue
    fi
    [[ -f "$d/$1/SKILL.md" ]] || return 1
  done < <(cooee_skill_dirs)
}

# True when <path> is a symlink this script made (into its own skill-repo cache).
cooee_is_cooee_link() {  # cooee_is_cooee_link <path>
  [[ -L "$1" && "$(readlink "$1")" == "$HOME/.cache/coo-ee/"* ]]
}

# The Claude Code plugins enabled in the global settings (`enabledPlugins`),
# one `<plugin>@<marketplace>` key per line.
cooee_claude_enabled_plugins() {
  local settings; settings="$(cooee_global_claude_dir)/settings.json"
  [[ -f "$settings" ]] || return 0
  if command -v jq >/dev/null 2>&1; then
    jq -r '(.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key' \
      "$settings" 2>/dev/null
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, sys
for k, v in (json.load(open(sys.argv[1])).get("enabledPlugins") or {}).items():
    if v is True:
        print(k)' "$settings" 2>/dev/null
  elif command -v node >/dev/null 2>&1; then
    node -e '
      const p = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).enabledPlugins || {};
      for (const [k, v] of Object.entries(p)) if (v === true) console.log(k);' \
      "$settings" 2>/dev/null
  fi
  return 0
}

# True when an enabled Claude plugin ships skill <name>. A plugin's skills are
# read from Claude Code's plugin cache for that plugin's own marketplace
# (plugins/cache/<marketplace>/<plugin>/<version>/skills/). Until the first
# session has filled that cache, the `plugins/<plugin>/skills/` bundles of the
# skill repos this script cloned stand in (yschimke/skills generates its
# marketplace bundles there); once the cache exists, only the cache counts.
cooee_claude_plugin_provides() {  # cooee_claude_plugin_provides <name>
  local name="$1" key plugin market cache f
  while IFS= read -r key; do
    [[ "$key" == *@* ]] || continue
    plugin="${key%@*}" market="${key##*@}"
    [[ -n "$plugin" && -n "$market" && "$plugin$market" != */* ]] || continue
    cache="$(cooee_global_claude_dir)/plugins/cache/$market/$plugin"
    if [[ -d "$cache" ]]; then
      for f in "$cache"/*/skills/"$name"/SKILL.md; do
        [[ -f "$f" ]] && return 0
      done
    else
      for f in "$HOME"/.cache/coo-ee/skills/*/plugins/"$plugin"/skills/"$name"/SKILL.md; do
        [[ -f "$f" ]] && return 0
      done
    fi
  done < <(cooee_claude_enabled_plugins)
  return 1
}

# Install/merge the SessionStart hook AND the toolchain's permission allowlist
# into the user's GLOBAL Claude config ($HOME/.claude/settings.json) — the
# environment, never a project checkout.
#
# A cloud session checks out one or more repos side by side, each with its own
# *git-tracked* .claude/settings.json. Writing the hook + permissions into those
# dirties committed files: every provisioned repo shows spurious changes in
# `git status` and the agent is nagged to commit environment plumbing that
# doesn't belong in the repo. The global config, by contrast, is part of the
# environment (the container's home) and applies to every session regardless of
# which repo it opens — so a single merge here provisions the toolchain
# everywhere without touching a single working tree. It merges intelligently:
# existing keys and permission rules are preserved and unioned, never clobbered.
cooee_install_session_hook() {
  cooee_install_session_hook_one "$(cooee_global_claude_dir)"
}

# Install/merge the hook + permissions into <claude_dir>/settings.json (the arg
# is a .claude config dir, e.g. ~/.claude). Uses jq/python3/node to merge an
# existing file; writes a fresh one otherwise; warns (with the snippet) if a
# file exists but no JSON tool is available.
cooee_install_session_hook_one() {
  local claude_dir="$1"
  local seg cmd settings="$claude_dir/settings.json" perms_json
  seg="$(cooee_hook_segment)"
  perms_json="$(cooee_perms_json)"
  # Degrade gracefully: if a future session can't reach the service (offline, or
  # env.coo.ee not on that environment's allowlist), the hook logs and continues
  # rather than failing session startup. The trailing `|| echo` guarantees a 0
  # exit even under `set -o pipefail`, where `curl -f` failing would otherwise
  # propagate through the pipe and abort the session.
  cmd="curl -fsSL ${COOEE_BASE_URL}/${seg} | bash || echo 'coo.ee/env: setup skipped (offline or host not allowlisted)' >&2"

  # Nothing to do if the hook is already wired and every permission rule we'd
  # add is already listed. Checking the raw rule strings keeps this cheap and
  # tool-free (the merge itself dedupes, so a false "missing" only re-merges).
  # A box has exactly one coo.ee hook — the cumulative request — so the hook is
  # only "already wired" when it is the only one; an older request's hook beside
  # it is replaced below.
  local pfx="curl -fsSL ${COOEE_BASE_URL}/"
  if [[ -f "$settings" ]] && grep -qF "$cmd" "$settings" 2>/dev/null \
     && [[ "$(grep -oF "$pfx" "$settings" 2>/dev/null | wc -l)" -eq 1 ]]; then
    local rule missing=0
    while IFS= read -r rule; do
      [[ -z "$rule" ]] && continue
      grep -qF "$rule" "$settings" 2>/dev/null || { missing=1; break; }
    done < <(cooee_collect_perms)
    if (( ! missing )); then
      ok "activation: SessionStart hook + permissions already present in ${settings/#$HOME/\~}."
      return 0
    fi
  fi
  mkdir -p "$claude_dir"

  if [[ ! -f "$settings" ]]; then
    local perms_block=""
    [[ "$perms_json" != "[]" ]] && perms_block=",
  \"permissions\": { \"allow\": ${perms_json} }"
    cat > "$settings" <<JSON
{
  "hooks": {
    "SessionStart": [
      { "hooks": [ { "type": "command", "command": "${cmd}" } ] }
    ]
  }${perms_block}
}
JSON
    ok "activation: wrote SessionStart hook + permissions to ${settings/#$HOME/\~}."
    return 0
  fi

  # Merge into the existing settings without clobbering other keys: drop any
  # coo.ee hook (an earlier, narrower request's) in favour of this one, leave
  # every other SessionStart hook alone, and union the permission rules (dedup).
  local add_hook=1
  local tmp; tmp="$(mktemp)"
  if command -v jq >/dev/null 2>&1; then
    if jq --arg c "$cmd" --arg pfx "$pfx" --argjson add_hook "$add_hook" --argjson perms "$perms_json" '
        (if $add_hook == 1 then
           .hooks //= {} | .hooks.SessionStart //= []
           | .hooks.SessionStart |= map(select([.hooks[]?.command // "" | startswith($pfx)] | any | not))
           | .hooks.SessionStart += [ { hooks: [ { type: "command", command: $c } ] } ]
         else . end)
        | (if ($perms | length) > 0 then
             .permissions //= {} | .permissions.allow //= []
             | .permissions.allow = (.permissions.allow + $perms | unique)
           else . end)' \
        "$settings" > "$tmp" 2>/dev/null && mv "$tmp" "$settings"; then
      ok "activation: merged SessionStart hook + permissions into ${settings/#$HOME/\~} (jq)."; return 0
    fi
  elif command -v python3 >/dev/null 2>&1; then
    if python3 - "$settings" "$cmd" "$add_hook" "$perms_json" "$pfx" <<'PY' 2>/dev/null
import json, sys
path, cmd, add_hook, perms, pfx = sys.argv[1], sys.argv[2], sys.argv[3], json.loads(sys.argv[4]), sys.argv[5]
with open(path) as f: data = json.load(f)
if add_hook == "1":
    hooks = data.setdefault("hooks", {}).setdefault("SessionStart", [])
    hooks[:] = [e for e in hooks
                if not any(str(h.get("command", "")).startswith(pfx) for h in e.get("hooks", []))]
    hooks.append({"hooks": [{"type": "command", "command": cmd}]})
if perms:
    allow = data.setdefault("permissions", {}).setdefault("allow", [])
    data["permissions"]["allow"] = sorted(set(allow) | set(perms))
with open(path, "w") as f:
    json.dump(data, f, indent=2); f.write("\n")
PY
    then ok "activation: merged SessionStart hook + permissions into ${settings/#$HOME/\~} (python3)."; return 0; fi
  elif command -v node >/dev/null 2>&1; then
    if node -e '
        const fs = require("fs"), [p, c, addHook, permsRaw, pfx] = process.argv.slice(1);
        const d = JSON.parse(fs.readFileSync(p, "utf8")), perms = JSON.parse(permsRaw);
        if (addHook === "1") {
          (d.hooks ||= {}).SessionStart ||= [];
          d.hooks.SessionStart = d.hooks.SessionStart.filter((e) =>
            !(e.hooks || []).some((h) => String(h.command || "").startsWith(pfx)));
          d.hooks.SessionStart.push({ hooks: [{ type: "command", command: c }] });
        }
        if (perms.length) {
          (d.permissions ||= {}).allow ||= [];
          d.permissions.allow = [...new Set([...d.permissions.allow, ...perms])].sort();
        }
        fs.writeFileSync(p, JSON.stringify(d, null, 2) + "\n");
      ' "$settings" "$cmd" "$add_hook" "$perms_json" "$pfx" 2>/dev/null; then
      ok "activation: merged SessionStart hook + permissions into ${settings/#$HOME/\~} (node)."; return 0; fi
  fi
  rm -f "$tmp"
  warn "activation: ${settings/#$HOME/\~} exists but no jq/python3/node to merge it safely."
  warn "activation: add this SessionStart hook command manually: ${cmd}"
}

# Run both activation steps unless opted out / on GitHub Actions.
cooee_install_activation() {
  [[ "${COOEE_NO_ACTIVATE:-0}" == 1 ]] && { log "activation: skipped (COOEE_NO_ACTIVATE=1)."; return 0; }
  [[ "$COOEE_GHA" == 1 ]] && { log "activation: GitHub Actions uses \$GITHUB_ENV/\$GITHUB_PATH; skipping shell-rc/hook install."; return 0; }
  cooee_install_shell_rc
  cooee_install_session_hook
}

# ---- privilege helper -----------------------------------------------------
# Run a command as root: directly when already root, via sudo when available,
# otherwise return 127 so the caller can degrade gracefully (warn, not die).
cooee_sudo() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then "$@"
  elif command -v sudo >/dev/null 2>&1; then sudo "$@"
  else return 127; fi
}

# ---- provisioning backend (resolved at render time) -----------------------
# The renderer splices in exactly one backend driver fragment right after this
# header — _backend-nix.sh by default, _backend-devenv.sh for a `?devenv`
# request. Each defines nix_ensure (install a nixpkgs package) plus the
# cooee_backend_* hooks the modules and base call, so there is never a runtime
# `if devenv` branch in the rendered script: only the selected backend's code
# is present. See modules/_backend-*.sh.

# ---- cloud-specific fixes -------------------------------------------------
# Sandboxes (Claude Code, etc.) route HTTPS through a TLS-terminating proxy
# whose CA is trusted in the *system* store. A Nix-provided JDK ships its own
# read-only cacerts and ignores the system store, so Java/Gradle downloads die
# with "PKIX path building failed" right after the JDK lands. Fix: make a
# writable copy of the JDK truststore, import any extra/local CAs, and point
# Java at the copy. No-op on a laptop with no extra CAs.
cooee_extra_ca_files() {
  local f
  for f in /usr/local/share/ca-certificates/*.crt \
           /etc/pki/ca-trust/source/anchors/*.crt \
           "${NODE_EXTRA_CA_CERTS:-}" "${COOEE_EXTRA_CA:-}"; do
    [[ -n "$f" && -f "$f" ]] && printf '%s\n' "$f"
  done
}

cooee_trust_cas_in_jdk() {  # cooee_trust_cas_in_jdk <java_home>
  local java_home=$1
  command -v keytool >/dev/null 2>&1 || { warn "keytool missing; skipping JDK TLS fix."; return 0; }
  local src="$java_home/lib/security/cacerts"
  [[ -f "$src" ]] || { warn "no cacerts under $java_home; skipping JDK TLS fix."; return 0; }

  local -a extra
  mapfile -t extra < <(cooee_extra_ca_files | sort -u)
  if (( ${#extra[@]} == 0 )); then
    log "No extra/proxy CAs detected; JDK default truststore is fine."
    return 0
  fi

  local store="$HOME/.config/coo-ee/cacerts"
  install -m 0644 "$src" "$store"          # writable copy (Nix store path is read-only)
  local n=0 crt
  for crt in "${extra[@]}"; do
    n=$((n+1))
    if keytool -importcert -noprompt -trustcacerts \
         -keystore "$store" -storepass changeit \
         -alias "cooee-extra-$n" -file "$crt" >/dev/null 2>&1; then
      ok "trusted extra CA: $crt"
    else
      warn "could not import CA: $crt"
    fi
  done

  # Append, don't clobber, any JAVA_TOOL_OPTIONS already in the environment.
  # Deliberately a single, space-free option: we point only at the truststore
  # and omit -Djavax.net.ssl.trustStorePassword. The password is needed solely
  # to verify the keystore's integrity hash, not to read its certificates, so a
  # CA truststore loads and is trusted fine without it. Keeping the value to one
  # whitespace-free token means the persisted env line (and any naive consumer
  # that word-splits it) can't break it into a bogus second command — the source
  # of the stray "...trustStorePassword=changeit: command not found" noise.
  cooee_add_jvm_flag "-Djavax.net.ssl.trustStore=$store"
  ok "JDK now trusts ${#extra[@]} extra CA(s) (JAVA_TOOL_OPTIONS + gradle.properties)."
}

# Cloud fix, the browser half of the one above: Chromium on Linux (Playwright's,
# the image's /opt/pw-browsers, a Nix one) ignores SSL_CERT_FILE,
# NODE_EXTRA_CA_CERTS and the system store alike and trusts only its built-in
# roots plus the user NSS database at ~/.pki/nssdb. Nothing else puts the proxy
# CA there (the directory does not even exist until Chromium's first launch), so
# every HTTPS navigation through the sandbox proxy dies with
# net::ERR_CERT_AUTHORITY_INVALID while curl to the same URL works. Fix: import
# each extra CA into that database. A CA file may be a bundle (NODE_EXTRA_CA_CERTS
# in Claude Code is the whole 100+-cert system bundle) and certutil reads only the
# first certificate of a file, so split bundles and import every certificate.
# certutil comes from nixpkgs#nss.tools when it is not on PATH, built without a
# profile entry since only this function needs it. No-op with no extra CAs; opt
# out with COOEE_NO_NSS_CA=1.
cooee_trust_cas_in_nss() {
  [[ "${COOEE_NO_NSS_CA:-0}" == 1 ]] && { log "COOEE_NO_NSS_CA=1: leaving the browser NSS store alone."; return 0; }
  local -a extra
  mapfile -t extra < <(cooee_extra_ca_files | sort -u)
  (( ${#extra[@]} == 0 )) && return 0

  local certutil
  if ! certutil=$(command -v certutil 2>/dev/null); then
    local nss
    if command -v nix >/dev/null 2>&1 \
        && nss=$(nix build --print-out-paths --no-link "$(cooee_nixpkgs_ref)#nss.tools" --accept-flake-config 2>/dev/null) \
        && [[ -x "${nss%%$'\n'*}/bin/certutil" ]]; then
      certutil="${nss%%$'\n'*}/bin/certutil"
    else
      warn "certutil unavailable (no nixpkgs#nss.tools); Chromium will not trust the proxy CA."
      return 0
    fi
  fi

  local db="$HOME/.pki/nssdb"
  mkdir -p "$db" && chmod 700 "$HOME/.pki" "$db" \
    || { warn "could not create $db; skipping browser CA fix."; return 0; }
  if [[ ! -f "$db/cert9.db" ]]; then
    "$certutil" -d "sql:$db" -N --empty-password >/dev/null 2>&1 \
      || { warn "could not create the NSS database at $db; skipping browser CA fix."; return 0; }
  fi

  local split; split=$(mktemp -d "${TMPDIR:-/tmp}/cooee-nss.XXXXXX") || return 0
  local crt i=0
  for crt in "${extra[@]}"; do
    i=$((i+1))
    awk -v pre="$split/$i-" '
      /-----BEGIN CERTIFICATE-----/ { n++; f = pre n ".pem"; inside = 1 }
      inside { print > f }
      /-----END CERTIFICATE-----/ && inside { inside = 0; close(f) }' "$crt"
  done
  # Named by a hash of the base64 body, so a certificate that appears in two of
  # the inputs (a local anchor that is also in the bundle) is imported once, and
  # a re-run finds it already listed.
  local known; known=$("$certutil" -d "sql:$db" -L 2>/dev/null)
  local -A seen=()
  local f h nick n=0 total=0
  for f in "$split"/*.pem; do
    [[ -f "$f" ]] || continue
    h=$(sed '/-----/d' "$f" | tr -d '[:space:]' | sha256sum | cut -c1-16)
    [[ -n "${seen[$h]:-}" ]] && continue
    seen[$h]=1
    total=$((total+1))
    nick="cooee-$h"
    grep -qF "$nick " <<<"$known" && continue
    if "$certutil" -d "sql:$db" -A -t "C,," -n "$nick" -i "$f" >/dev/null 2>&1; then
      n=$((n+1))
    else
      warn "could not import CA $nick into $db"
    fi
  done
  rm -rf "$split"
  ok "browser NSS store ($db) trusts the extra CA(s): $n new, $total total."
}

# Cloud fix: the JVM ignores the http(s)_proxy env vars that curl honors, so in
# a sandbox where ALL egress is forced through a proxy (Claude Code on the web),
# the Gradle wrapper + daemon die with "UnknownHostException: services.gradle.org"
# even when the host is allowlisted. Translate the proxy env into JVM system
# properties (via JAVA_TOOL_OPTIONS, which every JVM — wrapper, daemon, plain
# java — reads) so Gradle routes through the proxy. No-op when no proxy is set
# (the laptop case), so it's always safe to call.
cooee_jvm_proxy_opts() {
  local opts
  opts="$(cooee_jvm_proxy_flags)" || { warn "could not parse a proxy host from the http(s) proxy in the environment; skipping JVM proxy flags."; return 0; }
  [[ -n "$opts" ]] || { log "No http(s) proxy in the environment; JVM proxy flags not needed."; return 0; }
  cooee_add_jvm_flag "$opts"
  ok "JVM routed through the sandbox proxy (Gradle wrapper/daemon will reach the network)."
}

# The JVM proxy flags for the http(s) proxy in the environment, printed, with no
# side effects: empty with no proxy, a failure when its host can't be parsed.
# Also what the fast path pins in gradle.properties, so a proxy port that moved
# between sessions is picked up.
cooee_jvm_proxy_flags() {
  local proxy="${HTTPS_PROXY:-${https_proxy:-${HTTP_PROXY:-${http_proxy:-}}}}"
  [[ -n "$proxy" ]] || return 0

  # Parse host:port out of a proxy URL: strip scheme, any user:pass@, any path.
  local hp="${proxy#*://}"; hp="${hp##*@}"; hp="${hp%%/*}"
  local host="${hp%%:*}" port=""
  [[ "$hp" == *:* ]] && port="${hp##*:}"
  [[ -n "$host" ]] || return 1

  # Never proxy loopback; carry NO_PROXY through (comma list -> Java's pipe list,
  # leading-dot suffixes -> *. wildcards).
  local nph="localhost|127.0.0.1|[::1]" entry
  local raw="${NO_PROXY:-${no_proxy:-}}"
  if [[ -n "$raw" ]]; then
    local -a parts; IFS=',' read -ra parts <<< "$raw"
    for entry in "${parts[@]}"; do
      entry="${entry//[[:space:]]/}"; [[ -z "$entry" ]] && continue
      [[ "$entry" == .* ]] && entry="*$entry"
      nph="$nph|$entry"
    done
  fi

  local opts="-Dhttp.proxyHost=$host -Dhttps.proxyHost=$host"
  [[ -n "$port" ]] && opts="$opts -Dhttp.proxyPort=$port -Dhttps.proxyPort=$port"
  printf '%s\n' "$opts -Dhttp.nonProxyHosts=$nph"
}

# Cloud fix: force a UTF-8 locale + JVM file encoding so the JVM and Gradle can
# read/write non-ASCII text. Many sandbox base images boot with a C/POSIX
# (ASCII) locale, which makes the JVM derive sun.jnu.encoding=ANSI_X3.4-1968.
# That's the encoding the JVM uses for *file names*, so the moment Gradle writes
# a report path containing a non-ASCII char (the —/·/× in test/report names) the
# build dies with "Malformed input or input contains unmappable characters" —
# a pure locale artifact, unrelated to the build itself. The two levers:
#   * LANG/LC_ALL -> a UTF-8 locale. This is what actually fixes sun.jnu.encoding
#     (it's read from the native locale at JVM startup; a -Dsun.jnu.encoding flag
#     is NOT honored by HotSpot, so the env var is the only lever that works).
#     C.UTF-8 is chosen because it's always available on glibc without generating
#     a locale, so it's safe in a bare sandbox.
#   * -Dfile.encoding=UTF-8 -> pins the JVM's default charset for stream/reader
#     content too. JDK 18+ already defaults this to UTF-8 (JEP 400), but JDK 17
#     (the Android/AGP toolchain) still follows the locale, so set it explicitly.
# Both are inherited by every JVM that reads JAVA_TOOL_OPTIONS / the process
# locale — the Gradle client, its daemon, and any forked test/worker JVM. A
# deliberate UTF-8 locale already in the environment is left untouched.
cooee_jvm_utf8_opts() {
  case "${LC_ALL:-${LANG:-}}" in
    *[Uu][Tt][Ff]-8 | *[Uu][Tt][Ff]8)
      log "UTF-8 locale already set (${LC_ALL:-$LANG}); leaving LANG/LC_ALL as-is." ;;
    *)
      add_env LANG   C.UTF-8
      add_env LC_ALL C.UTF-8
      ok "Locale set to C.UTF-8 (JVM sun.jnu.encoding + tool I/O now UTF-8)." ;;
  esac

  cooee_add_jvm_flag "-Dfile.encoding=UTF-8"
  ok "JVM file.encoding pinned to UTF-8 (Gradle client/daemon/workers)."
}

# ---- build dependency prefetch --------------------------------------------
# Once a language toolchain is ready, optionally warm its build cache by
# resolving the project's dependencies now — while the build/registry hosts are
# still reachable — so a later build (under possibly tighter egress, or none)
# can run from cache. Best-effort: a failure here warns but never fails
# provisioning. The work itself lives in each language module (cooee_prefetch_*),
# which calls these shared helpers; opt out everywhere with COOEE_NO_DEPS=1.

# The consuming project's root: the harness-provided project dir when set,
# otherwise the current directory (where the bootstrap was invoked).
cooee_project_dir() {
  if [[ -n "${CLAUDE_PROJECT_DIR:-}" ]]; then printf '%s' "$CLAUDE_PROJECT_DIR"
  else printf '%s' "$PWD"; fi
}

# The workspace root that holds the side-by-side project checkouts — the parent
# of the project dir. Overridable with COOEE_CHECKOUTS_DIR. Never roots a scan at
# a broad system directory: if the parent is one of those, fall back to the
# project dir itself so a single-repo layout still resolves to something sane.
# Used by the multi-checkout Gradle wrapper seeding (java.sh), which reads each
# checkout's gradle-wrapper.properties to warm the wrapper cache in ~/.gradle
# (it never writes into the checkouts themselves).
cooee_workspace_root() {
  local root="${COOEE_CHECKOUTS_DIR:-}"
  if [[ -z "$root" ]]; then
    local dir; dir="$(cooee_project_dir)"
    root="$(dirname "$dir")"
    case "$root" in ""|.|/|/home|/Users|/root|/usr|/var|/opt|/tmp) root="$dir" ;; esac
  fi
  printf '%s' "$root"
}

# False when dependency prefetch is opted out (COOEE_NO_DEPS=1). A module's
# prefetch step calls this first and skips quietly when it returns non-zero.
cooee_deps_enabled() { [[ "${COOEE_NO_DEPS:-0}" != 1 ]]; }

# ---- module + host registry ----------------------------------------------
# Modules register themselves (so _footer runs them in order) and declare the
# hosts they need, each with a human reason used in the remediation banner.
MODULES=()
declare -A _HOST_REASON=()   # required to INSTALL — probed, hard-fail if blocked
declare -A _WANT_REASON=()   # recommended for BUILDS — advisory only (may be wildcards)
declare -A _MODULE_PARAMS=() # request params per module (comma-joined), injected by the renderer
register_module() { MODULES+=("$1"); }
# True when <module> is part of this run's requested set (every fragment calls
# register_module at source time, before the footer runs the modules, so this is
# reliable inside a module_* function). Lets a module vary its defaults by what
# else is being installed — e.g. java defaulting differently when android is in.
cooee_module_requested() {  # cooee_module_requested <module>
  local m
  for m in "${MODULES[@]}"; do [[ "$m" == "$1" ]] && return 0; done
  return 1
}
need_host()       { _HOST_REASON["$1"]="$2"; }   # need_host <host> <reason>
want_host()       { _WANT_REASON["$1"]="$2"; }   # want_host <host|*.host> <reason>
set_params()      { _MODULE_PARAMS["$1"]="$2"; } # set_params <module> <comma-joined params>

# ---- provisioning state + cloud built-in awareness ------------------------
# Each module declares the command that proves its tool is ALREADY present (on
# a warm box, or shipped by the cloud provider's base image), and — when a
# provider exposes a first-class version selector — which env var to point the
# user at so they prefer the built-in over a redundant Nix install.
declare -A _PROVIDES_CMD=()     # module -> command that resolves when present
declare -A _BUILTIN_ENVVAR=()   # module -> provider env var that selects it
provides_tool() {               # provides_tool <module> <command> [provider_env_var]
  _PROVIDES_CMD["$1"]="$2"
  [[ -n "${3:-}" ]] && _BUILTIN_ENVVAR["$1"]="$3"
  return 0
}
module_present() {              # module_present <module> -> 0 if its tool is on PATH
  # A module may define cooee_present_<module> for a richer check than "is the
  # command on PATH" — e.g. android adopts an SDK an image shipped on disk but
  # never exported, where `command -v adb` fails yet the SDK is right there.
  if declare -F "cooee_present_$1" >/dev/null 2>&1; then
    "cooee_present_$1"; return
  fi
  local cmd=${_PROVIDES_CMD["$1"]:-}
  [[ -n "$cmd" ]] && command -v "$cmd" >/dev/null 2>&1
}

# ---- Claude Code permission hints -----------------------------------------
# Each module declares the tool-invocation permissions a Claude Code session
# will want pre-approved so the agent isn't prompted for the toolchain the
# environment just installed (e.g. `Bash(gradle:*)` for java). These are folded
# into the project's .claude/settings.json alongside the SessionStart hook (see
# cooee_install_session_hook). The strings are Claude Code permission rules:
# https://docs.claude.com/en/docs/claude-code/settings#permissions
declare -A _PROVIDES_PERMS=()   # module -> newline-separated permission rules
provides_perms() {              # provides_perms <module> <rule> [rule...]
  local m="$1"; shift
  local existing="${_PROVIDES_PERMS["$m"]:-}" rule
  for rule in "$@"; do
    existing+="${existing:+$'\n'}$rule"
  done
  _PROVIDES_PERMS["$m"]="$existing"
  return 0
}

# nixpkgs attribute -> the command name it actually puts on PATH, for the cases
# where they differ. Used to turn a `tools[...]` request into permission rules
# for the binaries it installs. Anything not listed is assumed to match its
# nixpkgs leaf name (jq -> jq, fd -> fd, gh -> gh, nodePackages.prettier ->
# prettier). Keep this to the well-known mismatches — a wrong guess just means
# one extra permission prompt, never a broken rule.
declare -A _TOOL_CMD_ALIAS=(
  [ripgrep]=rg
  [fd-find]=fd
  [the_silver_searcher]=ag
  [neovim]=nvim
)

# Emit the permission rules for the requested modules, one per line, deduped and
# sorted. Static per-module rules come from _PROVIDES_PERMS; the `tools` module
# additionally contributes a rule per binary it was asked to install.
cooee_collect_perms() {
  local m
  {
    for m in "${MODULES[@]}"; do
      [[ -n "${_PROVIDES_PERMS[$m]:-}" ]] && printf '%s\n' "${_PROVIDES_PERMS[$m]}"
      if [[ "$m" == tools && -n "${_MODULE_PARAMS[tools]:-}" ]]; then
        local -a want; local t leaf cmd
        IFS=',' read -r -a want <<< "${_MODULE_PARAMS[tools]}"
        for t in "${want[@]}"; do
          [[ "$t" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || continue
          leaf="${t##*.}"
          cmd="${_TOOL_CMD_ALIAS[$t]:-${_TOOL_CMD_ALIAS[$leaf]:-$leaf}}"
          printf 'Bash(%s:*)\n' "$cmd"
        done
      fi
    done
    # Union in the allowlists from the side-by-side project checkouts, so a
    # repo's own pre-approvals apply globally regardless of which one is opened.
    cooee_collect_checkout_perms
  } | LC_ALL=C sort -u   # empty input -> sort exits 0 (safe under pipefail)
}

# Extract the `.permissions.allow[]` strings from a Claude Code settings.json,
# one rule per line. Tries whatever JSON tool is on PATH (jq, then python3, then
# node — the same set the settings merge relies on) and prints nothing (exit 0)
# when the file is missing/unreadable/malformed or no tool is available, so an
# unparseable checkout simply contributes no rules rather than failing the run.
cooee_settings_allow() {   # cooee_settings_allow <settings.json>
  local f="$1"
  [[ -f "$f" ]] || return 0
  if command -v jq >/dev/null 2>&1; then
    jq -r '(.permissions.allow // [])[]' "$f" 2>/dev/null
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "$f" <<'PY' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1]) as fh: data = json.load(fh)
except Exception:
    sys.exit(0)
for rule in (data.get("permissions") or {}).get("allow") or []:
    print(rule)
PY
  elif command -v node >/dev/null 2>&1; then
    node -e 'try{const d=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));for(const r of ((d.permissions||{}).allow||[]))console.log(r)}catch(e){}' "$f" 2>/dev/null
  fi
  return 0
}

# Permission rules contributed by the side-by-side project checkouts. A cloud
# session checks out one or more repos under the workspace root, each carrying
# its own git-tracked .claude/settings.json. Claude Code only auto-loads the
# settings of the session's *own* project dir, so a repo opened as a sibling (or
# a subdirectory of the workspace root) never gets its allowlist applied. Folding
# every checkout's `permissions.allow` into the GLOBAL config makes those
# pre-approvals hold no matter which repo the session opens — and does it without
# writing into (and dirtying) any tracked working tree. Scans both the workspace
# root's immediate children and the project dir itself (the single-repo layout,
# where the root *is* the checkout). Opt out with COOEE_NO_CHECKOUT_PERMS=1.
cooee_collect_checkout_perms() {
  [[ "${COOEE_NO_CHECKOUT_PERMS:-0}" == 1 ]] && return 0
  local root proj d
  root="$(cooee_workspace_root)"
  proj="$(cooee_project_dir)"
  {
    [[ -d "$root" ]] && for d in "$root"/*/; do
      cooee_settings_allow "${d}.claude/settings.json"
    done
    # The project dir itself, in case it isn't a child of the scanned root
    # (COOEE_CHECKOUTS_DIR points elsewhere, or root fell back to proj).
    cooee_settings_allow "${proj%/}/.claude/settings.json"
  } 2>/dev/null
  return 0
}

# Render the collected permission rules as a compact JSON array string, e.g.
# ["Bash(gradle:*)","Bash(node:*)"]. Empty rule set renders as [].
cooee_perms_json() {
  local first=1 rule out='['
  while IFS= read -r rule; do
    [[ -z "$rule" ]] && continue
    out+="$( ((first)) || printf ',' )\"${rule//\"/\\\"}\""
    first=0
  done < <(cooee_collect_perms)
  printf '%s]' "$out"
}

# Stamp of the last successfully provisioned module set, used to short-circuit.
COOEE_STAMP="${COOEE_STAMP:-$HOME/.config/coo-ee/provisioned}"

# Detect the hosting agent so we can prefer its built-in toolchains. Codex ships
# a base image whose languages are version-selected via CODEX_ENV_*_VERSION;
# Claude Code / Gemini expose themselves through their own env markers.
COOEE_PROVIDER=unknown
COOEE_PROVIDER_LABEL="this environment"
cooee_detect_provider() {
  if compgen -v 2>/dev/null | grep -q '^CODEX_'; then
    COOEE_PROVIDER=codex;  COOEE_PROVIDER_LABEL="the Codex base image"
  elif [[ -n "${CLAUDECODE:-}" || -n "${CLAUDE_CODE_ENTRYPOINT:-}" || -n "${CLAUDE_ENV_FILE:-}" ]]; then
    COOEE_PROVIDER=claude; COOEE_PROVIDER_LABEL="the Claude Code environment"
  elif [[ -n "${GEMINI_CLI:-}" || -n "${GOOGLE_CLOUD_AGENT:-}" || -n "${ANTIGRAVITY:-}" || -n "${ANTIGRAVITY_APP_DATA_DIR:-}" || -n "${ANTIGRAVITY_CONVERSATION_ID:-}" ]]; then
    COOEE_PROVIDER=gemini; COOEE_PROVIDER_LABEL="the Gemini / Antigravity sandbox"
  fi
}

# ---- nixpkgs --------------------------------------------------------------

# The nixpkgs flake ref every module builds against.
#
# By default this is the registry's `nixpkgs`, which is a *rolling* ref — on a
# Determinate install it resolves to nixpkgs-weekly or nixpkgs-unstable. That is
# usually what you want, and occasionally the whole problem: when it lands on a
# revision the binary cache has not finished building, nothing substitutes and
# Nix compiles the closure from source. The visible symptom is bewildering —
# `bash-5.3p15.drv` failing to build during an *Android SDK* provision — and it
# has nothing to do with the SDK, dl.google.com, or the requested build-tools.
#
# COOEE_NIXPKGS_REF pins a way out without waiting for a code change, e.g.
#   COOEE_NIXPKGS_REF=github:NixOS/nixpkgs/nixos-25.05
cooee_nixpkgs_ref() { printf '%s' "${COOEE_NIXPKGS_REF:-nixpkgs}"; }

# Log which revision that ref actually resolved to, once per run.
#
# This is the first fact anyone needs when a Nix build fails and the last one
# they can get after the fact: a rolling ref means two sessions an hour apart
# build different package sets, and nothing in a failure log says which.
cooee_nixpkgs_note_revision() {
  [[ -n "${_COOEE_NIXPKGS_NOTED:-}" ]] && return 0
  _COOEE_NIXPKGS_NOTED=1
  local ref rev
  ref="$(cooee_nixpkgs_ref)"
  # `|| true` because this is diagnostics: under `set -euo pipefail` a failing
  # command substitution takes the whole provisioning run with it, and "we could
  # not name the revision" must never be the thing that stops a working build.
  rev="$(nix flake metadata "$ref" 2>/dev/null | sed -n 's/^ *Revision: *//p' | head -1)" || true
  if [[ -n "$rev" ]]; then
    log "nixpkgs: $ref -> $rev"
  else
    log "nixpkgs: $ref (revision could not be resolved)"
  fi
}

# One line for a failure message, naming the ref and the escape hatch.
cooee_nixpkgs_hint() {
  printf '%s' "Built against nixpkgs ref '$(cooee_nixpkgs_ref)'. If the failure is a *source \
build* of something unrelated (bash, glibc, ncurses), that ref resolved to a revision \
cache.nixos.org has not built yet — pin a cached one with \
COOEE_NIXPKGS_REF=github:NixOS/nixpkgs/nixos-25.05 (or any known-good rev) and re-run."
}

# ---- fetching -------------------------------------------------------------

# Download <url> to <dest>, retrying transient failures. Returns non-zero when
# every attempt failed, leaving the caller to decide between `die` and a warn.
#
# Every download in a provisioning run is one 503 away from taking the whole
# session with it: `curl -f` exits 22 on an HTTP error, the script runs under
# `set -e`, and the agent harness reports nothing but "Setup script failed with
# exit code 22". A CDN answering 503 for a few seconds — install.determinate.
# systems did exactly this — is not a broken environment, it is a retry.
#
# Two layers on purpose. curl's own `--retry` handles the sub-second case
# (connection resets, an immediate 429/5xx) without paying process startup
# again; the outer loop with growing backoff handles an endpoint that is having
# a bad half-minute. Bounded at four attempts (~14s of sleeping plus curl's own
# waits) so a genuinely blocked host still fails fast enough to be diagnosed by
# the allowlist help above rather than hanging the session.
cooee_fetch() {  # cooee_fetch URL DEST [ATTEMPTS]
  local url=$1 dest=$2 attempts=${3:-4} i delay=2
  for (( i = 1; i <= attempts; i++ )); do
    if curl -fsSL --retry 2 --retry-delay 1 --retry-connrefused -o "$dest" "$url"; then
      return 0
    fi
    (( i < attempts )) || break
    warn "fetch failed for $url (attempt $i/$attempts); retrying in ${delay}s..."
    sleep "$delay"
    delay=$(( delay * 2 ))
  done
  return 1
}

# ---- preconditions: tools, OS, and host reachability ----------------------
probe_host() {
  # Reachable == we got *any* HTTP response (even 403/404). "000" == the
  # connection itself was blocked (DNS/proxy/TLS), which is the allowlist case.
  local host=$1 code
  code=$(curl -sS -o /dev/null -w '%{http_code}' \
           --connect-timeout 5 --max-time 12 "https://${host}/" 2>/dev/null) || true
  [[ -n "$code" && "$code" != "000" ]]
}

print_allowlist_help() {
  local missing=("$@") h
  {
    echo
    echo "${_c_yel}+- Network not configured -------------------------------------${_c_rst}"
    echo "${_c_yel}|${_c_rst} The sandbox cannot reach the hosts this install needs."
    echo "${_c_yel}|${_c_rst} Add these to your environment's allowed hosts:"
    echo "${_c_yel}|${_c_rst}"
    for h in "${missing[@]}"; do
      printf '%s|%s     %s   %s(%s)%s\n' \
        "$_c_yel" "$_c_rst" "$h" "$_c_yel" "${_HOST_REASON[$h]}" "$_c_rst"
    done
    echo "${_c_yel}|${_c_rst}"
    echo "${_c_yel}|${_c_rst} Where to set it:"
    echo "${_c_yel}|${_c_rst}   - Claude Code on the web: environment -> Network access ->"
    echo "${_c_yel}|${_c_rst}       Custom -> Allowed domains (keep the default package list)."
    echo "${_c_yel}|${_c_rst}   - OpenAI Codex: environment -> Internet access -> On ->"
    echo "${_c_yel}|${_c_rst}       add to the domain allowlist (allow GET/HEAD)."
    echo "${_c_yel}|${_c_rst}   - Antigravity / Gemini Managed Agents: declare the hosts"
    echo "${_c_yel}|${_c_rst}       in the sandbox network allowlist."
    echo "${_c_yel}|${_c_rst}   - GitHub Actions: hosted runners have open egress, so this"
    echo "${_c_yel}|${_c_rst}       rarely fires; on self-hosted/firewalled runners, allow"
    echo "${_c_yel}|${_c_rst}       these in the runner network policy or corporate proxy."
    echo "${_c_yel}+-------------------------------------------------------------${_c_rst}"
    echo
  } >&2
}

check_preconditions() {
  command -v curl >/dev/null 2>&1 || die "curl is required but not installed."
  [[ "$(uname -s)" == "Linux" ]] || warn "Designed for Linux sandboxes; $(uname -s) is untested."

  log "Checking ${#_HOST_REASON[@]} required host(s)..."
  local missing=() h
  for h in "${!_HOST_REASON[@]}"; do
    if probe_host "$h"; then ok "reachable  $h"
    else warn "BLOCKED    $h  (${_HOST_REASON[$h]})"; missing+=("$h"); fi
  done

  if (( ${#missing[@]} )); then
    print_allowlist_help "${missing[@]}"
    if [[ "${COOEE_IGNORE_HOST_CHECK:-0}" == "1" ]]; then
      warn "COOEE_IGNORE_HOST_CHECK=1 set — continuing despite blocked hosts."
    else
      die "${#missing[@]} required host(s) blocked. Fix the allowlist above, or re-run with COOEE_IGNORE_HOST_CHECK=1 to try anyway."
    fi
  else
    ok "All required hosts reachable."
  fi

  print_recommended_hosts   # advisory: build-time hosts, never fatal
}

# Build-time hosts (Gradle/Maven/Android registries, possibly wildcards) are
# not needed to install, so we don't probe them — we just remind you to allow
# them before the project actually builds.
print_recommended_hosts() {
  (( ${#_WANT_REASON[@]} )) || return 0
  local h
  {
    echo
    echo "${_c_blu}i Recommended for builds${_c_rst} — add these too if you'll build the project:"
    for h in "${!_WANT_REASON[@]}"; do
      printf '    %s   %s(%s)%s\n' "$h" "$_c_blu" "${_WANT_REASON[$h]}" "$_c_rst"
    done
    echo
  } >&2
}
