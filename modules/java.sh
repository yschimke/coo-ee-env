
# ===========================================================================
#  module: java
#    software : Temurin JDK, JAVA_HOME, JDK TLS fix, plus
#               build-brief (the Gradle output reducer) when the checkout
#               actually builds with Gradle — see the build-brief section below
#    params   : java[17,21] picks the JDK majors. Defaults to 17, 21 and the project pin.
register_module java
want_host github.com "Release downloads for missing tools"
want_host release-assets.githubusercontent.com "Release assets for missing tools"
provides_tool java java   # adopt an existing JDK (warm box or cloud base image)
# Pre-approve the JVM build toolchain for Claude Code sessions.
provides_perms java "Bash(./gradlew:*)" "Bash(build-brief:*)" "Bash(gradle:*)" "Bash(java:*)" "Bash(javac:*)" "Bash(kotlin:*)" "Bash(kotlinc:*)" "Bash(mvn:*)"
want_host services.gradle.org  "Gradle distributions (wrapper download; 307-redirects to GitHub releases)"
want_host github.com           "Gradle distribution redirect target (gradle/gradle-distributions releases) + the build-brief release download (static-var/build-brief)"
want_host api.github.com       "GitHub release API for JDK/tool provisioning (Adoptium et al. resolve download URLs here; also the build-brief latest-release fallback)"
want_host release-assets.githubusercontent.com "GitHub release-asset CDN serving the Gradle distribution zip and the build-brief tarball (current host)"
want_host objects.githubusercontent.com "GitHub release-asset CDN (legacy host; still used for some assets)"
want_host bb.staticvar.dev     "build-brief's own install.sh — the fallback when the direct GitHub release download is blocked"
want_host downloads.gradle.org "Gradle direct-download host (legacy/non-wrapper distribution URLs)"
want_host repo.gradle.org      "Gradle tooling artifacts + the github-downloads-proxy that seeds the wrapper distribution (mirrors the GitHub release the wrapper's services.gradle.org URL 307-redirects to, which is often blocked)"
want_host central.sonatype.com "Maven Central artifacts"
want_host maven-central.storage-download.googleapis.com "Google's Maven Central mirror, which the Gradle init script resolves from before Central itself (see cooee_gradle_maven_mirror)"
# A private Maven cache, when the environment configures one (see cooee_gradle_maven_mirror). Its
# host is whatever COO_MAVEN_URL names; nothing here hard-codes one.
if [[ -n "${COO_MAVEN_URL:-}" ]]; then
  _cooee_cache_host="${COO_MAVEN_URL#*://}"; _cooee_cache_host="${_cooee_cache_host%%[/:]*}"
  [[ -n "$_cooee_cache_host" ]] && want_host "$_cooee_cache_host" "the private Maven cache COO_MAVEN_URL names: the Gradle init script tries its token-free <base>/cached view first, and with COO_MAVEN_USER/COO_MAVEN_TOKEN set also resolves Central, Google Maven and the plugin portal through it"
  unset _cooee_cache_host
fi
want_host api.foojay.io        "Java distro metadata for Gradle toolchains"
want_host mise-java.jdx.dev     "JDK download metadata for a JDK the box doesn't already have (api.adoptium.net is the fallback)"
want_host api.adoptium.net     "JDK/toolchain provisioning API; the fallback source for a missing Temurin JDK"
want_host cdn.azul.com         "Azul Zulu JDK builds for Gradle toolchain provisioning"
want_host download.java.net    "OpenJDK reference builds (a Gradle toolchain provisioning source)"
want_host jitpack.io           "dependencies published via JitPack"
# Amazon Corretto (another Gradle toolchain vendor) serves its JDK builds from
# a CloudFront distribution (*.cloudfront.net), which we can't pin to a concrete
# host for the IP firewall — allow *.cloudfront.net manually if you provision it.

# The JDK a Gradle project pins for its build — the toolchainVersion in the
# version file in the gradle directory (gradle/gradle-daemon-jvm.properties),
# the file Gradle's "Daemon JVM criteria" reads to decide which JDK the daemon
# must run on, e.g.
#   toolchainVersion=17
# yields 17. Empty when there is no such file, so the caller falls back to its
# own default. This is the JDK `./gradlew` would select, so matching it here
# means a param-less `java` provisions exactly what the build expects.
cooee_java_project_version() {
  local props=gradle/gradle-daemon-jvm.properties
  [[ -f "$props" ]] || return 0
  sed -n 's/^[[:space:]]*toolchainVersion[[:space:]]*=[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$props" | head -1
}

# The default JDK major set when the request names none: BOTH LTS majors this
# fleet builds against (17 and 21), plus any distinct toolchain major the project
# pins for its Gradle daemon. One per line, unsorted (the caller canonicalizes).
cooee_java_default_versions() {
  local detected; detected=$(cooee_java_project_version)
  printf '17\n21\n'
  [[ -n "$detected" ]] && printf '%s\n' "$detected"
  return 0   # the trailing [[ ]] must not leak a non-zero rc (pipefail-safe)
}

# The feature (major) version of the JDK at the given home, e.g. 17. Prefers the
# `release` file (no JVM start); falls back to `java -version`. Empty on failure.
cooee_jdk_major() {
  local home="$1" v=""
  [[ -x "$home/bin/java" ]] || return 0
  [[ -r "$home/release" ]] && \
    v=$(sed -n 's/^JAVA_VERSION="\([0-9][0-9]*\).*/\1/p' "$home/release" | head -1)
  [[ -n "$v" ]] || v=$("$home/bin/java" -version 2>&1 | sed -n 's/.*version "\([0-9][0-9]*\).*/\1/p' | head -1)
  printf '%s' "$v"
}

# Echo the JAVA_HOME of an already-installed JDK of the given feature major, or
# nothing (rc 1). Checks the active `java`, then the common toolchain locations
# Gradle also scans — so we don't reinstall a JDK the base image already ships.
cooee_jdk_home_for_major() {
  local major="$1" home cand
  if command -v java >/dev/null 2>&1; then
    home="$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")"
    [[ "$(cooee_jdk_major "$home")" == "$major" ]] && { printf '%s' "$home"; return 0; }
  fi
  for cand in "${JAVA_HOME:-/nonexistent}" "$HOME"/.jdks/* /usr/lib/jvm/* /opt/jdk* /opt/*jdk* "$HOME"/.sdkman/candidates/java/*; do
    [[ -x "$cand/bin/java" ]] || continue
    [[ "$(cooee_jdk_major "$cand")" == "$major" ]] && { printf '%s' "$cand"; return 0; }
  done
  return 1
}

cooee_jdk_home_any() {  # <major>
  local major="$1" h
  h=$(cooee_jdk_home_for_major "$major") && [[ -n "$h" ]] && { printf '%s' "$h"; return 0; }
  return 1
}

cooee_link_jdk_typical() {  # <java_home> <major>
  local home="$1" major="$2"
  [[ -x "$home/bin/java" ]] || return 0
  local jvmdir="${COOEE_JVM_LINK_DIR:-/usr/lib/jvm}"
  # Already in the conventional dir (base-image JDK)? Nothing to do.
  case "$home/" in "$jvmdir"/*) return 0 ;; esac
  local link="$jvmdir/temurin-$major"
  [[ "$(readlink -f "$link" 2>/dev/null)" == "$(readlink -f "$home" 2>/dev/null)" ]] && return 0
  mkdir -p "$jvmdir" 2>/dev/null || { warn "java: can't create $jvmdir; JDK $major not linked."; return 0; }
  [[ -w "$jvmdir" ]] || { warn "java: $jvmdir not writable; JDK $major not linked (needs root)."; return 0; }
  ln -sfn "$home" "$link" && ok "java: linked $link -> $home (Gradle toolchain auto-detection + guessable path)."
}

# Install a Temurin major straight from Adoptium, checksum-verified, for a box
# whose allowlist blocks mise-java.jdx.dev (the metadata host mise resolves JDKs
# through). Needs api.adoptium.net plus the GitHub release hosts mise itself
# already came from. Puts the JDK's bin on PATH, as cooee_install_tool does.
cooee_install_temurin_adoptium() {  # <major>
  local major="$1" os arch root="${XDG_DATA_HOME:-$HOME/.local/share}/coo-ee"
  case "$(uname -s)" in Linux) os=linux ;; Darwin) os=mac ;; *) return 1 ;; esac
  case "$(uname -m)" in x86_64) arch=x64 ;; aarch64|arm64) arch=aarch64 ;; *) return 1 ;; esac

  local tmp pkg url sum home dest="$root/temurin-$major"
  mkdir -p "$root" || return 1
  tmp=$(mktemp -d "$root/download.XXXXXX") || return 1
  if ! cooee_fetch "https://api.adoptium.net/v3/assets/latest/$major/hotspot?architecture=$arch&image_type=jdk&os=$os&vendor=eclipse" "$tmp/assets.json" 2; then
    rm -rf "$tmp"; return 1
  fi
  # Only the "package" object: macOS assets also carry an "installer" with its
  # own link and checksum. No jq, which a bare box may not have.
  pkg=$(sed -n '/"package"[[:space:]]*:/,/}/p' "$tmp/assets.json")
  url=$(sed -n 's/^[[:space:]]*"link"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' <<< "$pkg" | head -1)
  sum=$(sed -n 's/^[[:space:]]*"checksum"[[:space:]]*:[[:space:]]*"\([0-9a-f]*\)".*/\1/p' <<< "$pkg" | head -1)
  if [[ "$url" != https://* || -z "$sum" ]]; then
    warn "java: Adoptium lists no Temurin $major JDK for $os/$arch."
    rm -rf "$tmp"; return 1
  fi
  if ! { cooee_fetch "$url" "$tmp/jdk.tar.gz" && cooee_verify_sha256 "$tmp/jdk.tar.gz" "$sum" \
         && mkdir "$tmp/jdk" && tar xzf "$tmp/jdk.tar.gz" -C "$tmp/jdk" --strip-components=1; }; then
    rm -rf "$tmp"; return 1
  fi
  home="$tmp/jdk"; [[ "$os" == mac ]] && home+=/Contents/Home
  if [[ "$(cooee_jdk_major "$home")" != "$major" ]]; then
    warn "java: the Adoptium download is not a JDK $major."
    rm -rf "$tmp"; return 1
  fi
  if ! { rm -rf "$dest" && mv "$tmp/jdk" "$dest"; }; then rm -rf "$tmp"; return 1; fi
  rm -rf "$tmp"
  add_env PATH "$dest${home#"$tmp/jdk"}/bin:$PATH"
}

# Install one Temurin major and expose it as ~/.jdks/cooee-<major>.
cooee_install_jdk() {  # <major>
  local v="$1" home
  if ! cooee_install_tool "java@temurin-$v" java; then
    warn "java: couldn't install JDK $v through mise (is mise-java.jdx.dev allowed?); trying Adoptium."
    cooee_install_temurin_adoptium "$v" || return 1
  fi
  home=$(dirname "$(dirname "$(command -v java)")")
  [[ "$(cooee_jdk_major "$home")" == "$v" ]] || { warn "java: expected JDK $v at $home"; return 1; }
  mkdir -p "$HOME/.jdks" && ln -sfn "$home" "$HOME/.jdks/cooee-$v"
}

module_java() {
  # Requested JDK majors come from the request params (java[17,21]).
  local -a versions=("$@")

  # With no explicit param, default to BOTH LTS majors this fleet builds against
  # (17 and 21) plus any distinct toolchain major the project pins — a box that
  # ships only one of them makes half the builds fail. See cooee_java_default_versions.
  # A major nobody asked for by name (not requested, not pinned) is optional: see
  # the install loop below.
  local defaulted=0 pinned=""
  if (( ! ${#versions[@]} )); then
    defaulted=1
    pinned=$(cooee_java_project_version)
    mapfile -t versions < <(cooee_java_default_versions)
    log "java: no JDK requested; defaulting to 17 + 21 (plus any project-pinned toolchain)."
  fi

  # `broken` fails the module at the end, once every other JDK and the Gradle
  # setup has been done.
  local requested broken=0
  local -a majors=()
  for requested in "${versions[@]}"; do
    if [[ $requested =~ ^[0-9]+$ ]]; then majors+=("$requested")
    else cooee_error "java: invalid JDK major $requested"; broken=1; fi
  done
  (( ${#majors[@]} )) || die "java: no valid JDK major was requested."
  versions=("${majors[@]}")

  # Canonicalize: ascending + unique, so the lowest major stays first (it owns
  # java/javac + JAVA_HOME) and a project pinning 17/21 doesn't duplicate.
  mapfile -t versions < <(printf '%s\n' "${versions[@]}" | sort -un)

  local -a to_install=()
  local v home
  for v in "${versions[@]}"; do
    if [[ "${COOEE_FORCE:-0}" != 1 ]] && home=$(cooee_jdk_home_for_major "$v") && [[ -n "$home" ]]; then
      ok "java: JDK $v already present ($home); skipping install."
    else
      to_install+=("$v")
    fi
  done

  if (( ${#to_install[@]} )); then
    log "Installing missing Temurin JDK(s) (${to_install[*]}) locally..."
    for v in "${to_install[@]}"; do
      cooee_install_jdk "$v" && continue
      if (( ! defaulted )) || [[ "$v" == "$pinned" ]]; then
        cooee_error "java: couldn't install JDK $v. Allow mise-java.jdx.dev, or api.adoptium.net with github.com and release-assets.githubusercontent.com."
        broken=1; continue
      fi
      cooee_incomplete "java: couldn't install JDK $v, one of the defaults; continuing without it. Name the JDKs you need (e.g. java[21]) to choose, or allow mise-java.jdx.dev and re-run with COOEE_FORCE=1."
    done
    # Carry on with the majors the box really has; none at all is still a failure.
    local -a available=()
    for v in "${versions[@]}"; do
      cooee_jdk_home_for_major "$v" >/dev/null && available+=("$v")
    done
    (( ${#available[@]} )) || die "java: no JDK could be installed and none is present."
    versions=("${available[@]}")
  else
    ok "java: all required JDK(s) (${versions[*]}) already present; nothing to install."
  fi

  local jhome; jhome=$(cooee_jdk_home_for_major "${versions[0]}") || jhome=""
  if [[ -z "$jhome" ]]; then
    command -v java >/dev/null 2>&1 || die "java not on PATH after install."
    jhome="$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")"
  fi
  add_env JAVA_HOME "$jhome"
  add_env PATH "$jhome/bin:$PATH"

  local lv lh
  for lv in "${versions[@]}"; do
    if lh=$(cooee_jdk_home_any "$lv") && [[ -n "$lh" ]]; then
      cooee_link_jdk_typical "$lh" "$lv"
    else
      warn "java: couldn't locate JDK $lv on disk to link into /usr/lib/jvm; skipping."
    fi
  done

  # Cloud fixes (applied once — each sets JAVA_TOOL_OPTIONS, which every JVM
  # reads, so a single call covers all the JDKs): a downloaded JDK ignores the system
  # trust store, so teach the shared truststore the sandbox proxy CA (else Gradle
  # HTTPS fails with PKIX errors); route the JVM through the sandbox proxy (it
  # ignores http(s)_proxy) so the Gradle wrapper/daemon can reach
  # services.gradle.org et al.; and force a UTF-8 locale + JVM file encoding so
  # Gradle report paths with non-ASCII chars don't die under a C locale.
  cooee_trust_cas_in_jdk "$JAVA_HOME"
  cooee_jvm_proxy_opts
  cooee_jvm_utf8_opts
  # Pin the same flags through Gradle's own canonical channel (systemProp lines
  # in the user-dir gradle.properties). This is the channel that actually carries
  # them to a build: JAVA_TOOL_OPTIONS is shell-only now and is restored before
  # we exit.
  cooee_gradle_props_jvm_flags
  cooee_gradle_daemon_idletimeout
  # Before the prefetch, so the prefetch's own downloads already take the mirror
  # and ride out a 429.
  cooee_gradle_maven_mirror

  ok "java ready: $("$JAVA_HOME/bin/java" -version 2>&1 | head -1) (toolchains: ${versions[*]})"

  cooee_seed_gradle_wrapper
  cooee_build_brief_setup
  cooee_prefetch_gradle
  return "$broken"
}

# Cloud fix, the Gradle-native companion to the JAVA_TOOL_OPTIONS flags: pin
# every flag the cloud fixes added (see cooee_add_jvm_flag — proxy host/port +
# nonProxyHosts, the extra-CA truststore, file.encoding) as
#   systemProp.<name>=<value>
# lines in the *user-dir* gradle.properties ($GRADLE_USER_HOME/gradle.properties,
# default ~/.gradle/gradle.properties). Gradle sets each one as a system property
# of the build JVM (the daemon), which is what its HTTP client, TLS and dependency
# resolution read; it is the channel Gradle documents for a proxy and a
# truststore.
#
# Not org.gradle.jvmargs: a user-dir property REPLACES the project's own. A
# user-dir org.gradle.jvmargs therefore silently dropped every checkout's
# `-Xmx`/GC settings, leaving each daemon uncapped (a quarter of RAM): an agent
# box with a few checkouts ran out of memory on build daemons alone. An earlier
# version of this module wrote that line; cooee_gradle_props_retire_jvmargs
# takes its flags back off.
#
# This is the PRIMARY channel, not a backstop. JAVA_TOOL_OPTIONS is not
# forwarded to harness env files (see COOEE_ENV_SHELL_ONLY: harnesses replay
# those as unquoted shell, and a value with spaces and pipes turns into a spray
# of bogus commands on every command the agent runs) and is restored to its entry
# value before we exit. gradle.properties is parsed as properties, needs no
# environment inheritance, and reaches a daemon started by an IDE or a bare
# ./gradlew that never saw this shell.
#
# Merge-safe and idempotent: a property the user already set, as a systemProp
# line or as a -D flag on their own org.gradle.jvmargs, always wins. A line this
# function wrote itself is refreshed instead: the sandbox proxy takes a new port
# whenever the box is provisioned again, and a proxyPort kept from an earlier
# session points Gradle at a port nothing listens on (the daemon reads these
# lines, so the live JAVA_TOOL_OPTIONS cannot outvote them). What it wrote is
# recorded, line for line, in $GRADLE_USER_HOME/.coo-ee-gradle-props; a line
# there that the user has since edited no longer matches, and is theirs.
# Opt out entirely with COOEE_NO_GRADLE_PROPS=1.
cooee_gradle_props_jvm_flags() {
  if [[ "${COOEE_NO_GRADLE_PROPS:-0}" == 1 ]]; then
    log "java: skipping user-dir gradle.properties JVM-flag write (COOEE_NO_GRADLE_PROPS=1)."
    return 0
  fi
  [[ -n "${COOEE_JVM_FLAGS:-}" ]] || { log "java: no cloud JVM flags to pin in gradle.properties."; return 0; }

  local guh="${GRADLE_USER_HOME:-$HOME/.gradle}"
  local props="$guh/gradle.properties"
  mkdir -p "$guh" 2>/dev/null || {
    warn "java: can't create $guh; skipping user-dir gradle.properties JVM-flag write."; return 0; }

  cooee_gradle_props_retire_jvmargs "$props"
  cooee_props_end_line "$props"

  # A -D flag the user put on their own org.gradle.jvmargs still counts as set.
  local jvmargs=""
  [[ -f "$props" ]] && { jvmargs=$(grep -E '^[[:space:]]*org\.gradle\.jvmargs[[:space:]]*=' "$props" | head -1) || true; }

  # The lines an earlier run wrote. A box provisioned before this record existed
  # has none: there, a proxy line naming this session's proxy host is taken to be
  # ours (a user pinning their own proxy names another host).
  local record="$guh/.coo-ee-gradle-props" had_record=0
  [[ -f "$record" ]] && had_record=1
  # Per protocol: the http.* lines (nonProxyHosts included) go by the http
  # proxyHost, the https.* lines by the https one.
  local flag new_http="" new_https="" old_http="" old_https=""
  for flag in $COOEE_JVM_FLAGS; do
    case "$flag" in
      -Dhttp.proxyHost=*) new_http="${flag#*=}" ;;
      -Dhttps.proxyHost=*) new_https="${flag#*=}" ;;
    esac
  done
  if (( ! had_record )) && [[ -f "$props" ]]; then
    old_http=$(sed -nE 's/^[[:space:]]*systemProp\.http\.proxyHost[[:space:]]*=[[:space:]]*//p' "$props" | head -1) || true
    old_https=$(sed -nE 's/^[[:space:]]*systemProp\.https\.proxyHost[[:space:]]*=[[:space:]]*//p' "$props" | head -1) || true
  fi

  local -a added=() updated=() owned=()
  local kv key line existing mine
  for flag in $COOEE_JVM_FLAGS; do
    if [[ "$flag" != -D*=* ]]; then
      warn "java: $flag is not a system property; not pinning it in $props."
      continue
    fi
    kv="${flag#-D}"; key="${kv%%=*}"; line="systemProp.$kv"
    [[ "$jvmargs" == *"-D$key="* ]] && continue
    existing=""
    [[ -f "$props" ]] && { existing=$(grep -E "^[[:space:]]*systemProp\.${key//./\\.}[[:space:]]*=" "$props" | head -1) || true; }
    if [[ -z "$existing" ]]; then
      printf '%s\n' "$line" >> "$props" || {
        warn "java: couldn't write $props; skipping user-dir gradle.properties JVM-flag write."; return 0; }
      added+=("$line"); owned+=("$line")
      continue
    fi
    # Ours only if an earlier run recorded it, or (on a box from before the
    # record) it is a proxy line naming this session's proxy host for its
    # protocol. A user's line that merely matches today's value stays theirs.
    mine=0
    if (( had_record )); then
      grep -qxF -- "$existing" "$record" && mine=1
    elif [[ " $COOEE_SESSION_JVM_PROPS " == *" $key "* ]]; then
      if [[ "$key" == https.* ]]; then
        [[ -n "$old_https" && "$old_https" == "$new_https" ]] && mine=1
      else
        [[ -n "$old_http" && "$old_http" == "$new_http" ]] && mine=1
      fi
    fi
    (( mine )) || continue
    if [[ "$existing" == "$line" ]]; then owned+=("$line"); continue; fi
    if cooee_props_replace_line "$props" "systemProp.$key" "$line"; then
      updated+=("$line"); owned+=("$line")
    else
      warn "java: couldn't update $props; leaving $existing."
    fi
  done
  if (( ${#owned[@]} )); then
    printf '%s\n' "${owned[@]}" > "$record" 2>/dev/null || warn "java: couldn't write $record."
  else
    rm -f "$record"
  fi
  (( ${#added[@]} )) && ok "java: set ${added[*]} in $props."
  (( ${#updated[@]} )) && ok "java: refreshed ${updated[*]} in $props (an earlier session's value)."
  (( ${#added[@]} + ${#updated[@]} )) || log "java: $props already carries every cloud JVM flag; leaving it as-is."
  return 0
}

# The flags that describe this session's sandbox proxy, not a choice: an
# earlier session's value for one of these is stale, never a preference.
COOEE_SESSION_JVM_PROPS="http.proxyHost http.proxyPort https.proxyHost https.proxyPort http.nonProxyHosts"

# Replace the first <key>=… line of a properties file with <line>, in place
# (keeping the file's mode). The key is matched literally: values carry `|` and `*`.
cooee_props_replace_line() {  # <props file> <key> <line>
  local tmp; tmp=$(mktemp "${TMPDIR:-/tmp}/cooee-gradle-props.XXXXXX") || return 1
  if KEY="$2" LINE="$3" awk '
      BEGIN { k = ENVIRON["KEY"] }
      !done {
        s = $0; sub(/^[[:space:]]+/, "", s)
        if (index(s, k) == 1 && substr(s, length(k) + 1) ~ /^[[:space:]]*=/) { print ENVIRON["LINE"]; done = 1; next }
      }
      { print }' "$1" > "$tmp" && cat "$tmp" > "$1"; then
    rm -f "$tmp"; return 0
  fi
  rm -f "$tmp"; return 1
}

# Undo what earlier versions of cooee_gradle_props_jvm_flags wrote: the cloud
# flags on a user-dir org.gradle.jvmargs, which replaced every project's own JVM
# args. A line holding only cloud flags (one an earlier run created) is removed,
# so each checkout's org.gradle.jvmargs applies again; on a line the user wrote,
# only the flags exactly as this run would write them are taken off, and the
# user's own arguments stay (their line is their choice).
cooee_gradle_props_retire_jvmargs() {  # <props file>
  local props="$1"
  [[ -f "$props" ]] || return 0
  local line
  # `|| true`: no match is the common case, and this runs under errexit + pipefail.
  line=$(grep -E '^[[:space:]]*org\.gradle\.jvmargs[[:space:]]*=' "$props" | head -1) || true
  [[ -n "$line" ]] || return 0

  local -a ours=() kept=()
  local flag token
  for flag in $COOEE_JVM_FLAGS; do ours+=("$flag"); done
  # The keys the cloud fixes manage: a stale value (a proxy port from an earlier
  # session) on a line of nothing but these is still ours.
  local keys=" "
  for flag in "${ours[@]}"; do [[ "$flag" == -D*=* ]] && keys+="${flag%%=*} "; done

  local only_ours=1 removed=0 mine
  for token in ${line#*=}; do
    mine=0
    for flag in "${ours[@]}"; do [[ "$token" == "$flag" ]] && { mine=1; break; }; done
    if (( mine )); then
      removed=1
    else
      kept+=("$token")
      [[ "$token" == -D*=* && "$keys" == *" ${token%%=*} "* ]] || only_ours=0
    fi
  done
  # The user's own line, with none of this run's flags on it: theirs, untouched.
  (( only_ours || removed )) || return 0

  local tmp; tmp=$(mktemp "${TMPDIR:-/tmp}/cooee-gradle-props.XXXXXX") || {
    warn "java: couldn't stage a gradle.properties edit; leaving org.gradle.jvmargs in $props."; return 0; }
  if (( only_ours )); then
    { grep -vE '^[[:space:]]*org\.gradle\.jvmargs[[:space:]]*=' "$props" || true; } > "$tmp"
  else
    local replacement="org.gradle.jvmargs=${kept[*]}"
    awk -v repl="$replacement" '
      !done && /^[[:space:]]*org\.gradle\.jvmargs[[:space:]]*=/ { print repl; done = 1; next }
      { print }' "$props" > "$tmp"
  fi
  if mv -f "$tmp" "$props"; then
    if (( only_ours )); then
      ok "java: removed the cloud org.gradle.jvmargs line from $props (each project's own JVM args apply again)."
    else
      ok "java: took the cloud flags off your org.gradle.jvmargs in $props (they are systemProp lines now)."
    fi
  else
    warn "java: couldn't update $props; leaving org.gradle.jvmargs as it is."; rm -f "$tmp"
  fi
}

# Cloud fix: stop idle Gradle daemons after 15 minutes instead of Gradle's 3
# hours. An agent box works across several checkouts, and each Gradle version
# and each JVM-args shape starts a daemon of its own (plus a Kotlin daemon), so
# idle daemons from a repository the agent has moved on from hold gigabytes
# until the box runs out of memory. Only in an agent sandbox (a detected
# provider) by default; COOEE_GRADLE_DAEMON_IDLE_MS sets the timeout anywhere,
# and 0 turns this off. A value already in gradle.properties wins.
cooee_gradle_daemon_idletimeout() {
  if [[ "${COOEE_NO_GRADLE_PROPS:-0}" == 1 ]]; then
    log "java: skipping the Gradle daemon idle timeout (COOEE_NO_GRADLE_PROPS=1)."
    return 0
  fi
  local ms="${COOEE_GRADLE_DAEMON_IDLE_MS:-}"
  if [[ -z "$ms" ]]; then
    [[ "${COOEE_PROVIDER:-unknown}" != unknown ]] || {
      log "java: not in an agent sandbox; leaving Gradle's daemon idle timeout at its default."; return 0; }
    ms=900000
  fi
  [[ "$ms" == 0 ]] && { log "java: Gradle daemon idle timeout left alone (COOEE_GRADLE_DAEMON_IDLE_MS=0)."; return 0; }
  [[ "$ms" =~ ^[0-9]+$ ]] || { warn "java: COOEE_GRADLE_DAEMON_IDLE_MS=$ms is not a number of milliseconds; ignoring it."; return 0; }

  local guh="${GRADLE_USER_HOME:-$HOME/.gradle}"
  local props="$guh/gradle.properties"
  mkdir -p "$guh" 2>/dev/null || { warn "java: can't create $guh; leaving the daemon idle timeout alone."; return 0; }
  if [[ -f "$props" ]] && grep -qE '^[[:space:]]*org\.gradle\.daemon\.idletimeout[[:space:]]*=' "$props"; then
    log "java: $props already sets org.gradle.daemon.idletimeout; leaving it as-is."
    return 0
  fi
  cooee_props_end_line "$props"
  if printf 'org.gradle.daemon.idletimeout=%s\n' "$ms" >> "$props"; then
    ok "java: set org.gradle.daemon.idletimeout=$ms in $props (idle daemons stop after $((ms / 60000)) min)."
  else
    warn "java: couldn't write $props; leaving the daemon idle timeout alone."
  fi
}

# A properties file that doesn't end in a newline would have the next appended
# line glued onto its last value (`org.gradle.jvmargs=-Xmx4gsystemProp.…`, which
# stops the daemon starting). End it with one before appending.
cooee_props_end_line() {  # <props file>
  [[ -s "$1" && -n "$(tail -c 1 "$1")" ]] || return 0
  printf '\n' >> "$1" || true
}

# Fast-path companion to the two above: a box the SessionStart hook re-runs takes
# the fast path and never reaches module_java, so a box provisioned by an earlier
# version would keep the user-dir org.gradle.jvmargs that overrides every
# project's heap. Works out the cloud flags without side effects (the truststore
# an earlier run made, this session's proxy, UTF-8), then pins them and the idle
# timeout exactly as a full run does.
cooee_gradle_props_fastpath() {
  local -a flags=()
  [[ -f "$HOME/.config/coo-ee/cacerts" ]] && flags+=("-Djavax.net.ssl.trustStore=$HOME/.config/coo-ee/cacerts")
  local proxy
  proxy="$(cooee_jvm_proxy_flags)" && [[ -n "$proxy" ]] && flags+=("$proxy")
  flags+=("-Dfile.encoding=UTF-8")
  COOEE_JVM_FLAGS="${flags[*]}" cooee_gradle_props_jvm_flags
  cooee_gradle_daemon_idletimeout
}

# Cloud fix: Maven Central answers HTTP 429 to cloud sessions. They leave through a
# handful of shared egress IPs, Central's rate limit counts per IP, and every new
# session starts with an empty dependency cache — so the limit is hit by the fleet,
# not by any one build. Two changes, both in the Gradle user home so they reach
# every checkout on the box without touching any repository:
#
#   * $GRADLE_USER_HOME/init.d/cooee-maven-mirror.init.gradle puts Google's
#     Central mirror (maven-central.storage-download.googleapis.com, a GCS copy of
#     Central with far more headroom) in front of each repository handler that
#     declares Central — settings plugin/dependency repositories, buildscript and
#     project repositories alike. Central itself stays in place behind it, so an
#     artifact published minutes ago and not yet mirrored still resolves. A
#     handler that never declares Central gains no repository, so a
#     FAIL_ON_PROJECT_REPOS build is unaffected.
#   * The same script keeps Google Maven's groups (androidx, com.android, Play
#     services, Material, Firebase) off Central, its mirror and the plugin portal
#     whenever the build also declares Google Maven. The portal proxies to
#     Central, so a build that lists gradlePluginPortal() before google() would
#     otherwise send AGP's own dependencies there first — and a 429 is a failure,
#     not the 404 that would have moved on to Google. `androidx` (on Google Maven
#     alone) is kept off them even without Google Maven declared.
#   * A private Maven cache, when the environment configures one. The script reads
#     COO_MAVEN_URL (the cache's base URL), COO_MAVEN_USER and COO_MAVEN_TOKEN when
#     Gradle runs, not when this module provisions, so a variable set later (or only
#     in CI) still applies, and its secret is never written to disk. With all three
#     set, the build's own Central, Google Maven and plugin-portal repositories
#     resolve through <base>/central, <base>/google and <base>/gradle-plugins with
#     those credentials, keeping their place and content filters; the GCS mirror is
#     not added, since the cache already absorbs Central's rate limit. Other
#     repositories (jitpack, …) stay direct. With any of the three unset, the build
#     is exactly as above.
#   * The cache's token-free view, <COO_MAVEN_URL>/cached, which needs COO_MAVEN_URL
#     alone. It answers only with files the cache already stores, or 404 — never a
#     fetch, never a 5xx, a POM only beside its jar, never maven-metadata.xml — and
#     Gradle moves on to its next repository on a 404 (it fails on a 5xx, a hang,
#     or a POM whose jar 404s). So it goes in front of every handler that declares
#     Central, Google Maven or the plugin portal, ahead of the GCS mirror and of
#     the token routing, and can only help: whatever these builds already use is
#     served from the cache's disk, everything else falls through. It is added
#     only after a 3s probe sees it answer, once per build. COO_MAVEN_CACHED=false
#     turns it off.
#   * Modules the cache won't serve, COOEE_MAVEN_CACHE_BYPASS (group:module, comma
#     separated; default the 220 MB Kotlin/Native toolchain), skip it. The cache
#     answers their POM but 404s the artifact, and Gradle never asks a second
#     repository for an artifact once one has answered for the module, so the
#     build fails rather than falling through. They are excluded from every
#     repository the cache took over and resolve from the GCS mirror instead,
#     through a repository that serves nothing else.
#   * systemProp.org.gradle.internal.network.retry.* in the user-dir
#     gradle.properties. Gradle already retries a 429 as transient, but only 3
#     attempts from a 1s backoff — gone before the window resets. 6 attempts from
#     2s (doubling) waits about a minute in all.
#
# Opt out with COOEE_NO_MAVEN_MIRROR=1 (an existing init script is retired; the
# retry settings still apply). The init script also honours COOEE_NO_GRADLE_INIT=1,
# and COOEE_NO_GRADLE_PROPS=1 turns off both, like every Gradle-user-home write.
COOEE_MAVEN_MIRROR_URL="${COOEE_MAVEN_MIRROR_URL:-https://maven-central.storage-download.googleapis.com/maven2/}"
COOEE_GRADLE_MIRROR_INIT_FILE="cooee-maven-mirror.init.gradle"
COOEE_MAVEN_CACHE_BYPASS="${COOEE_MAVEN_CACHE_BYPASS-org.jetbrains.kotlin:kotlin-native-prebuilt}"

cooee_gradle_maven_mirror() {
  if [[ "${COOEE_NO_GRADLE_PROPS:-0}" == 1 ]]; then
    log "java: skipping the Maven Central mirror and retry settings (COOEE_NO_GRADLE_PROPS=1)."
    return 0
  fi
  local guh="${GRADLE_USER_HOME:-$HOME/.gradle}"
  local file="$guh/init.d/$COOEE_GRADLE_MIRROR_INIT_FILE"
  cooee_gradle_props_network_retry "$guh/gradle.properties"

  if [[ "${COOEE_NO_MAVEN_MIRROR:-0}" == 1 || "${COOEE_NO_GRADLE_INIT:-0}" == 1 ]]; then
    # An init script from an earlier run would keep applying; retire it.
    [[ -e "$file" ]] && { rm -f "$file" && log "java: retired the Maven Central mirror init script ($file)."; }
    log "java: skipping the Maven Central mirror (COOEE_NO_MAVEN_MIRROR/COOEE_NO_GRADLE_INIT=1)."
    return 0
  fi

  mkdir -p "$guh/init.d" 2>/dev/null || {
    warn "java: can't create $guh/init.d; builds will resolve straight from Maven Central."; return 0; }
  # group:module entries as a Groovy list literal; anything else is dropped.
  local bypass="" entry
  for entry in ${COOEE_MAVEN_CACHE_BYPASS//,/ }; do
    [[ "$entry" =~ ^[A-Za-z0-9._-]+:[A-Za-z0-9._-]+$ ]] || {
      warn "java: ignoring COOEE_MAVEN_CACHE_BYPASS entry '$entry' (want group:module)."; continue; }
    bypass+="${bypass:+, }'$entry'"
  done
  local tmp; tmp=$(mktemp "${TMPDIR:-/tmp}/cooee-gradle-mirror.XXXXXX") || {
    warn "java: couldn't stage $file; leaving it unchanged."; return 0; }

  # Groovy, applied to every build (and every included build) in this Gradle user
  # home. whenObjectAdded rather than one pass after settings: plugin repositories
  # are used before the settings script finishes, and a project's repositories
  # block runs after any hook placed ahead of it. Repositories already present when
  # a handler is wired (added by an init script passed with -I, which runs before
  # init.d) are handled once up front.
  cat > "$tmp" <<EOF
// Generated by coo.ee/env — do not edit; regenerated on each provision.
//
// Resolves from Google's Maven Central mirror before Central itself, wherever a
// build declares Central. Cloud sessions share a few egress IPs and Central rate-
// limits per IP (HTTP 429); the mirror has far more headroom. Central stays in
// place behind it for anything published too recently to be mirrored yet.
def mirrorUrl = '${COOEE_MAVEN_MIRROR_URL}'
def mirrorName = 'CooeeMavenCentralMirror'
def centralHosts = ['repo.maven.apache.org', 'repo1.maven.org'] as Set
def googleHosts = ['dl.google.com', 'maven.google.com'] as Set
// Only ever on Google Maven: never worth a round trip anywhere else.
def googleOnly = ['androidx']
// Served by Google Maven, with at most stale copies elsewhere. Kept off the
// portal, Central and the mirror only when the same build also declares Google
// Maven, so a lookup a 429 would fail never leaves for a host that would 404 it.
def googleHosted = ['androidx', 'com.android', 'com.google.android.gms',
                    'com.google.android.material', 'com.google.firebase']
// What the cache's Google Maven view is asked for.
def googleGroups = ['androidx', 'com.android', 'com.google']

// A private Maven cache, configured by the environment at build time: COO_MAVEN_URL (its base URL),
// COO_MAVEN_USER and COO_MAVEN_TOKEN. Only with all three set do the build's own Central, Google
// Maven and plugin-portal repositories resolve through it, each keeping its place and content
// filters; no host is named here, and nothing changes when any of them is unset.
def envOf = { n -> (System.getenv(n) ?: '').trim() }
def cacheBase = envOf('COO_MAVEN_URL').replaceAll('/+\$', '')
def cacheUser = envOf('COO_MAVEN_USER')
def cacheToken = envOf('COO_MAVEN_TOKEN')
def cacheOn = cacheBase && cacheUser && cacheToken
def cachePaths = ['repo.maven.apache.org': 'central', 'repo1.maven.org': 'central',
                  'dl.google.com': 'google', 'maven.google.com': 'google',
                  'plugins.gradle.org': 'gradle-plugins']
// Modules the cache won't serve (it answers their POM but 404s the artifact, and Gradle never tries
// another repository for an artifact once one has answered for the module). They skip every
// repository the cache took over and resolve from the GCS mirror, through a repository that serves
// nothing else.
def cacheBypass = [${bypass}]
def bypassName = 'CooeeMavenCacheBypass'
// The upstream host of each repository the cache took over, so the rules below still see what it is.
def upstream = new IdentityHashMap()
def hostOf = { r -> upstream.containsKey(r) ? upstream[r] :
  ((r instanceof MavenArtifactRepository && r.url != null) ? r.url.host : null) }
def route = { r ->
  if (!cacheOn || upstream.containsKey(r) || !(r instanceof MavenArtifactRepository) || r.url == null) return
  def path = cachePaths[r.url.host]
  if (path == null) return
  upstream[r] = r.url.host
  r.url = "\${cacheBase}/\${path}"
  r.credentials { c -> c.username = cacheUser; c.password = cacheToken }
  r.content { c -> cacheBypass.each { m -> def (g, n) = m.tokenize(':'); c.excludeModule(g, n) } }
}
def addBypass = { RepositoryHandler repos ->
  if (cacheBypass.isEmpty() || repos.findByName(bypassName) != null) return
  repos.maven { b ->
    b.name = bypassName
    b.url = mirrorUrl
    b.content { c -> cacheBypass.each { m -> def (g, n) = m.tokenize(':'); c.includeModule(g, n) } }
  }
}
// The cache's token-free view, <COO_MAVEN_URL>/cached: what it already stores, answered only with
// stored files or 404s (never a fetch, never a 5xx), a POM only beside its jar and never
// maven-metadata.xml. Gradle falls through to the next repository on a 404, so it goes in front of
// each handler that declares Central, Google Maven or the plugin portal and can only help. Needs only
// COO_MAVEN_URL, no token; added once a 3s probe sees it answer (once per build), so an unreachable or
// hanging host costs at most the probe. COO_MAVEN_CACHED=false turns it off.
def cachedBase = cacheBase ? "\${cacheBase}/cached" : ''
def cachedOff = envOf('COO_MAVEN_CACHED').toLowerCase() in ['0', 'false', 'off', 'no']
def cachedPrefix = 'CooMavenCached-'
def rootGradle = gradle
while (rootGradle.parent != null) rootGradle = rootGradle.parent
def cachedUsable = {
  if (!cachedBase || cachedOff || gradle.startParameter.offline) return false
  def extra = rootGradle.extensions.extraProperties
  if (!extra.has('cooeeMavenCachedUsable')) {
    def usable = false
    try {
      def c = new URL("\${cachedBase}/central/ee/schimke/coo-probe/0/coo-probe-0.pom").openConnection()
      c.requestMethod = 'HEAD'
      c.connectTimeout = 3000
      c.readTimeout = 3000
      c.instanceFollowRedirects = false
      usable = c.responseCode == 404
    } catch (Throwable t) {
      org.gradle.api.logging.Logging.getLogger('coo.ee/env').info("coo.ee/env: \${cachedBase} unreachable: \${t}")
    }
    extra.set('cooeeMavenCachedUsable', usable)
  }
  extra.get('cooeeMavenCachedUsable')
}
def isCached = { r -> r instanceof MavenArtifactRepository && r.name.startsWith(cachedPrefix) }
def addCached = { RepositoryHandler repos, String path ->
  if (repos.findByName(cachedPrefix + path) != null || !cachedUsable()) return
  def c = repos.maven { m ->
    m.name = cachedPrefix + path
    m.url = "\${cachedBase}/\${path}"
    if (cachedBase.startsWith('http:')) m.allowInsecureProtocol = true
    m.mavenContent { mc ->
      mc.releasesOnly()
      if (path == 'google') googleGroups.each { g -> mc.includeGroupAndSubgroups(g) }
      if (path != 'google') googleOnly.each { g -> mc.excludeGroupAndSubgroups(g) }
      cacheBypass.each { mm -> def (g, n) = mm.tokenize(':'); mc.excludeModule(g, n) }
    }
  }
  repos.remove(c)
  repos.addFirst(c)
}
// Ahead of everything, the GCS mirror included, whenever either is added.
def frontCached = { RepositoryHandler repos ->
  repos.findAll { r -> isCached(r) }.reverse().each { c -> repos.remove(c); repos.addFirst(c) }
}
def isMirror = { r -> r instanceof MavenArtifactRepository && r.name == mirrorName }
def isCentral = { r -> !isMirror(r) && centralHosts.contains(hostOf(r)) }
def isGoogle = { r -> googleHosts.contains(hostOf(r)) }
// The plugin portal proxies non-plugin artifacts to Central, 429s included.
def isFallThrough = { r -> isMirror(r) || isCentral(r) || hostOf(r) == 'plugins.gradle.org' }
def exclude = { r, groups -> r.content { c -> groups.each { g -> c.excludeGroupAndSubgroups(g) } } }

// Repositories already in the handler count too: an init script passed with -I (the compose-preview
// CLI's, for one) runs before init.d and can add Central to a project's buildscript first.
def wire = { RepositoryHandler repos ->
  def handleOne = { r ->
    try {
      if (isGoogle(r)) {
        repos.toList().each { o -> if (isFallThrough(o)) exclude(o, googleHosted) }
        route(r)
        return
      }
      if (!isFallThrough(r)) return
      exclude(r, repos.any { o -> isGoogle(o) } ? googleHosted : googleOnly)
      route(r)
      if (upstream.containsKey(r)) addBypass(repos)
      if (cacheOn || !isCentral(r) || repos.findByName(mirrorName) != null) return
      def m = repos.maven { name = mirrorName; url = mirrorUrl }
      repos.remove(m)
      repos.addFirst(m)
    } catch (Throwable t) {
      // A build that resolves straight from Central beats one that won't configure.
      org.gradle.api.logging.Logging.getLogger('coo.ee/env').info("coo.ee/env: Maven mirror not applied: \${t}")
    }
  }
  def handle = { r ->
    // The upstream this repository stands for, read before handleOne routes it through the cache.
    def cachedPath = isCached(r) ? null : cachePaths[hostOf(r)]
    handleOne(r)
    if (cachedPath == null) return
    try {
      addCached(repos, cachedPath)
      frontCached(repos)
    } catch (Throwable t) {
      org.gradle.api.logging.Logging.getLogger('coo.ee/env').info("coo.ee/env: cached view not applied: \${t}")
    }
  }
  // Listen before handling the existing ones, so a mirror added for one of them is handled too.
  def existing = repos.toList()
  repos.whenObjectAdded(handle)
  existing.each(handle)
}

beforeSettings { s ->
  wire(s.buildscript.repositories)
  wire(s.pluginManagement.repositories)
  wire(s.dependencyResolutionManagement.repositories)
}
allprojects { p ->
  wire(p.buildscript.repositories)
  wire(p.repositories)
}
EOF

  if mv -f "$tmp" "$file"; then
    ok "java: Gradle resolves from Google's Maven Central mirror first, Central second ($file)."
  else
    warn "java: couldn't write $file; builds will resolve straight from Maven Central."
    rm -f "$tmp"
  fi
}

# Add Gradle's network-retry system properties to the user-dir gradle.properties
# unless the key is already there — a value the user chose wins, and a re-run adds
# nothing.
cooee_gradle_props_network_retry() {  # <props file>
  local props="$1" kv key
  local -a added=()
  mkdir -p "$(dirname "$props")" 2>/dev/null || {
    warn "java: can't create $(dirname "$props"); leaving Gradle's network retries at their defaults."; return 0; }
  cooee_props_end_line "$props"
  for kv in \
    "systemProp.org.gradle.internal.network.retry.max.attempts=${COOEE_GRADLE_RETRY_ATTEMPTS:-6}" \
    "systemProp.org.gradle.internal.network.retry.initial.backOff=${COOEE_GRADLE_RETRY_BACKOFF_MS:-2000}"; do
    key="${kv%%=*}"
    [[ -f "$props" ]] && grep -qE "^[[:space:]]*${key//./\\.}[[:space:]]*=" "$props" && continue
    printf '%s\n' "$kv" >> "$props" || {
      warn "java: couldn't write $props; leaving Gradle's network retries at their defaults."; return 0; }
    added+=("$kv")
  done
  if (( ${#added[@]} )); then
    ok "java: set ${added[*]} in $props."
  else
    log "java: $props already sets Gradle's network retries; leaving them as-is."
  fi
}

# Seed the Gradle wrapper distributions into the wrapper cache from an
# allowlisted mirror, so the first `./gradlew` never has to fetch one over a path
# the sandbox blocks — for EVERY checkout in the workspace, not just the one
# project dir.
#
# The problem: a wrapper's distributionUrl points at services.gradle.org, which
# 307-redirects to a GitHub release
# (github.com/gradle/gradle-distributions/releases/…). Cloud sandboxes routinely
# block github.com's release assets, so the very first `./gradlew` dies fetching
# the distribution — before the build even starts, and before any host we
# allowlist for the *build* matters.
#
# The multi-checkout wrinkle: a session often has several repos checked out side
# by side (the workspace root, i.e. the parent of the project dir), and they can
# pin *different* Gradle versions in their own gradle/wrapper/gradle-wrapper.properties.
# Seeding only cooee_project_dir's wrapper covers one version; the other
# checkouts' first `./gradlew` still dies on the blocked redirect. So we discover
# every wrapper across the local checkouts, dedup by distributionUrl, and seed
# each distinct version.
#
# The fix: repo.gradle.org's github-downloads-proxy serves the identical bytes
# (it proxies the same GitHub release server-side) and is a normal Gradle host
# we already allow. So we fetch the distribution from there, checksum-verify it,
# and drop the zip into $GRADLE_USER_HOME/wrapper/dists exactly where the wrapper
# looks for it — Gradle then unpacks + re-verifies + marks it ready itself on the
# first invocation, with no network. No repo changes: the wrapper properties are
# read, never written.
#
# No-op when there is no wrapper anywhere, when a distribution is already cached
# (warm box / prior run), or when a distributionUrl isn't the services.gradle.org
# default (a custom/self-hosted URL is the project's own call). Best-effort: any
# failure warns and leaves that download to Gradle — it never fails provisioning.
# Runs regardless of COOEE_NO_DEPS, since it's about `./gradlew` working at all,
# not about warming dependencies.
cooee_seed_gradle_wrapper() {
  local -A seen=()
  local props url seeded=0
  while IFS= read -r props; do
    [[ -n "$props" ]] || continue
    url=$(cooee_gradle_distribution_url "$props")
    [[ -n "$url" ]] || continue
    # Same distribution pinned by more than one checkout — seed it once.
    [[ -n "${seen[$url]:-}" ]] && continue
    seen[$url]=1
    cooee_seed_one_gradle_wrapper "$props" "$url"
    seeded=$((seeded + 1))
  done < <(cooee_gradle_wrapper_props)
  (( seeded )) || log "java: no Gradle wrapper found in the local checkouts; nothing to seed."
}

# Every gradle-wrapper.properties across the local checkouts. Repos are typically
# checked out side by side under the workspace root (the parent of the project
# dir); each can pin its own Gradle version. Override the search root with
# COOEE_CHECKOUTS_DIR. Bounded depth keeps the scan cheap and still catches both a
# repo-root wrapper and a nested build's wrapper (e.g. <repo>/android/gradle/…).
cooee_gradle_wrapper_props() {
  local root; root="$(cooee_workspace_root)"   # parent holding the side-by-side checkouts
  [[ -d "$root" ]] || return 0
  find "$root" -maxdepth 5 -type f \
    -path '*/gradle/wrapper/gradle-wrapper.properties' 2>/dev/null | sort
}

# A property value from a gradle-wrapper.properties, unescaping the properties-file
# '\:' -> ':' and stripping any trailing CR. Empty output when absent.
cooee_gradle_prop() {
  local props="$1" key="$2" v
  [[ -f "$props" ]] || return 0
  v=$(sed -n "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*//p" "$props" | head -1)
  v="${v%$'\r'}"; v="${v//\\:/:}"
  printf '%s' "$v"
}

# distributionUrl from a gradle-wrapper.properties (see cooee_gradle_prop).
cooee_gradle_distribution_url() { cooee_gradle_prop "$1" distributionUrl; }

# Resolve a wrapper store-base keyword (GRADLE_USER_HOME | PROJECT) to a path.
# PROJECT is the build root (the dir holding gradle/wrapper/…); the default and
# any unknown value map to GRADLE_USER_HOME (~/.gradle).
cooee_gradle_store_base() {
  local base="$1" repo="$2"
  case "$base" in
    PROJECT) printf '%s' "$repo" ;;
    *)       printf '%s' "${GRADLE_USER_HOME:-$HOME/.gradle}" ;;
  esac
}

# The wrapper cache dir where Gradle looks for a distribution's downloaded zip:
# <store>/<zipStorePath>/<distname>/<hash>, hash = base36(md5(url)). The zip AND
# the `.ok` marker Gradle writes both live in the zip store (zipStoreBase /
# zipStorePath), not the distribution dir (distributionBase / distributionPath) —
# so honor those rather than assuming the GRADLE_USER_HOME / wrapper/dists
# defaults. A wrapper pinning zipStoreBase=PROJECT or a custom zipStorePath would
# otherwise get the seed placed where Gradle never looks, and it would still fall
# back to the blocked services.gradle.org download. Args: props, url, repo (the
# build root holding gradle/wrapper/…). Empty output + rc 1 if the hash can't be
# computed (no md5 tool).
cooee_gradle_zip_dest() {
  local props="$1" url="$2" repo="$3"
  local zipname="${url##*/}" distname hash zbase zpath store
  distname="${zipname%.zip}"
  hash=$(cooee_gradle_wrapper_hash "$url") || return 1
  zbase=$(cooee_gradle_prop "$props" zipStoreBase); zbase="${zbase:-GRADLE_USER_HOME}"
  zpath=$(cooee_gradle_prop "$props" zipStorePath); zpath="${zpath:-wrapper/dists}"
  store=$(cooee_gradle_store_base "$zbase" "$repo")
  printf '%s/%s/%s/%s' "$store" "$zpath" "$distname" "$hash"
}

# Seed one wrapper's distribution (props file + its already-extracted distributionUrl)
# into the wrapper cache. See cooee_seed_gradle_wrapper for the rationale.
cooee_seed_one_gradle_wrapper() {
  local props="$1" url="$2"
  local repo="${props%/gradle/wrapper/gradle-wrapper.properties}"

  # Only handle the stock services.gradle.org distribution — the one whose GitHub
  # redirect is what gets blocked. A custom distributionUrl is left untouched.
  case "$url" in
    https://services.gradle.org/distributions/*.zip) : ;;
    *) log "java: $repo wrapper distributionUrl isn't the services.gradle.org default ($url); leaving the wrapper download to Gradle."; return 0 ;;
  esac

  local zipname="${url##*/}"                 # gradle-9.6.1-bin.zip
  local distname="${zipname%.zip}"           # gradle-9.6.1-bin
  local ver="${distname#gradle-}"            # 9.6.1-bin
  ver="${ver%-bin}"; ver="${ver%-all}"       # 9.6.1

  # The wrapper cache dir where Gradle looks for the downloaded zip, honoring the
  # wrapper's zipStoreBase/zipStorePath (see cooee_gradle_zip_dest).
  local dest; dest=$(cooee_gradle_zip_dest "$props" "$url" "$repo") \
    || { warn "java: couldn't compute the wrapper cache hash for $repo; leaving the wrapper download to Gradle."; return 0; }

  # Already there? Either Gradle installed it (.ok marker) or a prior seed placed
  # the zip pending unpack. Nothing to do.
  if [[ -f "$dest/$zipname.ok" || -f "$dest/$zipname" ]]; then
    log "java: Gradle $ver already present in the wrapper cache; nothing to seed."
    return 0
  fi

  # Rewrite services.gradle.org -> the github-downloads-proxy, which mirrors the
  # exact GitHub release asset (v<ver>/<zipname>) the redirect points at.
  local mirror="https://repo.gradle.org/gradle/github-downloads-proxy/gradle/gradle-distributions/releases/download/v$ver/$zipname"

  log "java: seeding Gradle $ver into the wrapper cache from repo.gradle.org (services.gradle.org's GitHub redirect is blocked here)..."

  local tmp; tmp=$(mktemp -d "${TMPDIR:-/tmp}/cooee-gradle-dist.XXXXXX") \
    || { warn "java: couldn't create a temp dir for the wrapper seed; skipping."; return 0; }
  local zip="$tmp/$zipname"
  if ! curl -fsSL --retry 3 -o "$zip" "$mirror"; then
    warn "java: couldn't download Gradle $ver from $mirror; leaving the wrapper download to Gradle."
    rm -rf "$tmp"; return 0
  fi

  # Verify: prefer the wrapper's pinned distributionSha256Sum, else the mirror's
  # published .sha256. A mismatch means don't trust the bytes — bail, don't seed.
  local want
  want=$(sed -n 's/^[[:space:]]*distributionSha256Sum[[:space:]]*=[[:space:]]*//p' "$props" | head -1)
  want="${want%$'\r'}"
  [[ -n "$want" ]] || want=$(curl -fsSL "$mirror.sha256" 2>/dev/null | tr -d '[:space:]')
  if [[ -n "$want" ]]; then
    local got; got=$(sha256sum "$zip" | cut -d' ' -f1)
    if [[ "$got" != "$want" ]]; then
      warn "java: Gradle $ver checksum mismatch (got $got, want $want); refusing to seed. Leaving the wrapper download to Gradle."
      rm -rf "$tmp"; return 0
    fi
    log "java: Gradle $ver checksum verified ($want)."
  else
    warn "java: no checksum available for Gradle $ver; seeding the download unverified."
  fi

  # Place the verified zip where the wrapper expects it. Gradle finds it there,
  # (re-)checksums it against any pinned sum, unpacks it, and writes the .ok
  # marker on the first `./gradlew` — all offline.
  mkdir -p "$dest" && mv -f "$zip" "$dest/$zipname" || {
    warn "java: couldn't place the Gradle $ver zip in the wrapper cache ($dest); skipping."
    rm -rf "$tmp"; return 0; }
  rm -rf "$tmp"
  ok "java: Gradle $ver seeded into the wrapper cache; ./gradlew will unpack it without fetching the distribution."
}

# base36(md5(s)) — reproduces org.gradle.wrapper.PathAssembler#getHash, the
# scheme Gradle uses to name a distribution's wrapper cache directory from its
# distributionUrl (MD5 of the URL, rendered as an unsigned BigInteger in base
# 36). Pure bash so it needs no python/bc: md5 -> hex, then repeated
# long-division of that base-16 bignum by 36, collecting remainders.
cooee_gradle_wrapper_hash() {
  local url="$1" hex
  if command -v md5sum >/dev/null 2>&1; then hex=$(printf '%s' "$url" | md5sum | cut -d' ' -f1)
  elif command -v md5 >/dev/null 2>&1; then hex=$(printf '%s' "$url" | md5 -q)
  else return 1; fi
  [[ ${#hex} -eq 32 ]] || return 1

  local -a nib=() out=(); local i
  for (( i=0; i<32; i++ )); do nib+=($((16#${hex:i:1}))); done

  local digits="0123456789abcdefghijklmnopqrstuvwxyz"
  while ((${#nib[@]})); do
    local -a q=(); local carry=0 started=0 d val qi
    for d in "${nib[@]}"; do
      val=$(( carry*16 + d )); qi=$(( val/36 )); carry=$(( val%36 ))
      if (( started || qi )); then q+=("$qi"); started=1; fi
    done
    out=("$carry" "${out[@]}")      # prepend this base36 digit (the remainder)
    nib=("${q[@]}")
  done

  local s=""; ((${#out[@]})) || s=0
  for d in "${out[@]}"; do s+="${digits:d:1}"; done
  printf '%s' "$s"
}

# Warm the Gradle build cache: with a JDK ready (and the Gradle/Maven hosts
# reachable), download the project's dependencies now so a later `./gradlew
# build` — possibly under tighter egress — can run from cache. Best-effort and
# never fatal.
#
# By default this resolves every resolvable configuration's *files* via a
# transient init script, so the actual artifact JARs land in the cache — not
# just the metadata that the `dependencies` report task alone fetches — without
# compiling anything. Set COOEE_GRADLE_DEPS_TASK to run a specific task instead
# (e.g. "assemble -x test"); the value is word-split so it can carry flags.
#
# Skipped when there is no Gradle build in the project dir, when neither a
# wrapper nor `gradle` is available, or when COOEE_NO_DEPS=1.
cooee_prefetch_gradle() {
  cooee_deps_enabled || { log "java: skipping Gradle dependency prefetch (COOEE_NO_DEPS=1)."; return 0; }

  local dir; dir=$(cooee_project_dir)
  if ! compgen -G "$dir"/settings.gradle* >/dev/null 2>&1 \
     && ! compgen -G "$dir"/build.gradle* >/dev/null 2>&1; then
    log "java: no Gradle build in $dir; skipping dependency prefetch."
    return 0
  fi

  # Prefer the project's wrapper (pins the exact Gradle version) over any
  # system gradle.
  local gradle
  if [[ -x "$dir/gradlew" ]]; then gradle="$dir/gradlew"
  elif command -v gradle >/dev/null 2>&1; then gradle=gradle
  else log "java: Gradle build present but no wrapper or gradle on PATH; skipping dependency prefetch."; return 0; fi

  local -a inv=(--no-daemon --console=plain)
  local label init=""
  if [[ -n "${COOEE_GRADLE_DEPS_TASK:-}" ]]; then
    # Explicit task override — word-split so it can carry flags.
    local -a task; read -r -a task <<< "$COOEE_GRADLE_DEPS_TASK"
    inv+=("${task[@]}")
    label="task: ${task[*]}"
  else
    # Default: an init script resolves every resolvable configuration's files
    # (leniently, so one unresolvable config can't fail the warm-up), forcing
    # artifact download across all projects. `help` just drives evaluation.
    init=$(mktemp "${TMPDIR:-/tmp}/cooee-gradle-prefetch.XXXXXX") || {
      warn "java: could not create a temp init script; skipping dependency prefetch."; return 0; }
    cat > "$init" <<'GRADLE'
gradle.projectsEvaluated {
  rootProject.allprojects { proj ->
    proj.configurations.each { conf ->
      if (conf.canBeResolved) {
        try { conf.resolvedConfiguration.lenientConfiguration.files }
        catch (Throwable t) { proj.logger.lifecycle("cooee: skip ${proj.path}:${conf.name} (${t.message})") }
      }
    }
  }
}
GRADLE
    inv+=(--init-script "$init" help)
    label="all resolvable configurations"
  fi

  log "java: prefetching Gradle build dependencies ($label)..."
  # Capture output so the success path stays quiet (resolution is noisy);
  # surface it only on failure, for diagnosis.
  local out rc=0
  out=$( cd "$dir" && "$gradle" "${inv[@]}" </dev/null 2>&1 ) || rc=$?
  [[ -n "$init" ]] && rm -f "$init"
  if [[ $rc -eq 0 ]]; then
    ok "java: Gradle build dependencies prefetched ($label)."
  else
    printf '%s\n' "$out" >&2
    cooee_incomplete "java: Gradle dependency prefetch failed (continuing). Allowlist the Gradle/Maven hosts, or set COOEE_NO_DEPS=1 to skip."
  fi
}

# ===========================================================================
#  build-brief — the Gradle output reducer, set up when Gradle is selected
# ===========================================================================
# `build-brief` (https://bb.staticvar.dev, static-var/build-brief, MIT, a single
# Go binary with no runtime deps) sits in front of Gradle: it writes every line
# Gradle emits to a log file and prints only what changes the next move — status,
# failed tasks, failed tests, warnings, build scan URLs, generated output paths.
# The Gradle exit code passes through unchanged, so it is safe anywhere a bare
# `./gradlew` was.
#
# Why this belongs in the *environment* rather than in a repo: an agent session
# runs `check` and full render pipelines in-session, and those bury their one
# real line in thousands — the reducer is what keeps that affordable, and it is
# only useful if the binary is already on PATH when the session starts. It is
# also a hard prerequisite for the shared-host Gradle launchers that repos are
# starting to ship (compose-ai-tools' `scripts/agent-gradle.sh` exits 1 with
# "build-brief is required" when it isn't installed), so provisioning it here is
# what makes those checkouts work unattended.
#
# Everything below is best-effort: a blocked CDN warns and moves on. Gradle
# still builds without the reducer, so this never fails a `java` provision.
#   COOEE_NO_BUILD_BRIEF=1        skip entirely
#   COOEE_BUILD_BRIEF=1           install even when no Gradle build was detected
#   COOEE_BUILD_BRIEF_VERSION=x.y.z   pin a release (default: latest); a
#                                     different version already on PATH is
#                                     replaced rather than adopted
#   COOEE_BUILD_BRIEF_BIN_DIR=dir     install location (default ~/.local/bin)
#   COOEE_NO_BUILD_BRIEF_GUIDE=1  install the binary but write no usage guide
COOEE_BUILD_BRIEF_REPO="${COOEE_BUILD_BRIEF_REPO:-static-var/build-brief}"
COOEE_BUILD_BRIEF_BIN_DIR="${COOEE_BUILD_BRIEF_BIN_DIR:-$HOME/.local/bin}"

# True when this environment is being provisioned *for Gradle*, which is the
# only case build-brief is for (it reduces Gradle output and nothing else —
# a Maven-only or plain-JDK checkout has no use for it).
#
# Gradle counts as selected when any of these hold:
#   * a Gradle wrapper exists in one of the side-by-side checkouts — the same
#     scan cooee_seed_gradle_wrapper uses, so "we seeded a distribution for it"
#     and "we install the reducer for it" can never disagree;
#   * `gradle` is already on PATH (a warm box, a base image, or `tools[gradle]`
#     from an earlier run);
#   * `tools[gradle]` is part of *this* request — the tools module may not have
#     run yet, so read the request params rather than PATH.
cooee_gradle_selected() {
  [[ -n "$(cooee_gradle_wrapper_props)" ]] && return 0
  command -v gradle >/dev/null 2>&1 && return 0
  local t; local -a requested=()
  IFS=',' read -r -a requested <<< "${_MODULE_PARAMS[tools]:-}"
  for t in "${requested[@]}"; do
    [[ "$t" == gradle || "$t" == *.gradle ]] && return 0
  done
  return 1
}

# Entry point, called from module_java: gate, adopt or install, then write the
# usage guide so an agent actually knows to reach for it.
cooee_build_brief_setup() {
  if [[ "${COOEE_NO_BUILD_BRIEF:-0}" == 1 ]]; then
    log "java: skipping build-brief (COOEE_NO_BUILD_BRIEF=1)."
    return 0
  fi
  if [[ "${COOEE_BUILD_BRIEF:-0}" != 1 ]] && ! cooee_gradle_selected; then
    log "java: no Gradle build selected (no wrapper in the checkouts, no gradle on PATH, no tools[gradle]); skipping build-brief. Force it with COOEE_BUILD_BRIEF=1."
    return 0
  fi

  # Adopt an existing install (warm box, or a previous run) — but still make
  # sure its dir is on PATH for later shells and that the guide is in place.
  # A version pin is the one thing adoption must not paper over: the request
  # asked for that release, so a different one on PATH falls through to the
  # install below rather than being accepted as good enough.
  local bin
  if bin="$(command -v build-brief 2>/dev/null)" && [[ -n "$bin" ]]; then
    if cooee_build_brief_pin_satisfied "$bin"; then
      cooee_build_brief_path "$(dirname "$bin")"
      ok "java: adopted existing build-brief ($bin, $("$bin" --version 2>/dev/null | head -1))."
      cooee_build_brief_guide
      return 0
    fi
    log "java: build-brief at $bin is not the pinned ${COOEE_BUILD_BRIEF_VERSION#v}; installing the pinned release."
  fi

  if cooee_build_brief_install; then
    cooee_build_brief_guide
  else
    cooee_incomplete "java: build-brief isn't installed (see the reason above); set COOEE_NO_BUILD_BRIEF=1 to skip it."
  fi
  return 0
}

# Put <dir> on PATH for this shell and persist it, unless it is already there.
cooee_build_brief_path() {  # <dir>
  local dir="$1"
  case ":${PATH}:" in
    *":$dir:"*) return 0 ;;
  esac
  add_env PATH "$dir:$PATH"
  export PATH="$dir:$PATH"
}

# True when an already-present build-brief satisfies the request: either no
# version was pinned, or the binary reports exactly the pinned one. A binary
# that won't report a version counts as *not* satisfying a pin — under a pin,
# "can't tell" has to mean "install the release that was asked for".
cooee_build_brief_pin_satisfied() {  # <binary>
  local want="${COOEE_BUILD_BRIEF_VERSION:-}"
  [[ -n "$want" ]] || return 0
  local got; got=$("$1" --version 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -1)
  [[ -n "$got" && "$got" == "${want#v}" ]]
}

# This host's build-brief release asset suffix (<os>_<arch>), mirroring the
# upstream install.sh naming. Empty + rc 1 on a platform it doesn't publish for.
cooee_build_brief_platform() {
  local os arch
  case "$(uname -s)" in
    Linux)  os=linux  ;;
    Darwin) os=darwin ;;
    *) return 1 ;;
  esac
  case "$(uname -m)" in
    x86_64|amd64)  arch=amd64 ;;
    arm64|aarch64) arch=arm64 ;;
    *) return 1 ;;
  esac
  printf '%s_%s' "$os" "$arch"
}

# The latest published version, without the leading `v`. Resolved from the
# /releases/latest redirect (no API token, no rate limit); falls back to the
# release API when the redirect can't be followed. Empty + rc 1 on failure.
cooee_build_brief_latest_version() {
  local repo="$COOEE_BUILD_BRIEF_REPO" tag=""
  tag=$(curl -fsSL --retry 2 -o /dev/null -w '%{url_effective}' \
          "https://github.com/${repo}/releases/latest" 2>/dev/null \
        | sed -n 's#.*/releases/tag/\([^/?#]*\).*#\1#p' | head -1)
  if [[ -z "$tag" ]]; then
    tag=$(curl -fsSL --retry 2 "https://api.github.com/repos/${repo}/releases/latest" 2>/dev/null \
          | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
  fi
  [[ -n "$tag" ]] || return 1
  printf '%s' "${tag#v}"
}

# Download, verify and install the binary. Returns non-zero (after warning) when
# anything goes wrong — the caller treats that as "no reducer today", not fatal.
cooee_build_brief_install() {
  command -v curl >/dev/null 2>&1 || { warn "java: curl is required to install build-brief; skipping."; return 1; }
  command -v tar  >/dev/null 2>&1 || { warn "java: tar is required to install build-brief; skipping."; return 1; }

  local platform
  platform=$(cooee_build_brief_platform) || {
    warn "java: no build-brief release for '$(uname -s) $(uname -m)'; skipping (Gradle still builds without it)."
    return 1
  }

  local version="${COOEE_BUILD_BRIEF_VERSION:-}"
  if [[ -z "$version" ]]; then
    version=$(cooee_build_brief_latest_version) || {
      warn "java: couldn't resolve the latest build-brief release (github.com blocked?); trying the upstream installer."
      cooee_build_brief_install_sh; return $?
    }
  fi
  version="${version#v}"

  local repo="$COOEE_BUILD_BRIEF_REPO"
  local asset="build-brief_${version}_${platform}.tar.gz"
  local base="https://github.com/${repo}/releases/download/v${version}"
  local tmp; tmp=$(mktemp -d "${TMPDIR:-/tmp}/cooee-build-brief.XXXXXX") || {
    warn "java: couldn't create a temp dir for the build-brief download; skipping."; return 1; }

  log "java: installing build-brief ${version} (${platform}) from github.com..."
  if ! cooee_fetch "${base}/${asset}" "$tmp/$asset"; then
    rm -rf "$tmp"
    warn "java: couldn't download ${asset} (release-asset CDN blocked?); trying the upstream installer."
    cooee_build_brief_install_sh; return $?
  fi

  # Verify against the release's SHA256SUMS. A missing sums file (or no sha256
  # tool) is a warn-and-continue, exactly as upstream's installer treats it; a
  # *mismatch* is not — don't install bytes that failed their own checksum.
  local want got
  want=$(cooee_fetch "${base}/SHA256SUMS" "$tmp/SHA256SUMS" 2 2>/dev/null \
         && awk -v n="$asset" '$2 == n || $2 == "./"n { print $1; exit }' "$tmp/SHA256SUMS")
  if [[ -z "$want" ]]; then
    warn "java: no published checksum for ${asset}; installing unverified."
  elif command -v sha256sum >/dev/null 2>&1; then
    got=$(sha256sum "$tmp/$asset" | cut -d' ' -f1)
    if [[ "$got" != "$want" ]]; then
      rm -rf "$tmp"
      warn "java: build-brief checksum mismatch (got $got, want $want); refusing to install."
      return 1
    fi
  fi

  if ! tar -xzf "$tmp/$asset" -C "$tmp"; then
    rm -rf "$tmp"; warn "java: couldn't unpack ${asset}; skipping build-brief."; return 1
  fi

  local src; src=$(find "$tmp" -type f -name build-brief -print -quit 2>/dev/null)
  if [[ -z "$src" ]]; then
    rm -rf "$tmp"; warn "java: no build-brief binary inside ${asset}; skipping."; return 1
  fi

  local dir="$COOEE_BUILD_BRIEF_BIN_DIR"
  if ! (mkdir -p "$dir" && install -m 755 "$src" "$dir/build-brief"); then
    rm -rf "$tmp"; warn "java: couldn't install build-brief into $dir; skipping."; return 1
  fi
  rm -rf "$tmp"

  cooee_build_brief_path "$dir"
  ok "java: build-brief ready ($dir/build-brief, $("$dir/build-brief" --version 2>/dev/null | head -1))."
  # PATH is only prepended when $dir wasn't on it, so a copy sitting in an
  # earlier entry still wins. Say so rather than letting a pinned install look
  # like it took effect.
  local resolved; resolved="$(command -v build-brief 2>/dev/null)"
  [[ "$resolved" == "$dir/build-brief" ]] \
    || warn "java: another build-brief earlier on PATH ($resolved) shadows the one just installed in $dir."
  return 0
}

# Fallback path: upstream's own install.sh. Used only when the direct release
# download failed, since it needs one more host (bb.staticvar.dev) and resolves
# the same GitHub asset itself.
cooee_build_brief_install_sh() {
  local dir="$COOEE_BUILD_BRIEF_BIN_DIR"
  mkdir -p "$dir" || { warn "java: couldn't create $dir for build-brief; skipping."; return 1; }
  local args=(--bin-dir "$dir")
  [[ -n "${COOEE_BUILD_BRIEF_VERSION:-}" ]] && args+=(--version "${COOEE_BUILD_BRIEF_VERSION#v}")
  local sh; sh=$(mktemp "${TMPDIR:-/tmp}/cooee-bb-install.XXXXXX") || return 1
  if ! cooee_fetch "https://bb.staticvar.dev/install.sh" "$sh" 2; then
    rm -f "$sh"
    warn "java: build-brief install skipped — neither the GitHub release nor bb.staticvar.dev is reachable. Allowlist github.com (+ its release-asset CDN), or set COOEE_NO_BUILD_BRIEF=1 to silence this."
    return 1
  fi
  if bash "$sh" "${args[@]}" >/dev/null 2>&1; then
    rm -f "$sh"
    cooee_build_brief_path "$dir"
    ok "java: build-brief ready via bb.staticvar.dev ($dir/build-brief)."
    return 0
  fi
  rm -f "$sh"
  warn "java: build-brief's installer failed; continuing without the reducer."
  return 1
}

# ---- the guide -------------------------------------------------------------
# Installing the binary is half the job: a reducer nobody reaches for changes
# nothing. So write the usage rules where an agent will actually read them —
# a managed block in each agent's GLOBAL rules file (cooee_agent_rules_files:
# ~/.claude/CLAUDE.md always, plus Codex's AGENTS.md and Gemini's GEMINI.md when
# those agents are on the box), which every session in this container loads
# regardless of which checkout it opens.
#
# Deliberately NOT `build-brief --install`: that regenerates a managed block in
# the *checkout's* AGENTS.md, a git-tracked file. Dirtying provisioned working
# trees is the thing this project avoids everywhere else (see
# cooee_install_session_hook), and a repo that wants those rules committed
# already has them. The environment's copy carries the same rules plus the
# environment-specific ones (the repo launcher, the raw log path).
#
# The block is delimited by markers and rewritten in place, so re-running
# provisioning updates it rather than stacking copies. Opt out with
# COOEE_NO_BUILD_BRIEF_GUIDE=1.
COOEE_BUILD_BRIEF_MARK_START='<!-- coo.ee/env:build-brief:start -->'
COOEE_BUILD_BRIEF_MARK_END='<!-- coo.ee/env:build-brief:end -->'

cooee_build_brief_guide() {
  if [[ "${COOEE_NO_BUILD_BRIEF_GUIDE:-0}" == 1 ]]; then
    log "java: skipping the build-brief usage guide (COOEE_NO_BUILD_BRIEF_GUIDE=1)."
    return 0
  fi
  local md
  while IFS= read -r md; do
    cooee_build_brief_guide_write "$md"
  done < <(cooee_agent_rules_files)
  return 0
}

cooee_build_brief_guide_write() {  # <rules file>
  local md="$1" dir; dir="$(dirname "$1")"
  mkdir -p "$dir" || { warn "java: couldn't create $dir; skipping the build-brief guide."; return 0; }

  local tmp; tmp=$(mktemp "${TMPDIR:-/tmp}/cooee-bb-guide.XXXXXX") || {
    warn "java: couldn't stage the build-brief guide; skipping."; return 0; }

  # Existing content minus any previous block (awk drops start..end inclusive),
  # then the freshly rendered block appended.
  if [[ -f "$md" ]]; then
    if ! awk -v s="$COOEE_BUILD_BRIEF_MARK_START" -v e="$COOEE_BUILD_BRIEF_MARK_END" '
          $0 == s { skip = 1; next }
          skip    { if ($0 == e) skip = 0; next }
          { print }' "$md" > "$tmp"; then
      rm -f "$tmp"; warn "java: couldn't rewrite ${md/#$HOME/\~}; skipping the build-brief guide."; return 0
    fi
    # Collapse the trailing blank lines the removal may have left behind.
    printf '%s\n' "$(cat "$tmp")" > "$tmp.trim" && mv "$tmp.trim" "$tmp"
    [[ -s "$tmp" ]] && printf '\n' >> "$tmp"
  fi

  cooee_build_brief_guide_block >> "$tmp" || {
    rm -f "$tmp"; warn "java: couldn't render the build-brief guide; skipping."; return 0; }

  if mv "$tmp" "$md"; then
    ok "java: build-brief usage guide written to ${md/#$HOME/\~} (opt out: COOEE_NO_BUILD_BRIEF_GUIDE=1)."
  else
    rm -f "$tmp"; warn "java: couldn't write ${md/#$HOME/\~}; skipping the build-brief guide."
  fi
  return 0
}

# The guide itself. Rules 1-6 are build-brief's own documented behaviour (the
# block `build-brief --install` writes); the rest is what this environment adds.
cooee_build_brief_guide_block() {
  printf '%s\n' "$COOEE_BUILD_BRIEF_MARK_START"
  cat <<'MD'
## Gradle: run it through `build-brief`

This environment installed [`build-brief`](https://bb.staticvar.dev) because the
checkout builds with Gradle. It keeps the full log on disk and prints only the
parts that decide what you do next — failed tasks, failed tests, warnings, build
scan URLs, artifact paths — and it preserves Gradle's exit code exactly. Use it
for every Gradle invocation; `check` and render pipelines otherwise bury their
one real line in thousands.

- Prefer `build-brief ./gradlew ...` for the project wrapper, `build-brief gradle ...` for a PATH Gradle.
- Rewrite each Gradle segment of a chained command separately: `build-brief ./gradlew test && build-brief ./gradlew check`.
- The default output is intentionally short on clean success — that is the tool working, not output going missing.
- Report-style commands (`tasks`, `help`, `projects`, `dependencies`, `dependencyInsight`) keep their full bodies, so dependency debugging is unaffected.
- `build-brief ./gradlew --stacktrace ...` when you need Gradle's stack traces. Output-shaping flags (`--quiet`, `--warn`, `--warning-mode`, `--console`) are normalized, and explicit `--daemon` / `--no-daemon` are stripped so daemon reuse still happens.
- Preserve the raw log path it prints when handing a failure to another tool or agent — that file has everything the brief dropped.
- `build-brief doctor` is read-only and never runs Gradle; use it to check the setup.

Two things specific to this environment:

- **If the checkout ships its own Gradle launcher, prefer it.** A repo that caps
  automated builds on a shared host (e.g. `scripts/agent-gradle.sh`) already
  wraps `build-brief` and adds its own worker/priority limits; it requires
  `build-brief` on PATH, which is why this environment installs it. Follow that
  repo's rules for when to take its exclusive/serialized profile (typically
  `check` and broad render pipelines).
- **Don't run `build-brief --install` in a checkout.** It rewrites that repo's
  git-tracked `AGENTS.md`; these rules are installed in the environment instead,
  so a provisioned working tree stays clean.
MD
  printf '%s\n' "$COOEE_BUILD_BRIEF_MARK_END"
}
