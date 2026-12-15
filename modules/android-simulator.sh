
# ===========================================================================
#  module: android-simulator — run whole Android apps on the JVM, no emulator
#    type     : a release tarball from yschimke/android-simulator (NOT a Nix
#               package), installed by that repository's own scripts/install.sh.
#    software : the `android-simulator` CLI — whole Android apps on the JVM, no emulator.
#               `android-simulator mcp serve` is the MCP server the `android-simulator` agent plugin starts), under
#               ~/.local/share/android-simulator with ~/.local/bin on PATH. The
#               CLI runs on 17; the simulator it launches needs Java 21, so the
#               JDK 21 the `java` module provisions is pointed at through
#               COMPOSE_PREVIEW_SIMULATOR_JAVA. The Android SDK platform it reads
#               android.jar from comes from the `android` module (ANDROID_HOME).
#    params   : an optional release version, `android-simulator[0.7.0]`.
#               Default: the newest release.
#    hosts    : raw.githubusercontent.com (the installer), github.com +
#               release-assets.githubusercontent.com (the release tarball)
# ===========================================================================
# coo.ee:implies java android
register_module android-simulator
provides_tool android-simulator android-simulator
provides_perms android-simulator "Bash(android-simulator:*)"
need_host github.com "the android-simulator release (github.com/yschimke/android-simulator/releases)"
need_host raw.githubusercontent.com "the android-simulator installer (scripts/install.sh)"
want_host release-assets.githubusercontent.com "the android-simulator release tarball (GitHub's release-asset CDN)"
want_host maven-central.storage-download.googleapis.com "Robolectric's android-all jar per API level, fetched on the simulator's first launch (Google's Maven Central mirror)"
want_host repo1.maven.org "Robolectric's android-all jar, when Google's mirror misses"

COOEE_ANDROID_SIMULATOR_REPO="${COOEE_ANDROID_SIMULATOR_REPO:-yschimke/android-simulator}"
COOEE_ANDROID_SIMULATOR_BIN_DIR="${COOEE_ANDROID_SIMULATOR_BIN_DIR:-$HOME/.local/bin}"

# Point the simulator at a Java 21+. The CLI itself runs on whatever `java` the
# start script finds (JAVA_HOME, which the `java` module points at the lowest
# major — 17 beside android), and picks the JVM for the simulator from
# COMPOSE_PREVIEW_SIMULATOR_JAVA first. A finalizer rather than part of the
# module: modules run in name order, so `java` (and its JDK 21) comes after this
# one. Called by the footer on both the install and the fast path; an explicit
# COMPOSE_PREVIEW_SIMULATOR_JAVA is left alone.
cooee_android_simulator_java() {
  # An existing choice (explicit, or this box's earlier one) is kept — and
  # re-persisted, since a full provision starts the profile afresh.
  if [[ -n "${COMPOSE_PREVIEW_SIMULATOR_JAVA:-}" && -x "${COMPOSE_PREVIEW_SIMULATOR_JAVA%/}/bin/java" ]]; then
    add_env COMPOSE_PREVIEW_SIMULATOR_JAVA "$COMPOSE_PREVIEW_SIMULATOR_JAVA"
    return 0
  fi
  declare -F cooee_jdk_home_any >/dev/null 2>&1 || return 0
  local major home=""
  for major in 21 25 24 23 22; do
    home=$(cooee_jdk_home_any "$major") && [[ -n "$home" ]] && break
    home=""
  done
  if [[ -z "$home" ]]; then
    warn "android-simulator: no Java 21+ found; the simulator will not launch until one is installed (java[21])."
    return 0
  fi
  add_env COMPOSE_PREVIEW_SIMULATOR_JAVA "$home"
  ok "android-simulator: the simulator runs on $home (COMPOSE_PREVIEW_SIMULATOR_JAVA)."
}

module_android-simulator() {
  local version="${1:-}" bin="$COOEE_ANDROID_SIMULATOR_BIN_DIR"
  case ":${PATH}:" in *":$bin:"*) : ;; *) add_env PATH "$bin:$PATH" ;; esac

  # Adopt one already installed unless a specific version was asked for; the
  # installer itself is idempotent for a version it already has.
  if [[ -z "$version" && "${COOEE_FORCE:-0}" != 1 ]] && command -v android-simulator >/dev/null 2>&1; then
    ok "android-simulator: adopted $(command -v android-simulator) (update with: android-simulator self-update)."
    return 0
  fi

  command -v curl >/dev/null 2>&1 || die "android-simulator: curl is required."
  command -v tar >/dev/null 2>&1 || die "android-simulator: tar is required."
  local dir; dir="$(mktemp -d)"
  if ! cooee_fetch "https://raw.githubusercontent.com/${COOEE_ANDROID_SIMULATOR_REPO}/main/scripts/install.sh" "$dir/install.sh"; then
    rm -rf "$dir"
    warn "android-simulator: could not fetch the installer (is raw.githubusercontent.com reachable?); the plugin's setup skill can install it later."
    return 0
  fi
  log "android-simulator: installing ${version:-the newest release} into ${bin/#$HOME/\~}..."
  if ANDROID_SIMULATOR_BIN_DIR="$bin" bash "$dir/install.sh" ${version:+"$version"} </dev/null >&2; then
    ok "android-simulator ready: $bin/android-simulator (MCP: android-simulator mcp serve)."
  else
    warn "android-simulator: the installer failed; the plugin's setup skill can install it later."
  fi
  rm -rf "$dir"
  return 0
}
