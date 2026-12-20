// Tests for the Maven Central mirror + network-retry settings the java module
// writes into the Gradle user home (cooee_gradle_maven_mirror). These exercise
// the *rendered* bash against a scratch GRADLE_USER_HOME, never the real one.
// Run with: node --test
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { render } = require("../api/env/render");

const BODY = render("java").body.replace(/^main "\$@"$/m, ":");
const INIT = "init.d/cooee-maven-mirror.init.gradle";
const ATTEMPTS = "systemProp.org.gradle.internal.network.retry.max.attempts";
const BACKOFF = "systemProp.org.gradle.internal.network.retry.initial.backOff";

function scratch() {
  return fs.mkdtempSync(path.join(os.tmpdir(), "cooee-mirror-"));
}

function run(guh, env = {}) {
  const file = path.join(scratch(), "reg.sh");
  fs.writeFileSync(file, `${BODY}\ncooee_gradle_maven_mirror >/dev/null 2>&1\n`);
  execFileSync("bash", [file], {
    encoding: "utf8",
    env: { ...process.env, GRADLE_USER_HOME: guh, ...env },
  });
}

const props = (guh) => fs.readFileSync(path.join(guh, "gradle.properties"), "utf8");

test("writes the mirror init script and the retry properties", () => {
  const guh = scratch();
  run(guh);
  const init = fs.readFileSync(path.join(guh, INIT), "utf8");
  assert.match(init, /def mirrorUrl = 'https:\/\/maven-central\.storage-download\.googleapis\.com\/maven2\/'/);
  assert.match(init, /repos\.addFirst\(m\)/);
  assert.match(init, /def googleOnly = \['androidx'\]/);
  assert.match(init, /hostOf\(r\) == 'plugins\.gradle\.org'/);
  // Groovy's own interpolation survives the bash heredoc.
  assert.match(init, /Maven mirror not applied: \$\{t\}/);
  assert.equal(props(guh), `${ATTEMPTS}=6\n${BACKOFF}=2000\n`);
});

test("re-running is idempotent and keeps the user's own values", () => {
  const guh = scratch();
  fs.writeFileSync(path.join(guh, "gradle.properties"), `org.gradle.caching=true\n${ATTEMPTS}=10\n`);
  run(guh);
  run(guh);
  assert.equal(props(guh), `org.gradle.caching=true\n${ATTEMPTS}=10\n${BACKOFF}=2000\n`);
});

test("COOEE_NO_MAVEN_MIRROR retires the init script but keeps the retries", () => {
  const guh = scratch();
  run(guh);
  run(guh, { COOEE_NO_MAVEN_MIRROR: "1" });
  assert.ok(!fs.existsSync(path.join(guh, INIT)));
  assert.match(props(guh), new RegExp(`${ATTEMPTS.replace(/\./g, "\\.")}=6`));
});

test("COOEE_NO_GRADLE_INIT skips only the init script", () => {
  const guh = scratch();
  run(guh, { COOEE_NO_GRADLE_INIT: "1" });
  assert.ok(!fs.existsSync(path.join(guh, INIT)));
  assert.ok(fs.existsSync(path.join(guh, "gradle.properties")));
});

test("COOEE_NO_GRADLE_PROPS writes nothing at all", () => {
  const guh = scratch();
  run(guh, { COOEE_NO_GRADLE_PROPS: "1" });
  assert.deepEqual(fs.readdirSync(guh), []);
});

test("COOEE_MAVEN_MIRROR_URL overrides the mirror", () => {
  const guh = scratch();
  run(guh, { COOEE_MAVEN_MIRROR_URL: "https://mirror.example/maven2/" });
  assert.match(fs.readFileSync(path.join(guh, INIT), "utf8"), /def mirrorUrl = 'https:\/\/mirror\.example\/maven2\/'/);
});

test("routes through a Maven cache only when the environment configures one", () => {
  const guh = scratch();
  // Set at provision time: still nothing baked in. The script reads the variables when Gradle runs.
  run(guh, { COO_MAVEN_URL: "https://cache.example/", COO_MAVEN_USER: "u", COO_MAVEN_TOKEN: "sekrit" });
  const init = fs.readFileSync(path.join(guh, INIT), "utf8");
  assert.doesNotMatch(init, /cache\.example|sekrit/);
  assert.doesNotMatch(init, /maven\.coo\.ee/);
  for (const name of ["COO_MAVEN_URL", "COO_MAVEN_USER", "COO_MAVEN_TOKEN"]) {
    assert.match(init, new RegExp(`envOf\\('${name}'\\)`));
  }
  assert.match(init, /def cacheOn = cacheBase && cacheUser && cacheToken/);
  assert.match(init, /'repo\.maven\.apache\.org': 'central'/);
  assert.match(init, /'dl\.google\.com': 'google'/);
  assert.match(init, /'plugins\.gradle\.org': 'gradle-plugins'/);
  // Groovy's interpolation of the routed URL survives the bash heredoc.
  assert.match(init, /r\.url = "\$\{cacheBase\}\/\$\{path\}"/);
  // The GCS mirror is only added while no cache is configured.
  assert.match(init, /if \(cacheOn \|\| !isCentral\(r\)/);
});

test("handles repositories already declared when a handler is wired", () => {
  const guh = scratch();
  run(guh);
  const init = fs.readFileSync(path.join(guh, INIT), "utf8");
  // An init script passed with -I runs first and can add Central before init.d wires the handler.
  assert.match(init, /def existing = repos\.toList\(\)\n\s*repos\.whenObjectAdded\(handle\)\n\s*existing\.each\(handle\)/);
});

const initOf = (guh) => fs.readFileSync(path.join(guh, INIT), "utf8");

test("the Kotlin/Native toolchain bypasses the private cache by default", () => {
  const guh = scratch();
  run(guh);
  const init = initOf(guh);
  assert.match(init, /def cacheBypass = \['org\.jetbrains\.kotlin:kotlin-native-prebuilt'\]/);
  // Excluded from every repository the cache takes over, and served only by the bypass.
  assert.match(init, /c\.excludeModule\(g, n\)/);
  assert.match(init, /b\.url = mirrorUrl/);
  assert.match(init, /c\.includeModule\(g, n\)/);
  assert.match(init, /if \(upstream\.containsKey\(r\)\) addBypass\(repos\)/);
});

test("COOEE_MAVEN_CACHE_BYPASS replaces the list and drops malformed entries", () => {
  const guh = scratch();
  run(guh, { COOEE_MAVEN_CACHE_BYPASS: "com.example:big-tool, not-a-module,org.ex:other" });
  assert.match(initOf(guh), /def cacheBypass = \['com\.example:big-tool', 'org\.ex:other'\]/);
});

test("an empty COOEE_MAVEN_CACHE_BYPASS turns the bypass off", () => {
  const guh = scratch();
  run(guh, { COOEE_MAVEN_CACHE_BYPASS: "" });
  assert.match(initOf(guh), /def cacheBypass = \[\]/);
});

test("puts the cache's token-free /cached view in front, from COO_MAVEN_URL alone", () => {
  const guh = scratch();
  run(guh, { COO_MAVEN_URL: "https://cache.example/" });
  const init = initOf(guh);
  // Still no host baked in: the view hangs off COO_MAVEN_URL, read when Gradle runs.
  assert.doesNotMatch(init, /cache\.example|maven\.coo\.ee/);
  assert.match(init, /def cachedBase = cacheBase \? "\$\{cacheBase\}\/cached" : ''/);
  assert.match(init, /envOf\('COO_MAVEN_CACHED'\)/);
  // Probed once per build (shared by included builds), with short timeouts, expecting exactly a 404.
  assert.match(init, /extra\.has\('cooeeMavenCachedUsable'\)/);
  assert.match(init, /c\.connectTimeout = 3000/);
  assert.match(init, /c\.readTimeout = 3000/);
  assert.match(init, /usable = c\.responseCode == 404/);
  assert.match(init, /gradle\.startParameter\.offline/);
  // Releases only, the bypass modules excluded, and kept ahead of everything, the GCS mirror included.
  assert.match(init, /mc\.releasesOnly\(\)/);
  assert.match(init, /mc\.excludeModule\(g, n\)/);
  assert.match(init, /m\.url = "\$\{cachedBase\}\/\$\{path\}"/);
  assert.match(init, /addCached\(repos, cachedPath\)\n\s*frontCached\(repos\)/);
  // Only for handlers that declare Central, Google Maven or the portal: read before routing rewrites the URL.
  assert.match(init, /def cachedPath = isCached\(r\) \? null : cachePaths\[hostOf\(r\)\]/);
});

