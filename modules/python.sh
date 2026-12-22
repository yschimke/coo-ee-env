
# ===========================================================================
#  module: python
#    software : CPython 3 + pip
register_module python
want_host github.com "Release downloads for missing tools"
want_host release-assets.githubusercontent.com "Release assets for missing tools"
provides_tool python python3 CODEX_ENV_PYTHON_VERSION
# Pre-approve the Python toolchain for Claude Code sessions.
provides_perms python "Bash(python:*)" "Bash(python3:*)" "Bash(pip:*)" "Bash(pip3:*)" "Bash(pytest:*)"
want_host pypi.org                 "Python package index metadata"
want_host files.pythonhosted.org   "Python package wheels / sdists"

module_python() {
  if [[ "${COOEE_FORCE:-0}" != 1 ]] && command -v python3 >/dev/null 2>&1; then
    ok "python: adopted existing $(python3 --version 2>&1) ($(command -v python3))."
    return 0
  fi
  log "Installing CPython 3 locally..."
  cooee_install_tool python@3 python3 || die "python: couldn't install python@3 (see above; it needs github.com and the runtime's own download host)."
  command -v python3 >/dev/null 2>&1 || die "python3 not on PATH after install."
  ok "python ready: $(python3 --version 2>&1)"
}
