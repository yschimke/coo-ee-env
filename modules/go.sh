
# ===========================================================================
#  module: go
#    software : Go toolchain, GOPATH
register_module go
want_host github.com "Release downloads for missing tools"
want_host release-assets.githubusercontent.com "Release assets for missing tools"
provides_tool go go CODEX_ENV_GO_VERSION
# Pre-approve the Go toolchain for Claude Code sessions.
provides_perms go "Bash(go:*)" "Bash(gofmt:*)"
want_host proxy.golang.org    "Go module proxy"
want_host sum.golang.org      "Go checksum database"

module_go() {
  if [[ "${COOEE_FORCE:-0}" != 1 ]] && command -v go >/dev/null 2>&1; then
    add_env GOPATH "${GOPATH:-$HOME/go}"
    ok "go: adopted existing $(go version 2>/dev/null) ($(command -v go))."
    return 0
  fi
  log "Installing Go toolchain locally..."
  cooee_install_tool go go || die "go: couldn't install go (see above; it needs github.com and the runtime's own download host)."
  command -v go >/dev/null 2>&1 || die "go not on PATH after install."
  add_env GOPATH "${GOPATH:-$HOME/go}"
  ok "go ready: $(go version 2>/dev/null)"
}
