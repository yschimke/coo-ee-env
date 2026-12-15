// Tests for the `agent-plugins` module: it installs through the `claude` CLI when
// there is one, declares the marketplace + enabled plugins in settings.json when
// there is not, honours COOEE_AGENT_PLUGINS, and leaves the combined plugin's
// overlap alone. `claude` is a stub on PATH — no network.
//
// Run with: node --test
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { render } = require("../api/env/render");

const tmp = (p) => fs.mkdtempSync(path.join(os.tmpdir(), p));

/** A PATH dir with a `claude` stub that logs its args and fakes an install. */
function claudeStub(home) {
  const dir = tmp("cooee-ap-bin-");
  const log = path.join(dir, "calls.log");
  fs.writeFileSync(
    path.join(dir, "claude"),
    `#!/bin/sh
echo "$*" >> "${log}"
if [ "$2" = install ]; then
  id="$3"; p="\${id%@*}"; m="\${id#*@}"
  mkdir -p "${home}/.claude/plugins/cache/$m/$p/1.0.0"
  python3 - "${home}/.claude/settings.json" "$id" <<'PY'
import json, os, sys
p, i = sys.argv[1], sys.argv[2]
d = json.load(open(p)) if os.path.exists(p) else {}
d.setdefault("enabledPlugins", {})[i] = True
json.dump(d, open(p, "w"))
PY
fi
exit 0
`,
  );
  fs.chmodSync(path.join(dir, "claude"), 0o755);
  return { dir, calls: () => (fs.existsSync(log) ? fs.readFileSync(log, "utf8") : "") };
}

function run(seg, home, binDir, env = {}) {
  const body = render(seg).body.replace(/^main "\$@"$/m, ":");
  const file = path.join(tmp("cooee-ap-"), "reg.sh");
  fs.writeFileSync(
    file,
    `exec 2>&1\n${body}\ncooee_init_profile\n` +
      `if [[ -n "\${_MODULE_PARAMS[agent-plugins]:-}" ]]; then IFS=, read -r -a a <<< "\${_MODULE_PARAMS[agent-plugins]}"; module_agent-plugins "\${a[@]}"; else module_agent-plugins; fi\n` +
      `cooee_present_agent-plugins && echo PRESENT || echo ABSENT\n`,
  );
  // Only the stub dir and the system tools: no real claude/codex from the runner.
  return execFileSync("bash", [file], {
    encoding: "utf8",
    env: {
      HOME: home,
      PATH: `${binDir}:/usr/bin:/bin`,
      COOEE_AGENTS: "none",
      ...env,
    },
  });
}

const settings = (home) =>
  JSON.parse(fs.readFileSync(path.join(home, ".claude/settings.json"), "utf8"));

test("installs the default plugins through the claude CLI, once", () => {
  const home = tmp("cooee-ap-home-");
  const stub = claudeStub(home);
  const out = run("agent-plugins", home, stub.dir);
  assert.match(out, /PRESENT/);
  const calls = stub.calls();
  assert.match(calls, /plugin marketplace add yschimke\/compose-agent-plugins/);
  for (const p of ["compose-render", "android-simulator", "compose-ui-builder"]) {
    assert.match(calls, new RegExp(`plugin install ${p}@compose-agent-plugins --scope user`));
  }
  // A second run finds them installed and calls nothing.
  const before = calls.split("\n").length;
  run("agent-plugins", home, stub.dir);
  assert.equal(stub.calls().split("\n").length, before);
});

test("params pick the plugins; COOEE_AGENT_PLUGINS=none installs nothing", () => {
  const home = tmp("cooee-ap-home-");
  const stub = claudeStub(home);
  run("agent-plugins[android-simulator]", home, stub.dir);
  assert.deepEqual(Object.keys(settings(home).enabledPlugins), [
    "android-simulator@compose-agent-plugins",
  ]);

  const home2 = tmp("cooee-ap-home-");
  const stub2 = claudeStub(home2);
  const out = run("agent-plugins", home2, stub2.dir, { COOEE_AGENT_PLUGINS: "none" });
  assert.equal(stub2.calls(), "");
  assert.match(out, /no plugins requested/);
});

test("without the claude CLI, declares the marketplace and enabled plugins", () => {
  const home = tmp("cooee-ap-home-");
  fs.mkdirSync(path.join(home, ".claude"));
  fs.writeFileSync(
    path.join(home, ".claude/settings.json"),
    JSON.stringify({ permissions: { allow: ["Bash(java:*)"] } }),
  );
  const out = run("agent-plugins", home, tmp("cooee-ap-empty-"));
  const s = settings(home);
  assert.deepEqual(s.permissions.allow, ["Bash(java:*)"], "other keys are kept");
  assert.deepEqual(s.extraKnownMarketplaces["compose-agent-plugins"], {
    source: { source: "github", repo: "yschimke/compose-agent-plugins" },
  });
  assert.equal(s.enabledPlugins["compose-render@compose-agent-plugins"], true);
  assert.equal(s.enabledPlugins["compose-ui-builder@compose-agent-plugins"], true);
  // Declared but not yet in the cache: the next run still has work to do.
  assert.match(out, /ABSENT/);
});

test("an enabled combined compose-preview plugin is not doubled up", () => {
  const home = tmp("cooee-ap-home-");
  fs.mkdirSync(path.join(home, ".claude"));
  fs.writeFileSync(
    path.join(home, ".claude/settings.json"),
    JSON.stringify({ enabledPlugins: { "compose-preview@compose-agent-plugins": true } }),
  );
  const stub = claudeStub(home);
  const out = run("agent-plugins", home, stub.dir);
  assert.doesNotMatch(stub.calls(), /plugin install/);
  assert.match(out, /compose-render skipped/);
  assert.match(out, /PRESENT/);
});
