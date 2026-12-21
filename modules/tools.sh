
# module: tools
#    params   : tools[ripgrep,jq,gh]
#    software : command-line tools from the mise registry
register_module tools
want_host github.com "Release downloads for missing tools"
want_host release-assets.githubusercontent.com "Release assets for missing tools"

module_tools() {
  local -a want=("$@")
  if (( ${#want[@]} == 0 )); then
    warn "tools: nothing requested — use tools[name,...], e.g. tools[ripgrep,jq,gh]."
    return 0
  fi

  local installed=0 failed=0 tool match
  for tool in "${want[@]}"; do
    if [[ ! "$tool" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
      die "tools: invalid package name '$tool'."
    fi
    match=${_TOOL_CMD_ALIAS[$tool]:-$tool}
    [[ "$tool" != fd-find ]] || tool=fd
    case "$tool" in typescript) match=tsc ;; delve) match=dlv ;; esac
    if command -v "$match" >/dev/null || cooee_install_tool "$tool" "$match"; then
      installed=$((installed + 1))
    else
      warn "tools: could not install '$tool'."
      failed=$((failed + 1))
    fi
  done

  ok "tools: ${installed} installed/present, ${failed} failed (requested ${#want[@]})."
  (( failed == 0 )) || die "tools: some packages failed; see the messages above."
}
