// Tests for how the java module installs a JDK the box lacks: mise first, then
// Adoptium when mise's metadata host is blocked, and a default JDK nobody asked
// for by name is optional while another is present. Network is stubbed by
// overriding cooee_install_tool and cooee_fetch. Run with: node --test
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { execFileSync, spawnSync } = require("node:child_process");
const crypto = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { render } = require("../api/env/render");

const BODY = render("java").body.replace(/^main "\$@"$/m, ":");

function fakeJdk(home, major) {
  fs.mkdirSync(path.join(home, "bin"), { recursive: true });
  fs.writeFileSync(path.join(home, "bin", "java"), "#!/bin/sh\n", { mode: 0o755 });
  fs.writeFileSync(path.join(home, "release"), `JAVA_VERSION="${major}.0.10"\n`);
}

// Run module_java with `present` majors already in ~/.jdks. mise always fails,
// as it does with mise-java.jdx.dev blocked. `adoptium` is the major Adoptium's
// stubbed archive holds (null: Adoptium is blocked too).
function runJava(t, { args = "", present = [], pin = null, adoptium = null, checksum } = {}) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "cooee-ji-"));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  for (const major of present) fakeJdk(path.join(home, ".jdks", `jdk-${major}`), major);
  if (pin) {
    fs.mkdirSync(path.join(home, "gradle"));
    fs.writeFileSync(path.join(home, "gradle", "gradle-daemon-jvm.properties"), `toolchainVersion=${pin}\n`);
  }
  let fetch = "return 1";
  if (adoptium) {
    fakeJdk(path.join(home, "src", `jdk-${adoptium}`), adoptium);
    const archive = path.join(home, "jdk.tar.gz");
    execFileSync("tar", ["czf", archive, "-C", path.join(home, "src"), `jdk-${adoptium}`]);
    const sum = checksum ?? crypto.createHash("sha256").update(fs.readFileSync(archive)).digest("hex");
    const asset = (name, digest) => ({ checksum: digest, checksum_link: "https://example.test/sum", link: `https://example.test/${name}` });
    fs.writeFileSync(path.join(home, "assets.json"), JSON.stringify(
      [{ binary: { installer: asset("jdk.pkg", "00"), package: asset("jdk.tar.gz", sum) } }], null, 4));
    fetch = `case "$1" in
      https://api.adoptium.net/*/latest/${adoptium}/*) cp "$HOME/assets.json" "$2" ;;
      https://example.test/jdk.tar.gz) cp "$HOME/jdk.tar.gz" "$2" ;;
      *) return 1 ;;
    esac`;
  }
  // Only the JDKs this test made may be found: the runner has its own in /usr/lib/jvm.
  const input = `${BODY.replaceAll("/usr/lib/jvm/*", "/nonexistent/*").replaceAll("/opt/jdk* /opt/*jdk*", "")}
    cooee_install_tool() { return 1; }
    cooee_fetch() { ${fetch}; }
    for f in cooee_trust_cas_in_jdk cooee_jvm_proxy_opts cooee_jvm_utf8_opts cooee_gradle_props_jvm_flags \\
      cooee_gradle_daemon_idletimeout cooee_gradle_maven_mirror cooee_seed_gradle_wrapper cooee_build_brief_setup \\
      cooee_prefetch_gradle; do eval "$f() { :; }"; done
    command() { if [[ "$*" == "-v java" ]]; then local p; p=$(builtin command -v java) && [[ "$p" == "$HOME"/* ]] && echo "$p"; else builtin command "$@"; fi; }
    ( set -e; module_java ${args} ) <&0 &
    wait "$!" || exit 1
    . "$COOEE_PROFILE"; echo "JAVA_HOME=$JAVA_HOME"
  `;
  return {
    home,
    ...spawnSync("bash", [], {
      input, cwd: home, encoding: "utf8",
      env: { HOME: home, PATH: "/usr/bin:/bin", COOEE_JVM_LINK_DIR: path.join(home, "jvm") },
    }),
  };
}

test("a JDK mise can't resolve is installed from Adoptium", t => {
  const r = runJava(t, { present: [21], adoptium: 17 });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /trying Adoptium/);
  const installed = path.join(r.home, ".local/share/coo-ee/temurin-17");
  assert.equal(fs.realpathSync(path.join(r.home, ".jdks/cooee-17")), fs.realpathSync(installed));
  assert.match(r.stdout, /JAVA_HOME=.*17/);
  assert.match(r.stderr, /toolchains: 17 21/);
});

test("an Adoptium archive with the wrong checksum is not installed", t => {
  const r = runJava(t, { args: "17", adoptium: 17, checksum: "0".repeat(64) });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /Checksum mismatch/);
  assert.ok(!fs.existsSync(path.join(r.home, ".local/share/coo-ee/temurin-17")));
});

test("a default JDK that can't be installed is skipped while another is present", t => {
  const r = runJava(t, { present: [21] });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /couldn't install JDK 17, one of the defaults/);
  assert.match(r.stdout, /JAVA_HOME=.*jdk-21/);
  assert.match(r.stderr, /toolchains: 21\)/);
});

test("a requested JDK that can't be installed fails, naming the hosts to allow", t => {
  const r = runJava(t, { args: "17 21", present: [21] });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /couldn't install JDK 17\. Allow mise-java\.jdx\.dev/);
});

test("a project-pinned JDK that can't be installed fails", t => {
  assert.equal(runJava(t, { present: [21], pin: 17 }).status, 1);
});

test("no JDK installed and none present fails", t => {
  const r = runJava(t);
  assert.equal(r.status, 1);
  assert.match(r.stderr, /no JDK could be installed and none is present/);
});

test("the JDK metadata host is among the recommended hosts", () => {
  assert.match(BODY, /want_host mise-java\.jdx\.dev /);
});
