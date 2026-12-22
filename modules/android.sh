
# ===========================================================================
#  module: android
#    software : Android SDK via Google command-line tools and sdkmanager
#    params   : android[36] selects the platform API level(s) to install
# coo.ee:implies android-cli
register_module android
provides_tool android adb   # adopt a complete existing SDK (adb on PATH, or discovered on disk)
# Pre-approve the Android SDK command-line tools for Claude Code sessions.
provides_perms android "Bash(adb:*)" "Bash(sdkmanager:*)" "Bash(avdmanager:*)"
want_host dl.google.com          "Android SDK components (platforms, build-tools, system images)"
want_host maven.google.com       "AndroidX / AGP artifacts"
want_host androidx.dev            "AndroidX snapshot builds (androidx.dev/snapshots)"
want_host packages.jetbrains.team "JetBrains-hosted Compose/tooling artifacts"
want_host cache-redirector.jetbrains.com "Kotlin Gradle plugin CDN redirector (Kotlin/Native, compiler artifacts)"
want_host download.jetbrains.com "Kotlin/Native dependencies (LLVM, sysroots, toolchains)"
want_host fonts.googleapis.com   "downloadable font metadata (Compose)"
want_host fonts.gstatic.com      "downloadable font binaries (Compose)"

# Defaults (overridable from the environment). The platform level used when a
# bare `android` is requested, and the build-tools revision to install. Pinning
# them keeps a param-less install reproducible; override for a different target.
COOEE_ANDROID_DEFAULT_PLATFORM="${COOEE_ANDROID_DEFAULT_PLATFORM:-36}"
# Whether the caller pinned the build-tools revision, captured before defaulting:
# an explicit pin is honored exactly, an unset one may be raised to match a newer
# platform (see cooee_android_build_tools_for).
COOEE_ANDROID_BUILD_TOOLS_PINNED="${COOEE_ANDROID_BUILD_TOOLS:+1}"
COOEE_ANDROID_BUILD_TOOLS="${COOEE_ANDROID_BUILD_TOOLS:-36.0.0}"

cooee_android_levels() {  # cooee_android_levels <param>...
  local p lvl seen=" "
  for p in "$@"; do
    if [[ "$p" =~ ^(wear-)?([0-9]+(\.[0-9]+)?)$ ]]; then
      lvl="${BASH_REMATCH[2]}"
      [[ "$seen" == *" $lvl "* ]] || { printf '%s\n' "$lvl"; seen+="$lvl "; }
    fi
  done
}

# The params that name no platform level at all — a typo, or a form this module
# doesn't understand. Echoed one per line, so the caller can say so instead of
# quietly installing the default and letting the build fail much later.
cooee_android_unknown_params() {  # cooee_android_unknown_params <param>...
  local p
  for p in "$@"; do
    [[ "$p" =~ ^(wear-)?([0-9]+(\.[0-9]+)?)$ ]] || printf '%s\n' "$p"
  done
}

# The build-tools revision to install for a set of platform levels. An explicit
# COOEE_ANDROID_BUILD_TOOLS is returned untouched. Otherwise the default acts as
# a *floor*: a platform newer than it raises the revision to that platform's
# major, because AGP resolves a default buildToolsVersion from compileSdk and
# fails ("Failed to find Build Tools revision ...") when the SDK carries only an
# older one — so pinning 36.0.0 next to platform 37.0 installs an SDK that can't
# build the thing it was requested for. Older platforms keep the default, since
# a build-tools older than the floor is not what a stale request wants either.
cooee_android_build_tools_for() {  # cooee_android_build_tools_for <level>...
  if [[ -n "${COOEE_ANDROID_BUILD_TOOLS_PINNED:-}" ]]; then
    printf '%s' "$COOEE_ANDROID_BUILD_TOOLS"; return 0
  fi
  local floor="${COOEE_ANDROID_BUILD_TOOLS%%.*}" max="${COOEE_ANDROID_BUILD_TOOLS%%.*}" l major
  for l in "$@"; do
    major="${l%%.*}"
    [[ "$major" =~ ^[0-9]+$ ]] || continue
    (( major > max )) && max="$major"
  done
  if (( max > floor )); then printf '%s.0.0' "$max"; else printf '%s' "$COOEE_ANDROID_BUILD_TOOLS"; fi
}

# True if any requested param names a Wear OS platform (wear-NN).
cooee_android_wants_wear() {  # cooee_android_wants_wear <param>...
  local p; for p in "$@"; do [[ "$p" =~ ^wear- ]] && return 0; done; return 1
}

# An SDK is "complete" (worth adopting as-is) when it already carries at least
# one installed platform and one build-tools revision — i.e. it can build, not
# just run adb. A platform-tools-only tree (adb but no platforms) is not.
cooee_sdk_is_complete() {  # cooee_sdk_is_complete <sdk dir>
  local s=$1
  [[ -d "$s/platforms"   ]] && compgen -G "$s/platforms/android-*" >/dev/null 2>&1 \
  && [[ -d "$s/build-tools" ]] && compgen -G "$s/build-tools/*"    >/dev/null 2>&1
}

cooee_android_discover_sdk() {
  local c adb_path
  if [[ -f local.properties && -z "${ANDROID_HOME:-}${ANDROID_SDK_ROOT:-}" ]]; then
    c=$(sed -n "s/^sdk.dir=//p" local.properties | head -1)
    cooee_sdk_is_complete "$c" && { printf "%s" "$c"; return 0; }
  fi
  if [[ -n "${ANDROID_HOME:-}" || -n "${ANDROID_SDK_ROOT:-}" ]]; then
    c="${ANDROID_HOME:-${ANDROID_SDK_ROOT}}"
    cooee_sdk_is_complete "$c" && { printf '%s\n' "$c"; return 0; }
    return 1
  fi
  if adb_path=$(command -v adb 2>/dev/null); then
    c=${adb_path%/platform-tools/adb}
    [[ "$c" != "$adb_path" ]] && cooee_sdk_is_complete "$c" && { printf '%s\n' "$c"; return 0; }
  fi
  for c in /opt/android-sdk "$HOME/.android-sdk" "$HOME/Android/Sdk" \
           /usr/lib/android-sdk /usr/local/lib/android/sdk "$HOME/.android/sdk"; do
    cooee_sdk_is_complete "$c" && { printf '%s\n' "$c"; return 0; }
  done
  return 1
}

# Link the SDK's commands into ~/.local/bin. Claude Code resets PATH in every
# command it runs to the one the session started with, so the SDK dirs the
# profile adds never reach an agent; ~/.local/bin is already on that PATH.
# A command someone else put there is left alone.
cooee_android_link_tools() {  # <sdk dir>
  local bin="$HOME/.local/bin" tool link
  mkdir -p "$bin" 2>/dev/null || return 0
  for tool in platform-tools/adb cmdline-tools/latest/bin/sdkmanager cmdline-tools/latest/bin/avdmanager emulator/emulator; do
    link="$bin/${tool##*/}"
    [[ -x "$1/$tool" ]] || continue
    [[ ! -e "$link" || "$(readlink "$link")" == */"$tool" ]] || continue
    ln -sfn "$1/$tool" "$link" || warn "android: could not link ${tool##*/} into $bin."
  done
  return 0
}

cooee_present_android() {
  command -v adb >/dev/null 2>&1 || cooee_android_discover_sdk >/dev/null 2>&1
}


# Every Gradle build root across the local checkouts — a directory a `./gradlew`
# build runs in and where AGP reads local.properties. A build root is identified
# by a settings file (settings.gradle[.kts]) or, for a settings-less single-module
# build, a `gradlew` launcher — deliberately NOT by a bare build.gradle, which
# every subproject of a multi-module build also carries (a subproject's SDK comes
# from the root's local.properties, so writing one per subproject would be wrong
# and noisy). The project dir itself is always included when it looks like a build
# root — for the single-repo layout (the root IS the checkout) or when
# COOEE_CHECKOUTS_DIR points somewhere the scan can't reach — and there a bare
# build.gradle counts, since the invocation dir is known to be a root, not a
# subproject. Bounded depth keeps the scan cheap while still catching a repo-root
# build and a nested one (e.g. <repo>/android/). Deduped, sorted. Override the
# search root with COOEE_CHECKOUTS_DIR.
cooee_android_gradle_roots() {
  local root proj m
  root="$(cooee_workspace_root)"
  proj="$(cooee_project_dir)"
  {
    if [[ -d "$root" ]]; then
      find "$root" -maxdepth 5 -type f \
        \( -name settings.gradle -o -name settings.gradle.kts -o -name gradlew \) \
        2>/dev/null | while IFS= read -r f; do printf '%s\n' "${f%/*}"; done
    fi
    # The project dir itself, when it is a build root — covers the single-repo
    # layout and a COOEE_CHECKOUTS_DIR that points away from it. A bare
    # build.gradle counts here (the invocation dir is a root, not a subproject).
    for m in settings.gradle settings.gradle.kts build.gradle build.gradle.kts gradlew; do
      [[ -e "${proj%/}/$m" ]] && { printf '%s\n' "${proj%/}"; break; }
    done
  } | LC_ALL=C sort -u
}

# (Re)write sdk.dir in one project's local.properties, preserving every other
# entry. See cooee_android_pin_sdk_dir for the rationale.
cooee_android_write_sdk_dir() {  # cooee_android_write_sdk_dir <sdk dir> <project root>
  local sdk=$1 f="${2%/}/local.properties"
  if [[ -f "$f" ]] && grep -q '^[[:space:]]*sdk\.dir[[:space:]]*=' "$f"; then
    local cur
    cur=$(sed -n 's/^[[:space:]]*sdk\.dir[[:space:]]*=[[:space:]]*\(.*\)$/\1/p' "$f" | head -1)
    [[ "$cur" == "$sdk" ]] && { log "android: $f already pins sdk.dir=$sdk."; return 0; }
    local tmp; tmp=$(mktemp)
    # Rewrite the stale sdk.dir line in place; keep every other entry untouched.
    sed "s|^[[:space:]]*sdk\.dir[[:space:]]*=.*|sdk.dir=$sdk|" "$f" > "$tmp" && mv "$tmp" "$f"
    ok "android: updated sdk.dir in $f -> $sdk."
  else
    printf 'sdk.dir=%s\n' "$sdk" >> "$f"
    ok "android: wrote sdk.dir to $f -> $sdk."
  fi
}

# Pin sdk.dir across every Gradle build root in the local checkouts (see above).
cooee_android_pin_sdk_dir() {  # cooee_android_pin_sdk_dir <sdk dir>
  local sdk=$1 root pinned=0
  while IFS= read -r root; do
    [[ -n "$root" ]] || continue
    cooee_android_write_sdk_dir "$sdk" "$root"
    pinned=$((pinned + 1))
  done < <(cooee_android_gradle_roots)
  (( pinned )) || log "android: no Gradle build found in the local checkouts; nothing to pin sdk.dir into."
}

# A writable SDK view may still point at read-only component directories.
# Check the nearest existing parent too, before staging command-line tools.
cooee_android_can_extend() {
  local root=$1 dir
  while [[ ! -e "$root" ]]; do
    [[ ! -L "$root" ]] || return 1
    root=$(dirname "$root")
  done
  [[ -d "$root" && -w "$root" && -x "$root" ]] || return 1
  for dir in "$1"/{cmdline-tools,platforms,build-tools,platform-tools,emulator,system-images,licenses}; do
    [[ -e "$dir" || -L "$dir" ]] || continue
    [[ -d "$dir" && -w "$dir" && -x "$dir" ]] || return 1
  done
}

cooee_android_publish_sdk() {  # cooee_android_publish_sdk <sdk dir> -> published dir
  local sdk="$1"

  # Already usable + guessable? Leave it.
  if [[ -x "$sdk/cmdline-tools/latest/bin/sdkmanager" ]]; then
    printf '%s' "$sdk"; return 0
  fi

  local dest="${COOEE_ANDROID_SDK_LINK_DIR:-}"
  if [[ -z "$dest" ]]; then
    if [[ -w /opt ]]; then dest=/opt/android-sdk; else dest="$HOME/Android/Sdk"; fi
  fi
  # Never mirror a directory onto itself (e.g. re-provision adopting our view).
  [[ "$sdk" == "$dest" ]] && { printf '%s' "$sdk"; return 0; }

  if ! mkdir -p "$dest/cmdline-tools" 2>/dev/null; then
    warn "android: couldn't create an SDK view at $dest; using $sdk directly (agents must rely on ANDROID_HOME)."
    printf '%s' "$sdk"; return 0
  fi

  # Mirror every top-level SDK entry except cmdline-tools (handled below).
  local e name
  for e in "$sdk"/*; do
    [[ -e "$e" ]] || continue
    name=$(basename "$e")
    [[ "$name" == cmdline-tools ]] && continue
    ln -sfn "$e" "$dest/$name"
  done

  local clt="$sdk/cmdline-tools/latest" sm
  if [[ ! -x "$clt/bin/sdkmanager" ]]; then
    sm=$(find "$sdk/cmdline-tools" -maxdepth 3 -type f -path '*/bin/sdkmanager' 2>/dev/null | head -1)
    clt=${sm:+$(dirname "$(dirname "$sm")")}
  fi
  [[ -n "$clt" && -x "$clt/bin/sdkmanager" ]] && ln -sfn "$clt" "$dest/cmdline-tools/latest"

  # Expose the other conventional guess path too (Android Studio's Linux default).
  if [[ "$dest" == /opt/android-sdk && -d "$HOME" && "$HOME/Android/Sdk" != "$dest" ]]; then
    mkdir -p "$HOME/Android" 2>/dev/null && ln -sfn "$dest" "$HOME/Android/Sdk"
  fi

  printf '%s' "$dest"
}

module_android() {
  # Requested platform API levels come from the params (android[30,36,wear-33]);
  # default to COOEE_ANDROID_DEFAULT_PLATFORM (API 36) when none are given.
  # Recorded in COOEE_ANDROID_PLATFORMS for reference; the module installs them
  # below (independent of where adb comes from, so record before the branch).
  local -a params=("$@")
  (( ${#params[@]} )) || params=("$COOEE_ANDROID_DEFAULT_PLATFORM")
  add_env COOEE_ANDROID_PLATFORMS "${params[*]}"

  local -a levels=()
  mapfile -t levels < <(cooee_android_levels "${params[@]}")

  # A param that names no level is a request we are about to ignore. Say so:
  # the alternative is installing the default platform, reporting success, and
  # letting the build discover the missing SDK much later.
  local -a unknown=()
  mapfile -t unknown < <(cooee_android_unknown_params "${params[@]}")
  if (( ${#unknown[@]} )); then
    cooee_error "android: ignoring unrecognized platform param(s): ${unknown[*]} — expected an API level like 36, a minor-versioned one like 37.0 (API 37+ ships only as 37.0/37.1), or wear-NN."
  fi

  local bare
  for bare in "${levels[@]}"; do
    [[ "$bare" == *.* ]] && continue
    (( bare >= 37 )) 2>/dev/null \
      && warn "android: platform '$bare' has no bare id in the SDK repository (API 37+ ships as NN.M) — did you mean ${bare}.0? Continuing as asked; the SDK build will say if it doesn't exist."
  done

  # Does the request also include android-emulator? It runs *after* us (canonical
  # order), but it's already registered and its params are already injected, so
  # we build the emulator + system images into the same SDK now. Its image levels
  # come from its params; fall back to the platform levels when it has none.
  local want_emu=0
  local -a img_levels=()
  if printf '%s\n' "${MODULES[@]}" | grep -qx android-emulator; then
    want_emu=1
    local emu_params="${_MODULE_PARAMS[android-emulator]:-}"
    mapfile -t img_levels < <(cooee_android_levels ${emu_params//,/ })
  fi

  # Adopt a complete SDK already on the box — one an image both installed and
  # exported (ANDROID_HOME/adb), OR one it shipped at a conventional location but
  # never exported (discovery recovers it). Bare `android` (no requested levels)
  # adopts as-is; an explicit level request only adopts when every requested
  # platform is already present — otherwise we install a known-good SDK below.
  # Independent of COOEE_FORCE: a ready SDK is the right answer whether or not
  # we're re-provisioning.
  local sdk
  if sdk=$(cooee_android_discover_sdk); then
    local missing=() l
    for l in "${levels[@]}"; do
      [[ -d "$sdk/platforms/android-$l" ]] || missing+=("$l")
    done
    if [[ -n "$COOEE_ANDROID_BUILD_TOOLS_PINNED" && ! -d "$sdk/build-tools/$COOEE_ANDROID_BUILD_TOOLS" ]]; then
      missing+=("build-tools;$COOEE_ANDROID_BUILD_TOOLS")
    fi
    if (( ${#missing[@]} == 0 && !want_emu )); then
      # Publish a conventional, guessable view (adds cmdline-tools/latest; no-op
      # for an SDK that already has it) and point everything at that.
      local home; home=$(cooee_android_publish_sdk "$sdk")
      [[ "$home" != "$sdk" ]] && ok "android: published a conventional SDK view at $home -> $sdk."
      add_env ANDROID_HOME "$home"
      add_env ANDROID_SDK_ROOT "$home"
      # The SDK may have been on disk with nothing on PATH (the image exported
      # neither the vars nor the tools). Wire platform-tools + cmdline-tools in so
      # adb/sdkmanager resolve here and in every later shell — the missing piece
      # that had the agent complaining about ANDROID_HOME.
      add_env PATH "$home/platform-tools:$home/cmdline-tools/latest/bin:$PATH"
      cooee_android_link_tools "$home"
      cooee_android_pin_sdk_dir "$home"
      ok "android: adopted complete SDK at $home ($(adb --version 2>/dev/null | head -1 || echo adb))."
      return 0
    fi
    log "android: checking requested SDK components in $sdk with sdkmanager"
  fi


  # Default to one platform when none was requested. The build needs every level
  # that either a platform or a system image targets.
  (( ${#levels[@]} )) || levels=("$COOEE_ANDROID_DEFAULT_PLATFORM")
  (( want_emu && ${#img_levels[@]} == 0 )) && img_levels=("${levels[@]}")
  local -a all_levels=()
  local l; for l in "${levels[@]}" "${img_levels[@]}"; do
    [[ " ${all_levels[*]:-} " == *" $l "* ]] || all_levels+=("$l")
  done

  # System image types: Google APIs always, plus Wear OS for wear-NN requests.
  local -a img_types=(google_apis)
  cooee_android_wants_wear "${params[@]}" && img_types+=(android-wear)
  COOEE_ANDROID_BUILD_TOOLS=$(cooee_android_build_tools_for "${all_levels[@]}")

  log "Installing Android SDK (platforms: ${all_levels[*]}; build-tools ${COOEE_ANDROID_BUILD_TOOLS}$( (( want_emu )) && printf '; emulator + system images' )) ..."
  sdk="${sdk:-${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}}"
  local manager="$sdk/cmdline-tools/latest/bin/sdkmanager" tmp
  if ! cooee_android_can_extend "$sdk"; then
    local fallback="${XDG_DATA_HOME:-$HOME/.local/share}/coo-ee/android-sdk"
    cooee_android_can_extend "$fallback" || die "android: cannot extend $sdk or $fallback"
    log "android: $sdk is read-only, installing requested packages in $fallback"
    sdk=$fallback
    mkdir -p "$sdk"
    # An existing manager can target another SDK via --sdk_root.
    if [[ -x "$sdk/cmdline-tools/latest/bin/sdkmanager" ]]; then
      manager="$sdk/cmdline-tools/latest/bin/sdkmanager"
    fi
  fi
  if [[ ! -x "$manager" ]]; then
    if command -v sdkmanager >/dev/null; then
      manager=$(command -v sdkmanager)
    else
      [[ $(uname -s) == Linux ]] || die "Provide sdkmanager on PATH for $(uname -s)"
      mkdir -p "$sdk/cmdline-tools"
      tmp=$(mktemp -d "$sdk/cmdline-tools/download.XXXXXX")
      cooee_fetch https://dl.google.com/android/repository/commandlinetools-linux-16111833_latest.zip "$tmp/tools.zip" \
        || die "android: couldn't download the command-line tools (is dl.google.com reachable?)."
      cooee_verify_sha256 "$tmp/tools.zip" 0877a1d048fe4a24efe2eff536ca4223f7adeb58648bb81909d33c446918cfa8
      unzip -q "$tmp/tools.zip" -d "$tmp"
      [[ ! -e "$sdk/cmdline-tools/latest" ]] || die "Incomplete tools in $sdk/cmdline-tools/latest"
      mv "$tmp/cmdline-tools" "$sdk/cmdline-tools/latest"
      rm -rf "$tmp"
    fi
  fi
  local packages=(platform-tools "build-tools;$COOEE_ANDROID_BUILD_TOOLS") kind abi=x86_64
  if [[ ! -x "$sdk/cmdline-tools/latest/bin/sdkmanager" ]]; then
    packages+=("cmdline-tools;latest")
  fi
  for l in "${all_levels[@]}"; do packages+=("platforms;android-$l"); done
  if (( want_emu )); then
    packages+=(emulator)
    case $(uname -m) in aarch64|arm64) abi=arm64-v8a ;; esac
    for l in "${img_levels[@]}"; do
      for kind in "${img_types[@]}"; do
        packages+=("system-images;android-$l;$kind;$abi")
      done
    done
  fi
  if [[ ${COOEE_ACCEPT_ANDROID_LICENSES:-0} == 1 ]]; then
    (set +o pipefail; yes | "$manager" --sdk_root="$sdk" --licenses >/dev/null)
  fi
  # One bad package fails the whole batch, so then take them one at a time and
  # keep every package that does install. Each lands in the directory its id
  # names ("platforms;android-36" -> platforms/android-36).
  local p
  if ! "$manager" --sdk_root="$sdk" "${packages[@]}" </dev/null; then
    warn "android: sdkmanager couldn't install everything at once; trying each package on its own."
    for p in "${packages[@]}"; do
      [[ -d "$sdk/${p//;//}" ]] || "$manager" --sdk_root="$sdk" "$p" </dev/null || true
    done
  fi
  for p in "${packages[@]}"; do
    [[ -d "$sdk/${p//;//}" ]] \
      || cooee_error "android: couldn't install '$p'. Check that it exists, that dl.google.com is reachable, and the SDK licenses (sdkmanager --licenses)."
  done

  # Publish a conventional, guessable view of the SDK (symlinks +
  # a cmdline-tools/latest alias) and point ANDROID_HOME / sdk.dir / PATH at it,
  # so agents that probe $HOME/Android/Sdk or /opt/android-sdk — or run
  # cmdline-tools/latest/bin/sdkmanager — find a working SDK.
  local home; home=$(cooee_android_publish_sdk "$sdk")
  [[ "$home" != "$sdk" ]] && ok "android: published a conventional SDK view at $home -> $sdk (cmdline-tools/latest + guessable path)."
  add_env ANDROID_HOME "$home"
  add_env ANDROID_SDK_ROOT "$home"
  cooee_android_pin_sdk_dir "$home"

  # Put the SDK's tools on PATH (and persist it) so adb / sdkmanager / emulator
  # resolve in this and every later shell.
  local bins="$home/platform-tools:$home/cmdline-tools/latest/bin"
  (( want_emu )) && bins+=":$home/emulator"
  add_env PATH "$bins:$PATH"
  cooee_android_link_tools "$home"

  command -v adb >/dev/null 2>&1 || die "android: adb not on PATH after install ($home)."
  ok "android SDK ready at $home: $(adb --version 2>/dev/null | head -1 || echo adb)"
  warn "platforms ${all_levels[*]} + build-tools ${COOEE_ANDROID_BUILD_TOOLS} installed (ANDROID_HOME=$home)."
}
