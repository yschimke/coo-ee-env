// Tests for how the cloud JVM flags (proxy, extra-CA truststore, UTF-8) reach a
// build, and — just as important — how they DON'T.
//
// Harnesses replay their env files as unquoted shell, one KEY=value line per
// line, inlined into every command. JAVA_TOOL_OPTIONS is unavoidably
// space-separated and its nonProxyHosts value is pipe-separated, so forwarding
// it turns each later command into
//   JAVA_TOOL_OPTIONS=-Dhttp.proxyHost=p   # assignment
//   -Dhttp.proxyPort=8080                  # "command not found"
//   a | b | c                              # a pipeline of more not-founds
// for the rest of the session. So it stays shell-only, is restored to its entry
// value before exit, and Gradle gets the flags as systemProp lines in the
// user-dir gradle.properties (never org.gradle.jvmargs, which would replace
// every project's own).
//
// Run with: node --test
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { render } = require("../api/env/render");

const BODY = render("java").body.replace(/^main "\$@"$/m, ":");

/** `env` values of null delete that variable, so a test can run with it unset. */
function run(snippet, env = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "cooee-jf-"));
  const file = path.join(dir, "reg.sh");
  fs.writeFileSync(file, `${BODY}\n${snippet}\n`);
  const merged = { ...process.env, ...env };
  for (const [k, v] of Object.entries(env)) if (v === null) delete merged[k];
  return execFileSync("bash", [file], { encoding: "utf8", env: merged }).trim();
}

function scratch(name) {
  return fs.mkdtempSync(path.join(os.tmpdir(), `cooee-${name}-`));
}

test("JAVA_TOOL_OPTIONS is never written to a harness env file", () => {
  const out = run(`
    export CLAUDE_ENV_FILE="$(mktemp)"
    COOEE_PROFILE="$(mktemp)"; COOEE_HARNESS_ENV="$(mktemp)"
    add_env JAVA_TOOL_OPTIONS "-Dhttp.proxyHost=p -Dhttp.nonProxyHosts=a|b"
    add_env ANDROID_HOME /opt/android-sdk
    cat "$CLAUDE_ENV_FILE"
  `);
  assert.equal(out, "ANDROID_HOME=/opt/android-sdk");
});

test("…nor to the replayable harness-env mirror", () => {
  const harness = path.join(scratch("h"), "env.harness");
  const out = run(`
    COOEE_PROFILE="$(mktemp)"; COOEE_HARNESS_ENV="${harness}"
    add_env JAVA_TOOL_OPTIONS "-Dhttp.proxyHost=p -Dx=y"
    add_env LANG C.UTF-8
    cat "${harness}"
  `);
  assert.equal(out, "LANG=C.UTF-8");
});

test("but it IS exported for this run and persisted, shell-quoted, to the profile", () => {
  const profile = path.join(scratch("p"), "env.sh");
  const out = run(`
    COOEE_PROFILE="${profile}"; COOEE_HARNESS_ENV="$(mktemp)"
    add_env JAVA_TOOL_OPTIONS "-Dhttp.proxyHost=p -Dhttp.nonProxyHosts=a|b"
    echo "live=[$JAVA_TOOL_OPTIONS]"
  `);
  assert.equal(out, "live=[-Dhttp.proxyHost=p -Dhttp.nonProxyHosts=a|b]");

  // The persisted line must survive a re-source with the value intact — which is
  // exactly what quoting buys, and what the harness path lacks.
  const back = run(`
    unset JAVA_TOOL_OPTIONS
    . "${profile}"
    echo "restored=[$JAVA_TOOL_OPTIONS]"
  `);
  assert.equal(back, "restored=[-Dhttp.proxyHost=p -Dhttp.nonProxyHosts=a|b]");
});

test("the profile line is a single assignment, not shell-splittable", () => {
  const profile = path.join(scratch("p"), "env.sh");
  run(`
    COOEE_PROFILE="${profile}"; COOEE_HARNESS_ENV="$(mktemp)"
    add_env JAVA_TOOL_OPTIONS "-Da=1 -Db=2"
  `);
  const line = fs.readFileSync(profile, "utf8").trim();
  // %q quoting — the value must not sit bare with a space in it.
  assert.ok(!/^export JAVA_TOOL_OPTIONS=-Da=1 -Db=2$/.test(line), `unquoted: ${line}`);
});

test("JAVA_TOOL_OPTIONS is restored to its entry value", () => {
  const out = run(`
    COOEE_PROFILE="$(mktemp)"; COOEE_HARNESS_ENV="$(mktemp)"
    cooee_add_jvm_flag "-Dfile.encoding=UTF-8"
    echo "during=[$JAVA_TOOL_OPTIONS]"
    cooee_restore_java_tool_options
    echo "after=[$JAVA_TOOL_OPTIONS]"
  `, { JAVA_TOOL_OPTIONS: "-Doriginal=1" });
  assert.equal(out, "during=[-Doriginal=1 -Dfile.encoding=UTF-8]\nafter=[-Doriginal=1]");
});

test("an unset JAVA_TOOL_OPTIONS is restored to unset, not to empty", () => {
  const out = run(`
    COOEE_PROFILE="$(mktemp)"; COOEE_HARNESS_ENV="$(mktemp)"
    cooee_add_jvm_flag "-Dfile.encoding=UTF-8"
    cooee_restore_java_tool_options
    [ -n "\${JAVA_TOOL_OPTIONS+x}" ] && echo set || echo unset
  `, { JAVA_TOOL_OPTIONS: null });
  assert.equal(out, "unset");
});

test("cooee_add_jvm_flag records flags for the Gradle pin", () => {
  const out = run(`
    COOEE_PROFILE="$(mktemp)"; COOEE_HARNESS_ENV="$(mktemp)"
    cooee_add_jvm_flag "-Djavax.net.ssl.trustStore=/s/cacerts"
    cooee_add_jvm_flag "-Dhttp.proxyHost=p" "-Dhttp.proxyPort=8080"
    echo "$COOEE_JVM_FLAGS"
  `);
  assert.equal(out, "-Djavax.net.ssl.trustStore=/s/cacerts -Dhttp.proxyHost=p -Dhttp.proxyPort=8080");
});

function pin(guh, flags, extra = "") {
  return run(`
    GRADLE_USER_HOME="${guh}"
    COOEE_JVM_FLAGS="${flags}"
    ${extra}
    cooee_gradle_props_jvm_flags >/dev/null
    cat "${guh}/gradle.properties"
  `);
}

test("the flags land as systemProp lines, never on org.gradle.jvmargs", () => {
  const guh = scratch("guh");
  const out = pin(guh, "-Dfile.encoding=UTF-8 -Dhttp.proxyHost=p -Dhttp.nonProxyHosts=localhost|*.svc");
  assert.equal(
    out,
    "systemProp.file.encoding=UTF-8\nsystemProp.http.proxyHost=p\nsystemProp.http.nonProxyHosts=localhost|*.svc",
  );
  // A user-dir org.gradle.jvmargs would replace every project's own (its -Xmx).
  assert.ok(!out.includes("org.gradle.jvmargs"), out);
});

test("a project's heap setting is no longer overridden: no user-dir jvmargs is created", () => {
  const guh = scratch("guh");
  fs.writeFileSync(path.join(guh, "gradle.properties"), "org.gradle.caching=true\n");
  const out = pin(guh, "-Djavax.net.ssl.trustStore=/s/cacerts");
  assert.equal(out, "org.gradle.caching=true\nsystemProp.javax.net.ssl.trustStore=/s/cacerts");
});

test("the jvmargs line an earlier version wrote is removed", () => {
  const guh = scratch("guh");
  fs.writeFileSync(
    path.join(guh, "gradle.properties"),
    "org.gradle.jvmargs=-Djavax.net.ssl.trustStore=/s/cacerts -Dfile.encoding=UTF-8\n" +
      "systemProp.org.gradle.internal.network.retry.max.attempts=6\n",
  );
  const out = pin(guh, "-Djavax.net.ssl.trustStore=/s/cacerts -Dfile.encoding=UTF-8");
  assert.equal(
    out,
    "systemProp.org.gradle.internal.network.retry.max.attempts=6\n" +
      "systemProp.javax.net.ssl.trustStore=/s/cacerts\nsystemProp.file.encoding=UTF-8",
  );
});

test("…even with a stale value from an earlier session (another proxy port)", () => {
  const guh = scratch("guh");
  fs.writeFileSync(
    path.join(guh, "gradle.properties"),
    "org.gradle.jvmargs=-Dhttps.proxyHost=p -Dhttps.proxyPort=1111\n",
  );
  const out = pin(guh, "-Dhttps.proxyHost=p -Dhttps.proxyPort=2222");
  assert.equal(out, "systemProp.https.proxyHost=p\nsystemProp.https.proxyPort=2222");
});

test("on the user's own jvmargs line only our flags come off; theirs stay", () => {
  const guh = scratch("guh");
  fs.writeFileSync(
    path.join(guh, "gradle.properties"),
    "org.gradle.jvmargs=-Xmx4g -Dfile.encoding=UTF-8 -Dhttp.proxyHost=p\n",
  );
  const out = pin(guh, "-Dfile.encoding=UTF-8 -Dhttp.proxyHost=p");
  assert.equal(
    out,
    "org.gradle.jvmargs=-Xmx4g\nsystemProp.file.encoding=UTF-8\nsystemProp.http.proxyHost=p",
  );
});

test("a user's jvmargs line without our flags is left exactly as it was", () => {
  const guh = scratch("guh");
  fs.writeFileSync(path.join(guh, "gradle.properties"), "org.gradle.jvmargs=-Xmx4g -XX:+UseG1GC\n");
  const out = pin(guh, "-Dhttp.proxyHost=p");
  assert.equal(out, "org.gradle.jvmargs=-Xmx4g -XX:+UseG1GC\nsystemProp.http.proxyHost=p");
});

test("a property the user already set is never overridden", () => {
  const guh = scratch("guh");
  fs.writeFileSync(
    path.join(guh, "gradle.properties"),
    "org.gradle.jvmargs=-Xmx4g -Dfile.encoding=ISO-8859-1\nsystemProp.http.proxyHost=mine\n",
  );
  const out = pin(guh, "-Dfile.encoding=UTF-8 -Dhttp.proxyHost=p -Dhttp.proxyPort=8080");
  // Their charset (on their jvmargs) and their proxy host (a systemProp) survive;
  // the one they hadn't set is still added.
  assert.equal(
    out,
    "org.gradle.jvmargs=-Xmx4g -Dfile.encoding=ISO-8859-1\nsystemProp.http.proxyHost=mine\n" +
      "systemProp.http.proxyPort=8080",
  );
});

test("re-running adds nothing once every flag is present", () => {
  const guh = scratch("guh");
  const twice = `
    GRADLE_USER_HOME="${guh}"
    COOEE_JVM_FLAGS="-Dfile.encoding=UTF-8 -Dhttp.proxyHost=p"
    cooee_gradle_props_jvm_flags >/dev/null
    cooee_gradle_props_jvm_flags >/dev/null
    cat "${guh}/gradle.properties"
  `;
  assert.equal(run(twice), "systemProp.file.encoding=UTF-8\nsystemProp.http.proxyHost=p");
});

test("a proxy port an earlier session wrote is refreshed when the proxy moves", () => {
  const guh = scratch("guh");
  fs.writeFileSync(path.join(guh, "gradle.properties"), "org.gradle.caching=true\n");
  pin(guh, "-Dhttp.proxyHost=127.0.0.1 -Dhttps.proxyHost=127.0.0.1 -Dhttp.proxyPort=46169 -Dhttps.proxyPort=46169 -Dfile.encoding=UTF-8");
  const out = pin(guh, "-Dhttp.proxyHost=127.0.0.1 -Dhttps.proxyHost=127.0.0.1 -Dhttp.proxyPort=37959 -Dhttps.proxyPort=37959 -Dfile.encoding=UTF-8");
  // Refreshed in place: same lines, same order, the new port.
  assert.equal(
    out,
    "org.gradle.caching=true\nsystemProp.http.proxyHost=127.0.0.1\nsystemProp.https.proxyHost=127.0.0.1\n" +
      "systemProp.http.proxyPort=37959\nsystemProp.https.proxyPort=37959\nsystemProp.file.encoding=UTF-8",
  );
});

test("a box provisioned before the record existed gets its stale proxy port refreshed", () => {
  const guh = scratch("guh");
  fs.writeFileSync(
    path.join(guh, "gradle.properties"),
    "systemProp.http.proxyHost=127.0.0.1\nsystemProp.https.proxyHost=127.0.0.1\n" +
      "systemProp.http.proxyPort=46169\nsystemProp.https.proxyPort=46169\n" +
      "systemProp.http.nonProxyHosts=localhost|127.0.0.1\n",
  );
  const out = pin(
    guh,
    "-Dhttp.proxyHost=127.0.0.1 -Dhttps.proxyHost=127.0.0.1 -Dhttp.proxyPort=37959 -Dhttps.proxyPort=37959 -Dhttp.nonProxyHosts=localhost|127.0.0.1|*.svc",
  );
  assert.equal(
    out,
    "systemProp.http.proxyHost=127.0.0.1\nsystemProp.https.proxyHost=127.0.0.1\n" +
      "systemProp.http.proxyPort=37959\nsystemProp.https.proxyPort=37959\n" +
      "systemProp.http.nonProxyHosts=localhost|127.0.0.1|*.svc",
  );
});

test("a line we wrote that the user has since edited is theirs", () => {
  const guh = scratch("guh");
  const props = path.join(guh, "gradle.properties");
  pin(guh, "-Dfile.encoding=UTF-8 -Dhttp.proxyHost=p -Dhttp.proxyPort=1111");
  fs.writeFileSync(props, fs.readFileSync(props, "utf8").replace("proxyPort=1111", "proxyPort=9999"));
  const out = pin(guh, "-Dfile.encoding=UTF-8 -Dhttp.proxyHost=p -Dhttp.proxyPort=2222");
  assert.equal(out, "systemProp.file.encoding=UTF-8\nsystemProp.http.proxyHost=p\nsystemProp.http.proxyPort=9999");
});

test("a user's line that happens to match today's value is not claimed", () => {
  const guh = scratch("guh");
  const props = path.join(guh, "gradle.properties");
  // A record exists (from file.encoding); the user pinned the proxy themselves.
  pin(guh, "-Dfile.encoding=UTF-8");
  fs.appendFileSync(props, "systemProp.http.proxyHost=p\nsystemProp.http.proxyPort=1111\n");
  pin(guh, "-Dfile.encoding=UTF-8 -Dhttp.proxyHost=p -Dhttp.proxyPort=1111");
  const out = pin(guh, "-Dfile.encoding=UTF-8 -Dhttp.proxyHost=p -Dhttp.proxyPort=2222");
  assert.equal(out, "systemProp.file.encoding=UTF-8\nsystemProp.http.proxyHost=p\nsystemProp.http.proxyPort=1111");
});

test("migration checks each protocol's own host: a user's https proxy stays", () => {
  const guh = scratch("guh");
  fs.writeFileSync(
    path.join(guh, "gradle.properties"),
    "systemProp.http.proxyHost=127.0.0.1\nsystemProp.http.proxyPort=46169\n" +
      "systemProp.https.proxyHost=corporate.proxy\nsystemProp.https.proxyPort=3128\n",
  );
  const out = pin(
    guh,
    "-Dhttp.proxyHost=127.0.0.1 -Dhttps.proxyHost=127.0.0.1 -Dhttp.proxyPort=37959 -Dhttps.proxyPort=37959",
  );
  assert.equal(
    out,
    "systemProp.http.proxyHost=127.0.0.1\nsystemProp.http.proxyPort=37959\n" +
      "systemProp.https.proxyHost=corporate.proxy\nsystemProp.https.proxyPort=3128",
  );
});

function idle(guh, extra) {
  return run(`
    GRADLE_USER_HOME="${guh}"
    ${extra}
    cooee_gradle_daemon_idletimeout >/dev/null
    cat "${guh}/gradle.properties" 2>/dev/null || echo "(no file)"
  `);
}

test("in an agent sandbox idle Gradle daemons stop after 15 minutes", () => {
  assert.equal(idle(scratch("guh"), "COOEE_PROVIDER=claude"), "org.gradle.daemon.idletimeout=900000");
});

test("outside one, Gradle's default idle timeout is left alone", () => {
  assert.equal(idle(scratch("guh"), "COOEE_PROVIDER=unknown"), "(no file)");
});

test("COOEE_GRADLE_DAEMON_IDLE_MS sets it anywhere, and 0 turns it off", () => {
  assert.equal(
    idle(scratch("guh"), "COOEE_PROVIDER=unknown; COOEE_GRADLE_DAEMON_IDLE_MS=600000"),
    "org.gradle.daemon.idletimeout=600000",
  );
  assert.equal(idle(scratch("guh"), "COOEE_PROVIDER=claude; COOEE_GRADLE_DAEMON_IDLE_MS=0"), "(no file)");
});

test("an idle timeout already in gradle.properties wins", () => {
  const guh = scratch("guh");
  fs.writeFileSync(path.join(guh, "gradle.properties"), "org.gradle.daemon.idletimeout=10800000\n");
  assert.equal(idle(guh, "COOEE_PROVIDER=claude"), "org.gradle.daemon.idletimeout=10800000");
});

test("COOEE_NO_GRADLE_PROPS=1 leaves gradle.properties alone", () => {
  const guh = scratch("guh");
  const out = run(`
    GRADLE_USER_HOME="${guh}"
    COOEE_NO_GRADLE_PROPS=1
    COOEE_JVM_FLAGS="-Dfile.encoding=UTF-8"
    cooee_gradle_props_jvm_flags >/dev/null
    COOEE_PROVIDER=claude cooee_gradle_daemon_idletimeout >/dev/null
    [ -e "${guh}/gradle.properties" ] && echo written || echo untouched
  `);
  assert.equal(out, "untouched");
});

test("a gradle.properties without a final newline is not glued onto", () => {
  const guh = scratch("guh");
  fs.writeFileSync(path.join(guh, "gradle.properties"), "org.gradle.jvmargs=-Xmx4g");
  const out = run(`
    GRADLE_USER_HOME="${guh}"
    COOEE_JVM_FLAGS="-Dfile.encoding=UTF-8"
    cooee_gradle_props_jvm_flags >/dev/null
    COOEE_PROVIDER=claude cooee_gradle_daemon_idletimeout >/dev/null
    cat "${guh}/gradle.properties"
  `);
  assert.equal(
    out,
    "org.gradle.jvmargs=-Xmx4g\nsystemProp.file.encoding=UTF-8\norg.gradle.daemon.idletimeout=900000",
  );
});

test("the proxy flags are worked out without touching JAVA_TOOL_OPTIONS", () => {
  const out = run(`
    cooee_jvm_proxy_flags
    echo "jto=[\${JAVA_TOOL_OPTIONS:-}]"
  `, {
    HTTPS_PROXY: "http://user:pw@proxy.local:3128",
    NO_PROXY: ".svc,example.com",
    JAVA_TOOL_OPTIONS: null,
    https_proxy: null, HTTP_PROXY: null, http_proxy: null, no_proxy: null,
  });
  assert.equal(
    out,
    "-Dhttp.proxyHost=proxy.local -Dhttps.proxyHost=proxy.local -Dhttp.proxyPort=3128 " +
      "-Dhttps.proxyPort=3128 -Dhttp.nonProxyHosts=localhost|127.0.0.1|[::1]|*.svc|example.com\njto=[]",
  );
});

test("the fast path retires an earlier version's jvmargs line and pins the current flags", () => {
  const guh = scratch("guh");
  const home = scratch("home");
  fs.mkdirSync(path.join(home, ".config/coo-ee"), { recursive: true });
  fs.writeFileSync(path.join(home, ".config/coo-ee/cacerts"), "");
  const store = path.join(home, ".config/coo-ee/cacerts");
  fs.writeFileSync(
    path.join(guh, "gradle.properties"),
    `org.gradle.jvmargs=-Djavax.net.ssl.trustStore=${store} -Dhttps.proxyHost=p -Dhttps.proxyPort=1111 -Dfile.encoding=UTF-8\n`,
  );
  const out = run(`
    GRADLE_USER_HOME="${guh}"; HOME="${home}"; COOEE_PROVIDER=claude
    cooee_gradle_props_fastpath >/dev/null
    cat "${guh}/gradle.properties"
  `, {
    HTTPS_PROXY: "http://p:2222", https_proxy: null, HTTP_PROXY: null, http_proxy: null,
    NO_PROXY: null, no_proxy: null,
  });
  assert.equal(
    out,
    [
      `systemProp.javax.net.ssl.trustStore=${store}`,
      "systemProp.http.proxyHost=p",
      "systemProp.https.proxyHost=p",
      "systemProp.http.proxyPort=2222",
      "systemProp.https.proxyPort=2222",
      "systemProp.http.nonProxyHosts=localhost|127.0.0.1|[::1]",
      "systemProp.file.encoding=UTF-8",
      "org.gradle.daemon.idletimeout=900000",
    ].join("\n"),
  );
});

test("the fast path runs the gradle.properties fixup", () => {
  const footer = fs.readFileSync(path.join(__dirname, "../modules/_footer.sh"), "utf8");
  const fast = footer.slice(footer.indexOf("if cooee_already_provisioned; then"));
  assert.ok(fast.slice(0, fast.indexOf("return 0")).includes("cooee_gradle_props_fastpath"));
});
