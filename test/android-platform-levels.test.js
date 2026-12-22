// Tests for how the android module reads platform params — in particular the
// minor-versioned levels (37.0) that API 37+ ships under.
//
// The bug these pin down: `cooee_android_levels` matched integers only, so
// `android[37.0]` was dropped and the module quietly installed the default
// platform instead. A container provisioned "successfully" with the wrong SDK,
// and the build discovered it much later.
//
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { render } = require("../api/env/render");

function evalRendered(seg, snippet, env = {}) {
  const body = render(seg).body.replace(/^main "\$@"$/m, ":");
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "cooee-andlvl-"));
  const file = path.join(dir, "reg.sh");
  fs.writeFileSync(file, `exec 2>&1\n${body}\n${snippet}\n`);
  try {
    return execFileSync("bash", [file], {
      encoding: "utf8",
      env: { ...process.env, ...env },
    }).trim();
  } catch (err) {
    if (err.stdout == null) throw err;
    return String(err.stdout).trim();
  }
}

function androidExpr(seg, env = {}) {
  const bin = fs.mkdtempSync(path.join(os.tmpdir(), "cooee-sdkmanagerstub-"));
  // The installer prefers the SDK-local executable over PATH. Never call
  // the runner's real SDK, even when Actions exports both SDK variables.
  const sdk = path.join(bin, "sdk");
  const tools = path.join(sdk, "cmdline-tools", "latest", "bin");
  fs.mkdirSync(tools, { recursive: true });
  const capture = path.join(bin, "args");
  fs.writeFileSync(
    path.join(tools, "sdkmanager"),
    `#!/bin/bash
# Keep the first request; the ones after it retry its packages one by one.
[[ -s "${capture}" ]] || printf '%s\\n' "$@" > "${capture}"
exit 1
`,
  );
  fs.chmodSync(path.join(tools, "sdkmanager"), 0o755);
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "cooee-andhome-"));
  const out = evalRendered(
    seg,
    `cooee_sdk_is_complete() { return 1; }
     args=(); [[ -n "\${_MODULE_PARAMS[android]:-}" ]] && IFS="," read -r -a args <<< "\${_MODULE_PARAMS[android]}"
     module_android "\${args[@]}" || true`,
    // Keep the sdk.dir pin off the real checkouts beside this one: it would
    // point their Gradle builds at this stub.
    { ANDROID_HOME: sdk, ANDROID_SDK_ROOT: sdk, HOME: home, COOEE_CHECKOUTS_DIR: home, CLAUDE_PROJECT_DIR: home, ...env },
  );
  const expr = fs.readFileSync(capture, "utf8");
  return {
    log: out,
    platforms: [...expr.matchAll(/platforms;android-(\S+)/g)].map(m => m[1]),
    buildTools: [...expr.matchAll(/build-tools;(\S+)/g)].map(m => m[1]),
  };
}

// --- the parser -------------------------------------------------------------

test("a minor-versioned level survives the parser", () => {
  const out = evalRendered("android", `cooee_android_levels 37.0 | tr '\\n' ' '`);
  assert.equal(out, "37.0");
});

test("plain, wear and minor-versioned levels all parse, deduped in order", () => {
  const out = evalRendered("android", `cooee_android_levels 36 37.0 wear-33 36 | tr '\\n' ' '`);
  assert.equal(out, "36 37.0 33");
});

test("wear carries a minor version too", () => {
  const out = evalRendered("android", `cooee_android_levels wear-33.1 | tr '\\n' ' '`);
  assert.equal(out, "33.1");
});

test("a param that names no level is reported, not silently dropped", () => {
  const out = evalRendered("android", `cooee_android_unknown_params 36 37.0 wear-33 banana 1.2.3 | tr '\\n' ' '`);
  assert.equal(out, "banana 1.2.3");
});

// --- what sdkmanager is actually asked for ----------------------------------

test("android[37.0] asks sdkmanager for 37.0, not the default platform", () => {
  const { platforms } = androidExpr("android[37.0]");
  assert.deepEqual(platforms, ["37.0"]);
});

test("android[36] and a bare request are unchanged", () => {
  assert.deepEqual(androidExpr("android[36]").platforms, ["36"]);
  assert.deepEqual(androidExpr("android").platforms, ["36"]);
});

test("a mixed request keeps every level, minor version included", () => {
  const { platforms } = androidExpr("android[36,37.0,wear-33]");
  assert.deepEqual(platforms, ["36", "37.0", "33"]);
});

test("an unrecognized param warns and falls back to the default", () => {
  const { log, platforms } = androidExpr("android[banana]");
  assert.match(log, /ignoring unrecognized platform param\(s\): banana/);
  assert.deepEqual(platforms, ["36"]);
});

test("a bare API 37 is flagged as the wrong spelling, but still passed through", () => {
  const { log, platforms } = androidExpr("android[37]");
  assert.match(log, /did you mean 37\.0\?/);
  assert.deepEqual(platforms, ["37"], "sdkmanager stays the source of truth on which keys exist");
});

// --- build-tools ------------------------------------------------------------

test("a platform newer than the default raises the build-tools revision", () => {
  assert.deepEqual(androidExpr("android[37.0]").buildTools, ["37.0.0"]);
  assert.deepEqual(androidExpr("android[36,37.0]").buildTools, ["37.0.0"]);
});

test("older and default platforms keep the default build-tools", () => {
  assert.deepEqual(androidExpr("android[30]").buildTools, ["36.0.0"]);
  assert.deepEqual(androidExpr("android[36]").buildTools, ["36.0.0"]);
});

test("an explicit build-tools pin is honored exactly", () => {
  const { buildTools } = androidExpr("android[37.0]", { COOEE_ANDROID_BUILD_TOOLS: "36.0.0" });
  assert.deepEqual(buildTools, ["36.0.0"]);
});
