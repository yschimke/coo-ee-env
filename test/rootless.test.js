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
    module_present() { return 1; }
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
  assert.ok(listed(result.stderr, "Optional extras missing").includes("android-simulator: cooee-test-missing is missing"), result.stderr);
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

// The list printed after "Errors (n):" or "Optional extras missing (n):".
function listed(stderr, heading) {
  const lines = stderr.split("\n");
  const at = lines.findIndex(l => l.includes(heading));
  if (at < 0) return [];
  const rest = lines.slice(at + 1);
  const end = rest.findIndex(l => !l.startsWith("  - "));
  return rest.slice(0, end < 0 ? undefined : end).map(l => l.slice(4));
}

test("every error of a run is listed together at the end", t => {
  const r = run(t, "go,playwright,rust,tools[jq]", `
    check_preconditions() { :; }
    module_present() { return 1; }
    module_node() { die "node: no download"; }
    module_go() { cooee_error "go: first"; cooee_error "go: second"; echo "go carried on"; }
    module_rust() { false; echo unreachable; }
    module_tools() { echo "tools ran"; }
    main
  `);
  assert.equal(r.status, 1);
  assert.match(r.stdout, /go carried on/);
  assert.match(r.stdout, /tools ran/);
  assert.doesNotMatch(r.stdout, /unreachable/);
  assert.deepEqual(listed(r.stderr, "Errors (5)"), [
    "node: no download",
    "go: first",
    "go: second",
    "playwright: not attempted, because it needs node",
    "rust: stopped with exit status 1 at: false",
  ]);
  assert.ok(fs.existsSync(path.join(r.home, ".config/coo-ee/problems")));
});

test("a missing optional extra is listed but only fails a strict run", t => {
  const script = `
    check_preconditions() { :; }
    module_present() { return 0; }
    module_go() { cooee_incomplete "go: no cache"; }
    COOEE_FORCE=1
  `;
  const r = run(t, "go", `${script} main`);
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(listed(r.stderr, "Optional extras missing (1)"), ["go: no cache"]);
  assert.ok(fs.existsSync(path.join(r.home, ".config/coo-ee/provisioned")));
  const strict = run(t, "go", `${script} COOEE_STRICT=1; main`);
  assert.equal(strict.status, 1);
  assert.ok(!fs.existsSync(path.join(strict.home, ".config/coo-ee/provisioned")), "a strict failure is retried next time");
});

test("a dependant still runs when the failed module left what it needs", t => {
  const r = run(t, "android,java", `
    check_preconditions() { :; }
    cooee_present_java() { [[ "\${HAVE_JAVA:-}" == 1 ]]; }
    cooee_present_android() { return 1; }
    module_java() { add_env HAVE_JAVA 1; cooee_error "java: no JDK 25"; }
    module_android-cli() { :; }
    module_android() { echo "android ran with $HAVE_JAVA"; }
    main
  `);
  assert.equal(r.status, 1);
  assert.match(r.stdout, /android ran with 1/);
  assert.equal(listed(r.stderr, "Errors").includes("java: no JDK 25"), true);
});

test("compose and android-simulator install without java or android", t => {
  const r = run(t, "compose", `
    check_preconditions() { :; }
    module_present() { return 1; }
    module_java() { die "java: blocked"; }
    module_android-cli() { :; }; module_agent-plugins() { :; }
    module_compose() { echo "compose ran"; }
    module_android-simulator() { echo "simulator ran"; }
    main
  `);
  assert.equal(r.status, 1);
  assert.match(r.stdout, /compose ran/);
  assert.match(r.stdout, /simulator ran/);
  assert.deepEqual(listed(r.stderr, "Errors"), ["java: blocked", "android: not attempted, because it needs java"]);
});

test("one SDK package that fails doesn't take the others with it", t => {
  const r = run(t, "android[36,99]", `
    sdk="$HOME/sdk"; mkdir -p "$sdk/cmdline-tools/latest/bin"
    cat > "$sdk/cmdline-tools/latest/bin/sdkmanager" <<'SH'
#!/bin/bash
root=\${1#--sdk_root=}; shift
[[ "$*" == *android-99* ]] && exit 1
for p in "$@"; do mkdir -p "$root/\${p//;//}"; done
printf '#!/bin/sh\\n' > "$root/platform-tools/adb"; chmod +x "$root/platform-tools/adb"
SH
    chmod +x "$sdk/cmdline-tools/latest/bin/sdkmanager"
    export ANDROID_HOME="$sdk" COOEE_ANDROID_SDK_LINK_DIR="$HOME/link"
    check_preconditions() { :; }
    module_java() { :; }; module_android-cli() { :; }
    cooee_android_pin_sdk_dir() { :; }
    main
  `);
  assert.equal(r.status, 1);
  const errors = listed(r.stderr, "Errors");
  assert.equal(errors.length, 1, r.stderr);
  assert.match(errors[0], /^android: couldn't install 'platforms;android-99'/);
  assert.ok(fs.existsSync(path.join(r.home, "sdk/platforms/android-36")));
  assert.match(fs.readFileSync(path.join(r.home, ".config/coo-ee/env.sh"), "utf8"), /ANDROID_HOME/);
});
