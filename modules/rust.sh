
# ===========================================================================
#  module: rust
#    software : Rust toolchain — rustc + cargo
register_module rust
want_host github.com "Release downloads for missing tools"
want_host release-assets.githubusercontent.com "Release assets for missing tools"
provides_tool rust cargo CODEX_ENV_RUST_VERSION
# Pre-approve the Rust toolchain for Claude Code sessions.
provides_perms rust "Bash(cargo:*)" "Bash(rustc:*)" "Bash(rustup:*)" "Bash(rustfmt:*)"
want_host static.crates.io    "crates.io package downloads"
want_host index.crates.io     "crates.io sparse index"

module_rust() {
  if [[ "${COOEE_FORCE:-0}" != 1 ]] && command -v cargo >/dev/null 2>&1; then
    ok "rust: adopted existing $(cargo --version 2>/dev/null) ($(command -v cargo))."
    return 0
  fi
  log "Installing Rust (rustc + cargo) locally..."
  cooee_install_tool rust rustc || die "rust: couldn't install rust (see above; it needs github.com and the runtime's own download host)."
  command -v cargo >/dev/null 2>&1 || die "cargo not on PATH after install."
  ok "rust ready: $(rustc --version 2>/dev/null) / $(cargo --version 2>/dev/null)"
}
