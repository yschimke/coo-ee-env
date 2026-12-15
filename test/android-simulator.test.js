// Tests for the `android-simulator` module's JDK finalizer: an existing
// COMPOSE_PREVIEW_SIMULATOR_JAVA survives a full provision, which starts the
// persisted profile afresh.
//
// Run with: node --test
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { render } = require("../api/env/render");

test("an existing simulator JDK is persisted again after the profile is reset", () => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "cooee-sim-home-"));
  // A stand-in JDK home: the finalizer only checks for an executable bin/java.
  const jdk = fs.mkdtempSync(path.join(os.tmpdir(), "cooee-sim-jdk-"));
  fs.mkdirSync(path.join(jdk, "bin"));
  fs.writeFileSync(path.join(jdk, "bin/java"), "#!/bin/sh\n");
  fs.chmodSync(path.join(jdk, "bin/java"), 0o755);

  const body = render("android-simulator").body.replace(/^main "\$@"$/m, ":");
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "cooee-sim-")), "reg.sh");
  fs.writeFileSync(file, `exec 2>&1\n${body}\ncooee_init_profile\ncooee_android_simulator_java\n`);
  execFileSync("bash", [file], {
    encoding: "utf8",
    env: {
      HOME: home,
      PATH: process.env.PATH,
      XDG_CONFIG_HOME: path.join(home, ".config"),
      COMPOSE_PREVIEW_SIMULATOR_JAVA: jdk,
    },
  });
  const profile = fs.readFileSync(path.join(home, ".config/coo-ee/env.sh"), "utf8");
  assert.match(profile, new RegExp(`COMPOSE_PREVIEW_SIMULATOR_JAVA=.*${jdk}`));
});
