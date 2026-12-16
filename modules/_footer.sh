
# ===========================================================================
#  FOOTER — short-circuit if already provisioned, else preconditions + install.
# ===========================================================================

# Fast path: skip the whole install when a previous run already provisioned
# exactly this module set and every tool is still on PATH. COOEE_FORCE=1 opts
# out (forces a re-provision / repair).
cooee_already_provisioned() {
  [[ "${COOEE_FORCE:-0}" == 1 ]] && return 1
  [[ -f "$COOEE_STAMP" ]] || return 1
  [[ "$(cat "$COOEE_STAMP" 2>/dev/null)" == "${MODULES[*]:-}" ]] || return 1
  local m
  for m in "${MODULES[@]}"; do
    if [[ "$m" == base ]]; then
      command -v nix >/dev/null 2>&1 || return 1
    else
      module_present "$m" || return 1
    fi
  done
  return 0
}

# Advisory pass: for every requested module, either note that we'll adopt an
# already-present tool, or — on a provider that ships it built-in — nudge the
# user to prefer the built-in instead of installing a redundant copy via Nix.
cooee_builtin_pass() {
  local m cmd envvar
  for m in "${MODULES[@]}"; do
    [[ "$m" == base ]] && continue
    cmd=${_PROVIDES_CMD["$m"]:-}
    envvar=${_BUILTIN_ENVVAR["$m"]:-}
    # Modules that don't install a tool-on-PATH (e.g. skills) opt out of the
    # adopt/built-in advice — they always do their own (idempotent) work.
    [[ -z "$cmd" ]] && continue
    if module_present "$m"; then
      ok "module '$m': '$cmd' already on PATH — adopting ${COOEE_PROVIDER_LABEL}'s build, no Nix install."
      continue
    fi
    case "$COOEE_PROVIDER" in
      codex)
        if [[ -n "$envvar" ]]; then
          warn "module '$m': Codex provides this from its base image — prefer it by setting ${envvar} in your Codex environment instead of installing via Nix."
        else
          warn "module '$m': Codex's base image may already ship this — prefer the image's version over a Nix install when available."
        fi ;;
      claude|gemini)
        : ;;   # adoption covers the present case; no version selector to point at
    esac
  done
}

main() {
  cooee_detect_provider
  log "coo.ee/env ${COOEE_VERSION} — modules: ${MODULES[*]:-} — provider: ${COOEE_PROVIDER}"
  cooee_heal_harness_env

  if cooee_already_provisioned; then
    ok "Already provisioned (${MODULES[*]:-}); skipping install."
    cooee_forward_persisted_env
    # Idempotent fixups that must survive the fast path. The stamp only proves
    # each module's *tool* is on PATH, so anything a module installs beside it
    # would otherwise never arrive on a box provisioned before that step
    # existed — and the SessionStart hook re-runs this on every session, so the
    # fast path is the common case, not the rare one. Each is cheap when there
    # is nothing to do, and guarded by declare -F because the rendered script
    # only contains the modules that were requested.
    # (java: build-brief, which the stamp's `command -v java` says nothing about.)
    if declare -F cooee_build_brief_setup >/dev/null; then
      cooee_build_brief_setup
    fi
    # (java: the cloud JVM flags as systemProp lines and the daemon idle timeout,
    # retiring the user-dir org.gradle.jvmargs an earlier version wrote, which
    # overrode every project's heap.)
    if declare -F cooee_gradle_props_fastpath >/dev/null; then
      cooee_gradle_props_fastpath
    fi
    # (postgres: no server process survives a fresh container, and the stamp
    # only proves pg_ctl is installed — start the dev cluster every session.)
    if declare -F cooee_postgres_start >/dev/null; then
      cooee_postgres_start || warn "postgres: dev server not running; re-run with COOEE_FORCE=1 to repair."
    fi
    # (playwright: a project's lockfile can move to a new browser revision
    # between sessions — re-check the project's Playwright against the browsers.)
    if declare -F cooee_playwright_align >/dev/null; then
      cooee_playwright_align
    fi
    # (git-identity: the harness can rewrite ~/.gitconfig when a container
    # resumes, putting the agent identity back — re-apply the owner's.)
    if declare -F cooee_git_identity_apply >/dev/null; then
      cooee_git_identity_apply
    fi
    # (compose: the MCP server the CLI runs, until a copy is cached — a session
    # whose GitHub access was blocked at setup picks it up once it is allowed.)
    if declare -F cooee_compose_mcp_server >/dev/null; then
      cooee_compose_mcp_server
    fi
    # (android-simulator: the simulator's Java 21, which the java module may
    # have provisioned only after the CLI was first installed.)
    if declare -F cooee_android_simulator_java >/dev/null; then
      cooee_android_simulator_java
    fi
    cooee_trust_cas_in_nss     # idempotent: browsers trust the proxy CA (see _header.sh)
    cooee_install_activation   # idempotent: ensure auto-activation is wired up
    log "Re-exported env from ${COOEE_PROFILE} (source it in a fresh shell)."
    log "Force a re-provision with COOEE_FORCE=1."
    return 0
  fi

  cooee_builtin_pass

  # Nix is only worth installing if at least one requested module will actually
  # install (i.e. is not adopted from the environment). If everything is already
  # provided, base is skipped too.
  local need_nix=0 m
  for m in "${MODULES[@]}"; do
    [[ "$m" == base ]] && continue
    if module_present "$m" && [[ "${COOEE_FORCE:-0}" != 1 ]]; then continue; fi
    need_nix=1
  done

  # Is this request adding to a box an earlier, different request provisioned?
  # Then keep that request's env and fold both into one (see "cumulative
  # requests" in _header.sh): the merged request is what the hook re-runs.
  local prev_seg this_seg additive=0
  prev_seg="$(cooee_previous_segment)"
  this_seg="$(cooee_request_segment)"
  COOEE_HOOK_SEGMENT="$(cooee_merge_segments "$prev_seg" "$this_seg")"
  if [[ -n "$prev_seg" && "$COOEE_HOOK_SEGMENT" != "$(cooee_merge_segments "" "$this_seg")" ]]; then
    additive=1
    log "Adding to this box's earlier request (${prev_seg}): it now carries ${COOEE_HOOK_SEGMENT} (COOEE_REPLACE=1 to replace instead)."
  fi

  if [[ "$additive" == 1 ]]; then
    # Keep the persisted env, and carry its PATH into this run so every PATH
    # snapshot a module persists still includes the earlier toolchains.
    local old_path
    old_path="$( (set +eu; . "$COOEE_PROFILE" >/dev/null 2>&1; printf '%s' "$PATH") 2>/dev/null || true)"
    [[ -n "$old_path" ]] && export PATH="$(printf '%s' "$old_path:$PATH" | tr ':' '\n' | awk 'NF && !seen[$0]++' | paste -sd: -)"
  else
    cooee_init_profile
  fi

  # Host preflight only matters when something will actually install — if every
  # requested tool is adopted from the environment, there is nothing to probe.
  if [[ "$need_nix" == 1 ]]; then
    gha_group "coo.ee: preconditions"
    check_preconditions
    gha_endgroup
  else
    ok "Nothing to install — every requested tool is already provided; skipping host preflight."
  fi

  for m in "${MODULES[@]}"; do
    gha_group "coo.ee: module ${m}"
    log "---- module: ${m} --------------------------------"
    if [[ "$m" == base ]]; then
      if [[ "$need_nix" == 1 ]]; then
        module_base
      else
        ok "base: every requested tool is already provided — skipping Nix install."
      fi
    else
      # Pass any request params (set_params, injected by the renderer) as args;
      # each module adopts an existing tool or installs via Nix.
      if [[ -n "${_MODULE_PARAMS[$m]:-}" ]]; then
        local -a _args
        IFS=',' read -r -a _args <<< "${_MODULE_PARAMS[$m]}"
        "module_${m}" "${_args[@]}"
      else
        "module_${m}"
      fi
    fi
    gha_endgroup
  done

  # Post-module finalizers: steps that need the *combined* result of several
  # modules and so can't live inside any one of them. Guarded by declare -F
  # because the rendered script only contains the modules that were requested.
  # (compose: point JAVA_HOME at a JDK that carries the Compose Desktop GL libs —
  # needs the JDK the `java` module settled on, and module order isn't fixed.)
  if declare -F cooee_compose_wrap_render_jdk >/dev/null; then
    cooee_compose_wrap_render_jdk
  fi
  # (android-simulator: point the simulator at the JDK 21 the java module
  # installs — java runs after android-simulator in module order.)
  if declare -F cooee_android_simulator_java >/dev/null; then
    cooee_android_simulator_java
  fi
  # Not tied to any module: whichever one brought a browser (playwright, or the
  # provider's image), Chromium reads the proxy CA from ~/.pki/nssdb only.
  cooee_trust_cas_in_nss

  # The stamp names every module the box now carries — this run's plus, on an
  # additive run, the earlier request's — in the renderer's canonical order, so
  # the merged hook's next run matches it and takes the fast path.
  if [[ "$additive" == 1 && -f "$COOEE_STAMP" ]]; then
    { tr ' ' '\n' < "$COOEE_STAMP"; echo; printf '%s\n' "${MODULES[@]}"; } \
      | awk 'NF && $0 != "base" && !seen[$0]++' | LC_ALL=C sort \
      | { printf 'base'; while IFS= read -r m; do printf ' %s' "$m"; done; } > "$COOEE_STAMP.tmp"
    mv -f "$COOEE_STAMP.tmp" "$COOEE_STAMP"
  else
    printf '%s' "${MODULES[*]:-}" > "$COOEE_STAMP"
  fi
  printf '%s\n' "$COOEE_HOOK_SEGMENT" > "$COOEE_REQUEST_FILE"

  # Wire up auto-activation so the env applies without a manual `source`.
  cooee_install_activation

  # Hand JAVA_TOOL_OPTIONS back exactly as we found it. Provisioning above needed
  # the enriched value for its own JVM calls, but leaving it changed is what puts
  # it into a harness's environment snapshot — where a value with spaces and
  # pipes is replayed as unquoted shell and sprays "command not found" into every
  # later command. Gradle already has these flags via org.gradle.jvmargs, and a
  # shell that sources $COOEE_PROFILE still gets the full value, properly quoted.
  cooee_restore_java_tool_options

  echo
  ok "Environment ready: ${MODULES[*]:-}"
  log "Persisted env -> ${COOEE_PROFILE}"
  log "Auto-activation installed; new shells/sessions pick it up (opt out: COOEE_NO_ACTIVATE=1)."
}
main "$@"
