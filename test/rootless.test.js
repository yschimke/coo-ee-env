const { test } = require("node:test");
const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { render } = require("../api/env/render");

function run(t, request, script) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "cooee-native-"));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const input = render(request).body.replace(/^main "\$@"$/m, () => script);
  const result = spawnSync("bash", [], {
    input, cwd: home, encoding: "utf8",
    env: { HOME: home, PATH: "/usr/bin:/bin", COOEE_NO_ACTIVATE: "1", COOEE_NO_NSS_CA: "1" },
  });
  return { ...result, home };
}

test("a failed prerequisite blocks only its dependants and leaves no success stamp", t => {
  const result = run(t, "playwright,tools[jq]", `
    check_preconditions() { :; }
    module_node() { false; echo unreachable; }
    module_playwright() { echo unreachable; }
    module_tools() { echo "independent $1"; }
    main
  `);
  assert.equal(result.status, 1);
  assert.match(result.stdout, /independent jq/);
  assert.doesNotMatch(result.stdout, /unreachable/);
  assert.match(result.stderr, /node failed/);
  assert.match(result.stderr, /playwright blocked by node/);
  assert.ok(!fs.existsSync(path.join(result.home, ".config/coo-ee/provisioned")));
});

test("a module that ends without its command is reported incomplete, not installed", t => {
  // Commands no machine has, so nothing here is adopted from the box.
  const result = run(t, "android-simulator", `
    check_preconditions() { :; }
    _PROVIDES_CMD[android-simulator]=cooee-test-missing
    _PROVIDES_CMD[android-cli]=cooee-test-tool
    module_java() { :; }
    module_android() { :; }
    module_android-simulator() { warn "installer failed"; }
    module_android-cli() {
      mkdir -p "$HOME/bin"; printf '#!/bin/sh\\n' > "$HOME/bin/cooee-test-tool"; chmod +x "$HOME/bin/cooee-test-tool"
      add_env PATH "$HOME/bin:$PATH"
    }
    main
  `);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stderr, /android-simulator incomplete: cooee-test-missing is missing/);
  assert.doesNotMatch(result.stderr, /android-simulator installed/);
  assert.match(result.stderr, /android-cli installed/);
});

test("a plugin-only request needs no tool resolver and can reuse its profile", t => {
  const result = run(t, "agent-plugins", `
    check_preconditions() { :; }
    cooee_install_tool() { die unexpected; }
    cooee_present_agent-plugins() { test -f "$HOME/marker"; }
    module_agent-plugins() { touch "$HOME/marker"; add_env TEST_VALUE yes; }
    main
    test "$TEST_VALUE" = yes
    main
  `);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout + result.stderr, /Already provisioned/);
});

test("a corrupt archive fails before extraction", t => {
  const result = run(t, "tools", `
    cooee_fetch() { echo corrupt > "$2"; }
    tar() { echo unreachable; }
    cooee_install_tool bat bat
  `);
  assert.equal(result.status, 1);
  assert.match(result.stderr, /Checksum mismatch/);
  assert.doesNotMatch(result.stdout, /unreachable/);
});
