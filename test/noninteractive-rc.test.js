// Tests that an agent's commands get the persisted env. They run in
// non-interactive shells, for which a distro ~/.bashrc returns at its top.
// Run with: node --test
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { render } = require("../api/env/render");

function box(t) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "cooee-rc-"));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  return home;
}

function evalIn(seg, snippet, home) {
  const file = path.join(home, "script.sh");
  fs.writeFileSync(file, `${render(seg).body.replace(/^main "\$@"$/m, ":")}\n${snippet}\n`);
  return execFileSync("bash", [file], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], env: { HOME: home, PATH: process.env.PATH } });
}

test("a non-interactive shell gets the env past .bashrc's guard, keeping the session's JAVA_TOOL_OPTIONS", (t) => {
  const home = box(t);
  const rc = path.join(home, ".bashrc");
  fs.writeFileSync(rc, '[ -z "$PS1" ] && return\nMINE=yes\n');
  const install = "cooee_init_profile; add_env ANDROID_HOME /sdk; add_env JAVA_TOOL_OPTIONS -Dport=old; cooee_install_shell_rc";
  evalIn("base", install, home);
  const once = fs.readFileSync(rc, "utf8");
  evalIn("base", install, home);
  assert.equal(fs.readFileSync(rc, "utf8"), once, "a second run adds nothing");
  assert.match(once, /\[ -z "\$PS1" \] && return\nMINE=yes\n/, "the user's own lines are kept");

  const load = (env) => execFileSync("bash", ["-c", '. "$HOME/.bashrc"; echo "$ANDROID_HOME|$JAVA_TOOL_OPTIONS|${_cooee_jto-unset}"'],
    { encoding: "utf8", env: { HOME: home, PATH: "/usr/bin:/bin", ...env } }).trim();
  assert.equal(load({ JAVA_TOOL_OPTIONS: "-Dport=new" }), "/sdk|-Dport=new|unset");
  assert.equal(load({}), "/sdk|-Dport=old|unset");
});

test("the SDK's commands are linked into ~/.local/bin, leaving other people's alone", (t) => {
  const home = box(t);
  const bin = path.join(home, ".local/bin");
  const sdk = path.join(home, "sdk");
  for (const tool of ["platform-tools/adb", "cmdline-tools/latest/bin/sdkmanager", "cmdline-tools/latest/bin/avdmanager"]) {
    fs.mkdirSync(path.dirname(path.join(sdk, tool)), { recursive: true });
    fs.writeFileSync(path.join(sdk, tool), "#!/bin/sh\n", { mode: 0o755 });
  }
  fs.mkdirSync(bin, { recursive: true });
  fs.writeFileSync(path.join(bin, "sdkmanager"), "mine");
  fs.symlinkSync("/gone/platform-tools/adb", path.join(bin, "adb"));
  evalIn("android", `cooee_android_link_tools '${sdk}'`, home);
  assert.equal(fs.readlinkSync(path.join(bin, "adb")), path.join(sdk, "platform-tools/adb"), "a stale link is refreshed");
  assert.equal(fs.readFileSync(path.join(bin, "sdkmanager"), "utf8"), "mine");
  assert.ok(fs.existsSync(path.join(bin, "avdmanager")));
  assert.ok(!fs.existsSync(path.join(bin, "emulator")), "a tool the SDK lacks is not linked");
});

test("a box provisioned before the links existed gets them on the fast path", (t) => {
  const home = box(t);
  const sdk = path.join(home, "sdk");
  fs.mkdirSync(path.join(sdk, "platform-tools"), { recursive: true });
  fs.writeFileSync(path.join(sdk, "platform-tools/adb"), "#!/bin/sh\n", { mode: 0o755 });
  const cfg = path.join(home, ".config/coo-ee");
  fs.mkdirSync(cfg, { recursive: true });
  fs.writeFileSync(path.join(cfg, "env.sh"), `export ANDROID_HOME=${sdk}\n`);
  evalIn("android", `
    COOEE_NO_ACTIVATE=1; COOEE_NO_NSS_CA=1; COOEE_NO_GRADLE_PROPS=1
    cooee_already_provisioned() { return 0; }
    cooee_build_brief_setup() { :; }
    main`, home);
  assert.equal(fs.readlinkSync(path.join(home, ".local/bin/adb")), path.join(sdk, "platform-tools/adb"));
});
