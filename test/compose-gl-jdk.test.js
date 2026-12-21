const { test } = require("node:test");
const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { render } = require("../api/env/render");

const BODY = render("compose").body.replace(/^main "\$@"$/m, ":");

function run(snippet, env = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "cooee-gl-"));
  const file = path.join(dir, "reg.sh");
  fs.writeFileSync(file, `${BODY}\n${snippet}\n`);
  return execFileSync("bash", [file], {
    encoding: "utf8",
    // GRADLE_USER_HOME defaults to a scratch dir, never the real ~/.gradle: the footer hook
    // writes an init script there and rewrites gradle.properties, so a test that forgot to
    // point it somewhere safe would provision the machine running the suite. A snippet that
    // sets it itself still wins.
    env: { ...process.env, GRADLE_USER_HOME: path.join(dir, "gradle-user-home"), ...env },
  }).trim();
}

function scratch(name) {
  return fs.mkdtempSync(path.join(os.tmpdir(), `cooee-${name}-`));
}
// ---------------------------------------------------------------------------
// org.gradle.java.home. Pinning the wrapper there was how the daemon used to be
// given the GL libs, and Gradle 9 rejects the daemon it produces outright — the
// daemon reports java.home from the REAL JDK (where its libjli lives), so the
// context check can never match the wrapper path that asked for it, and every
// daemon build in the session dies with "The newly created daemon process has a
// different context than expected". Warm boxes still carry the line.
// ---------------------------------------------------------------------------

test("our own wrapper pin is removed, and the rest of the file is left intact", () => {
  const guh = scratch("guh");
  fs.writeFileSync(
    path.join(guh, "gradle.properties"),
    "org.gradle.jvmargs=-Xmx2g\norg.gradle.java.home=/wrap/17\norg.gradle.caching=true\n",
  );
  const out = run(`
    GRADLE_USER_HOME="${guh}"
    COOEE_JDK_GL_DIR=/wrap
    cooee_gradle_props_unpin_java_home >/dev/null
    cat "${guh}/gradle.properties"
  `);
  assert.equal(out, "org.gradle.jvmargs=-Xmx2g\norg.gradle.caching=true");
});

test("someone else's org.gradle.java.home is never touched", () => {
  const guh = scratch("guh2");
  fs.writeFileSync(path.join(guh, "gradle.properties"), "org.gradle.java.home=/opt/my/jdk\n");
  const out = run(`
    GRADLE_USER_HOME="${guh}"
    COOEE_JDK_GL_DIR=/wrap
    cooee_gradle_props_unpin_java_home >/dev/null
    cat "${guh}/gradle.properties"
  `);
  assert.equal(out, "org.gradle.java.home=/opt/my/jdk");
});
