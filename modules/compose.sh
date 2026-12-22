
# ===========================================================================
#  module: compose — set up for Jetpack Compose @Preview rendering
#    type     : curated target. Pulls in the runtimes the compose-preview
#               workflow needs and installs the agent skill that drives it:
#               renders @Preview composables to PNG without Android Studio or
#               an emulator (the skill self-bootstraps its CLI/Gradle plugin).
#    software : Compose @Preview rendering — the compose-preview skill plus a JDK and Android SDK.
# coo.ee:implies java android agent-plugins android-simulator
register_module compose
want_host github.com "Release downloads for missing tools"
want_host release-assets.githubusercontent.com "Release assets for missing tools"
need_host github.com      "git clone of the compose-preview skill repo"
want_host api.github.com "the compose-preview CLI's latest release (COOEE_NO_COMPOSE_CLI=1 to skip)"
want_host release-assets.githubusercontent.com "the compose-preview CLI release tarball"
want_host raw.githubusercontent.com "the MCP server's current version, when GitHub refuses the release lookup"

# The skill source is overridable for forks/pins, but defaults to the canonical
# repo + skill name.
COOEE_COMPOSE_SKILL_REPO="${COOEE_COMPOSE_SKILL_REPO:-yschimke/skills}"
# The skills linked: yschimke/skills' default pair, the same two its installer
# and its `compose-skills` plugin bundle install. COOEE_COMPOSE_SKILLS
# (space-separated) overrides the list; the older single-skill
# COOEE_COMPOSE_SKILL still works and links just that one.
COOEE_COMPOSE_SKILLS="${COOEE_COMPOSE_SKILLS:-${COOEE_COMPOSE_SKILL:-compose-preview compose-ui-builder}}"
cooee_compose_desktop_gl() {
  if [[ "${COOEE_NO_DESKTOP_GL:-0}" == 1 ]]; then
    log "compose: skipping desktop GL provisioning (COOEE_NO_DESKTOP_GL=1)."
    return 0
  fi
  [[ $(uname -s) == Linux ]] || return 0
  local lib cache missing=()
  cache=$(ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null || true)
  for lib in libGL.so.1 libX11.so.6 libfontconfig.so.1 libstdc++.so.6; do
    [[ "$cache" == *"$lib "* ]] || missing+=("$lib")
  done
  if (( ${#missing[@]} )); then
    printf '%s\n' "compose: install missing desktop libraries: ${missing[*]} or set COOEE_NO_DESKTOP_GL=1 for CLI-only use"
    return 1
  fi
  ok "compose: system desktop libraries available"
}

COOEE_JDK_GL_DIR="${COOEE_JDK_GL_DIR:-$HOME/.cache/coo-ee/jdk-gl}"
cooee_gradle_props_unpin_java_home() {
  [[ "${COOEE_NO_GRADLE_PROPS:-0}" == 1 ]] && {
    log "compose: skipping the org.gradle.java.home check (COOEE_NO_GRADLE_PROPS=1)."; return 0; }

  local guh="${GRADLE_USER_HOME:-$HOME/.gradle}"
  local props="$guh/gradle.properties"
  [[ -f "$props" ]] || return 0
  grep -Eq "^[[:space:]]*org\.gradle\.java\.home[[:space:]]*=[[:space:]]*${COOEE_JDK_GL_DIR}/" "$props" || return 0

  local tmp; tmp=$(mktemp "${TMPDIR:-/tmp}/cooee-gradle-props.XXXXXX") || {
    warn "compose: couldn't stage a gradle.properties edit; $props still pins a wrapper JDK on org.gradle.java.home, which Gradle 9 refuses to start a daemon for."
    return 0; }
  # `|| true`: grep exits 1 when it filters everything out, and a gradle.properties
  # holding nothing but our pin is exactly the case that must still be rewritten.
  grep -Ev "^[[:space:]]*org\.gradle\.java\.home[[:space:]]*=[[:space:]]*${COOEE_JDK_GL_DIR}/" "$props" > "$tmp" 2>/dev/null || true
  if mv -f "$tmp" "$props"; then
    ok "compose: dropped the wrapper-JDK org.gradle.java.home pin from $props (Gradle 9 rejects the daemon it produces; the GL libs travel by init script now)."
  else
    warn "compose: couldn't update $props; it still pins a wrapper JDK on org.gradle.java.home."
    rm -f "$tmp"
  fi
}
COOEE_GRADLE_INIT_FILE="${COOEE_GRADLE_INIT_FILE:-cooee-desktop-gl.init.gradle}"

# Retire only the settings installed by earlier versions of this module.
cooee_compose_retire_wrapper() {
  cooee_gradle_props_unpin_java_home
  cooee_unforward_from_harness LD_LIBRARY_PATH
  if [[ ${COOEE_NO_GRADLE_INIT:-0} != 1 && ${COOEE_NO_GRADLE_PROPS:-0} != 1 ]]; then
    local file="${GRADLE_USER_HOME:-$HOME/.gradle}/init.d/$COOEE_GRADLE_INIT_FILE"
    if [[ -f "$file" ]] && grep -q 'coo.ee' "$file"; then rm -f "$file"; fi
  fi
}

# The compose-preview CLI, from the skill repo's own installer. The skill's stub
# bootstraps it on first use, but an MCP host (the compose-preview plugin's
# `compose-preview mcp serve`) needs it on PATH before any skill runs.
#
# The CLI goes to its own home, never into a skills dir: the skill dirs are this
# script's symlinks into the clone, and the installer would otherwise unpack into
# ~/.agents/skills/compose-preview, leaving a SKILL.md-less dir that later
# blocks the Codex/Gemini link. SKILL_DIR + COMPOSE_PREVIEW_HOME pin that with
# installers that predate --cli-home; persisting COMPOSE_PREVIEW_HOME keeps
# `compose-preview update` on the same home. Best effort: the skill still works
# (and bootstraps) without it. Opt out with COOEE_NO_COMPOSE_CLI=1.
cooee_compose_cli() {  # <skill repo clone>
  if [[ "${COOEE_NO_COMPOSE_CLI:-0}" == 1 ]]; then
    log "compose: skipping the compose-preview CLI (COOEE_NO_COMPOSE_CLI=1)."
    return 0
  fi
  local installer="$1/scripts/install.sh"
  local home="${COMPOSE_PREVIEW_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/compose-preview}"
  local bin="$HOME/.local/bin"
  add_env COMPOSE_PREVIEW_HOME "$home"
  case ":${PATH}:" in *":$bin:"*) : ;; *) add_env PATH "$bin:$PATH" ;; esac
  if [[ ! -f "$installer" ]]; then
    cooee_incomplete "compose: no scripts/install.sh in the skill repo; the skill will bootstrap its CLI on first use."
    return 0
  fi
  log "compose: installing the compose-preview CLI into ${home/#$HOME/\~}..."
  # Without the agent markers the installer writes no harness env file: this
  # script owns that file, and older installers appended an unquoted, proxy-only
  # JAVA_TOOL_OPTIONS (and a JAVA_HOME for whichever JDK they found) to it.
  if env -u CLAUDE_ENV_FILE -u CLAUDE_CODE_SESSION_ID -u CODEX_SANDBOX -u CODEX_SESSION_ID \
       SKILL_DIR="$home" COMPOSE_PREVIEW_HOME="$home" PREFIX="$HOME/.local" \
       bash "$installer" --cli-only --no-modify-path >&2; then
    ok "compose: compose-preview CLI on PATH ($bin/compose-preview)."
    cooee_compose_render_link "$bin"
    cooee_compose_mcp_server
  else
    cooee_incomplete "compose: the compose-preview installer failed; the skill will bootstrap its CLI on first use."
  fi
  return 0
}

# `compose-render` — the CLI's name from 2.105.0, and the command the
# compose-render agent plugin's MCP server runs — beside `compose-preview`.
# Releases that ship bin/compose-render get a link in <bin> when the installer
# did not make one; older releases have no such launcher and get none.
cooee_compose_render_link() {  # <bin dir>
  local bin="$1" real
  command -v compose-render >/dev/null 2>&1 && return 0
  real="$(readlink -f "$bin/compose-preview" 2>/dev/null)" || return 0
  [[ -x "${real%/*}/compose-render" ]] || return 0
  ln -sfn "${real%/*}/compose-render" "$bin/compose-render" \
    && ok "compose: compose-render on PATH ($bin/compose-render)."
  return 0
}

# The MCP server `compose-preview mcp serve` runs (and so the compose-render
# plugin's compose-preview-mcp) ships apart from the CLI, from
# yschimke/compose-preview-mcp's releases, and the CLI fetches it on first use.
# Fetch it here instead: in a cloud sandbox whose GitHub proxy only reaches the
# repositories attached to the session, that first use 403s and the MCP server
# dies at startup with no visible reason. The refusal covers the "newest release"
# lookup, not the download of a named release, so on failure this retries with
# the version named by the repository's release manifest. A fetched copy keeps
# working later: the CLI falls back to the newest cached server when it cannot
# look up the newest release. A fetch that still fails is a warning that names the
# cause. `serve` with stdin closed fetches, starts and exits at once. Best
# effort; also run on the fast path until a copy is cached. Opt out with
# COOEE_NO_COMPOSE_MCP=1.
COOEE_COMPOSE_MCP_REPO="${COOEE_COMPOSE_MCP_REPO:-yschimke/compose-preview-mcp}"

# The MCP server's current version, from release-please's manifest on main.
cooee_compose_mcp_manifest_version() {
  curl -fsSL --retry 2 --max-time 30 \
    "https://raw.githubusercontent.com/${COOEE_COMPOSE_MCP_REPO}/main/.release-please-manifest.json" 2>/dev/null \
    | sed -n 's/.*"\."[[:space:]]*:[[:space:]]*"\([0-9][0-9A-Za-z.-]*\)".*/\1/p' | head -n 1
}

cooee_compose_mcp_server() {
  [[ "${COOEE_NO_COMPOSE_MCP:-0}" == 1 || "${COOEE_NO_COMPOSE_CLI:-0}" == 1 ]] && return 0
  command -v compose-preview >/dev/null 2>&1 || return 0
  local cache="${XDG_CACHE_HOME:-$HOME/.cache}/composeai/preview-mcp"
  if compgen -G "$cache/*/bin/compose-preview-mcp" >/dev/null; then
    return 0
  fi
  log "compose: fetching the compose-preview MCP server (yschimke/compose-preview-mcp)..."
  local out version rc=0
  local -a limit=()
  command -v timeout >/dev/null 2>&1 && limit=(timeout 600)
  out=$(cd "$HOME" && "${limit[@]}" compose-preview mcp serve </dev/null 2>&1) || rc=$?
  if [[ -z "${COMPOSE_PREVIEW_MCP_VERSION:-}" ]] \
    && ! compgen -G "$cache/*/bin/compose-preview-mcp" >/dev/null \
    && version=$(cooee_compose_mcp_manifest_version) && [[ -n "$version" ]]; then
    log "compose: could not look up the newest MCP server; fetching $version by name..."
    rc=0
    out+=$'\n'$(cd "$HOME" && COMPOSE_PREVIEW_MCP_VERSION="$version" "${limit[@]}" compose-preview mcp serve </dev/null 2>&1) || rc=$?
  fi
  if compgen -G "$cache/*/bin/compose-preview-mcp" >/dev/null; then
    ok "compose: MCP server cached under ${cache/#$HOME/\~}."
    return 0
  fi
  cooee_incomplete "compose: could not fetch the compose-preview MCP server (exit $rc); 'compose-preview mcp serve' and the compose-render plugin will fail to start."
  # `|| true`: only JVM banners left means grep matches nothing, and under
  # pipefail that would abort the whole run over a best-effort step.
  printf '%s\n' "$out" | { grep -v '^Picked up ' || true; } | tail -n 3 \
    | while IFS= read -r line; do warn "  $line"; done
  if grep -q 'HTTP 403' <<< "$out"; then
    cooee_incomplete "compose: GitHub refused yschimke/compose-preview-mcp. In Claude Code on the web, add that repository to this environment (or the session) so its releases can be downloaded."
  fi
  return 0
}

# Presence for the framework (fast path / adopt pass). compose installs no tool
# on PATH, so without this it was never "present" — and every box with compose
# in its request redid the whole provisioning on every session instead of taking
# the fast path. It's present when the skills are linked and, unless opted out, the
# desktop GL libs are built (the wrapper JDK is replayed from the persisted env).
# A fast-path session doesn't re-pull the skill repo; COOEE_FORCE=1 does.
cooee_present_compose() {
  local skill
  for skill in $COOEE_COMPOSE_SKILLS; do
    cooee_skill_linked "$skill" || return 1
  done
  [[ "${COOEE_NO_COMPOSE_CLI:-0}" == 1 ]] || command -v compose-preview >/dev/null 2>&1 || return 1
  cooee_compose_desktop_gl >/dev/null 2>&1
}

module_compose() {
  local gl_problem
  gl_problem=$(cooee_compose_desktop_gl) || cooee_error "$gl_problem"

  if ! command -v git >/dev/null 2>&1; then
    log "git not found; installing locally..."
    cooee_install_tool git git || true   # checked next
  fi
  command -v git >/dev/null 2>&1 || die "git not on PATH; cannot install the compose-preview skill."

  local repo="$COOEE_COMPOSE_SKILL_REPO" skill
  local cache_dir="$HOME/.cache/coo-ee/skills"
  local dest="$cache_dir/${repo//\//-}"
  mkdir -p "$cache_dir"

  if [[ -d "$dest/.git" ]]; then
    log "updating $repo..."
    git -C "$dest" fetch --quiet --depth 1 origin HEAD \
      && git -C "$dest" checkout --quiet --force FETCH_HEAD \
      || warn "could not update $repo; using the cached checkout."
  else
    log "cloning $repo..."
    git clone --quiet --depth 1 "https://github.com/$repo" "$dest" \
      || die "compose: clone failed for $repo (is github.com reachable?)"
  fi

  # Link just the requested skills — each the directory named <skill> holding SKILL.md.
  local skilldir linked=()
  for skill in $COOEE_COMPOSE_SKILLS; do
    skilldir=$(cooee_find_skills "$dest" "$skill")
    if [[ -z "$skilldir" ]]; then
      cooee_error "compose: skill '$skill' not found in $repo — not linked."
      continue
    fi
    cooee_link_skill "$skilldir"
    ok "skill: $skill  ($repo)"
    linked+=("$skill")
  done

  cooee_compose_cli "$dest"

  if (( ${#linked[@]} )); then
    ok "compose ready: ${linked[*]} linked; JDK + Android SDK come from the java/android modules."
  fi
}
