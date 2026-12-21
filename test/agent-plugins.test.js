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
  for (const p of ["compose-render", "android-simulator", "compose-ui-builder", "pr-watch"]) {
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
  assert.equal(s.enabledPlugins["pr-watch@compose-agent-plugins"], true);
  // Declared but not yet in the cache: the next run still has work to do.
  assert.match(out, /ABSENT/);
});

test("an enabled combined compose-preview plugin is not doubled up, while pr-watch still installs", () => {
  const home = tmp("cooee-ap-home-");
  fs.mkdirSync(path.join(home, ".claude"));
  fs.writeFileSync(
    path.join(home, ".claude/settings.json"),
    JSON.stringify({ enabledPlugins: { "compose-preview@compose-agent-plugins": true } }),
  );
  const stub = claudeStub(home);
  const out = run("agent-plugins", home, stub.dir);
  assert.doesNotMatch(stub.calls(), /plugin install (compose-render|android-simulator|compose-ui-builder)@/);
  assert.match(stub.calls(), /plugin install pr-watch@compose-agent-plugins --scope user/);
  assert.match(out, /compose-render skipped/);
  assert.match(out, /PRESENT/);
});

test("installs plugins through the agy CLI when present, once", () => {
  const home = tmp("cooee-ap-home-");
  const stub = claudeStub(home);
  const agyLog = path.join(stub.dir, "agy.log");
  const agyState = path.join(stub.dir, "agy.list");
  fs.writeFileSync(
    path.join(stub.dir, "agy"),
    `#!/bin/sh
echo "$*" >> "${agyLog}"
if [ "$1" = plugin ] && [ "$2" = list ]; then
  [ -f "${agyState}" ] && cat "${agyState}"
  exit 0
fi
if [ "$1" = plugin ] && [ "$2" = install ]; then
  basename "$3" >> "${agyState}"
fi
exit 0
`,
  );
  fs.chmodSync(path.join(stub.dir, "agy"), 0o755);

  const out = run("agent-plugins[pr-watch]", home, stub.dir, { COOEE_AGENTS: "gemini" });
  assert.match(out, /PRESENT/);
  const calls = fs.readFileSync(agyLog, "utf8");
  assert.match(calls, /plugin install https:\/\/github\.com\/yschimke\/compose-agent-plugins\/tree\/main\/plugins\/pr-watch/);
  assert.match(calls, /plugin enable pr-watch/);

  // Second run sees pr-watch in `agy plugin list` and does not reinstall.
  const before = calls.split("\n").length;
  run("agent-plugins[pr-watch]", home, stub.dir, { COOEE_AGENTS: "gemini" });
  const after = fs.readFileSync(agyLog, "utf8").split("\n").length;
  assert.equal(after - before, 2, "only plugin list calls on second run");
});

test("in Antigravity cloud without agy, installs hooks.json, skills, and rules for Desktop and Remote", () => {
  const home = tmp("cooee-ap-home-");
  const stub = claudeStub(home);
  const market = tmp("cooee-ap-market-");
  const pluginDir = path.join(market, "plugins/pr-watch");
  fs.mkdirSync(path.join(pluginDir, "scripts"), { recursive: true });
  fs.mkdirSync(path.join(pluginDir, "skills/pr-watch"), { recursive: true });
  fs.mkdirSync(path.join(pluginDir, "rules"), { recursive: true });
  fs.writeFileSync(path.join(pluginDir, "scripts/pr-watch.py"), "#!/usr/bin/env python3\n");
  fs.writeFileSync(path.join(pluginDir, "scripts/pr-watch-session-start.sh"), "#!/bin/sh\n");
  fs.writeFileSync(path.join(pluginDir, "skills/pr-watch/SKILL.md"), "---\nname: pr-watch\n---\n");
  fs.writeFileSync(path.join(pluginDir, "rules/AGENTS.md"), "# PR Watch\nAlways watch PRs.\n");
  fs.writeFileSync(
    path.join(pluginDir, "hooks.json"),
    JSON.stringify({
      "pr-watch": {
        SessionStart: [{ hooks: [{ type: "command", command: "./scripts/pr-watch-session-start.sh --harness=antigravity", timeout: 30 }] }],
        Stop: [{ hooks: [{ type: "command", command: "./scripts/pr-watch.py --harness=antigravity", timeout: 30 }] }],
      },
    }),
  );

  // Pre-populate an unrelated hook and existing GEMINI.md content to verify merge preserves them.
  fs.mkdirSync(path.join(home, ".gemini/config"), { recursive: true });
  fs.writeFileSync(path.join(home, ".gemini/config/hooks.json"), JSON.stringify({ existing: { Stop: [] } }));
  fs.writeFileSync(path.join(home, ".gemini/GEMINI.md"), "# Existing rules\n");

  const out = run("agent-plugins[pr-watch]", home, stub.dir, {
    COOEE_AGENTS: "gemini",
    COOEE_AGENT_PLUGINS_SOURCE_DIR: market,
  });
  assert.match(out, /installed pr-watch into ~\/\.gemini\/config\/ and ~\/\.agents\/ \(Antigravity cloud\)/);
  assert.match(out, /PRESENT/);

  const expectedScripts = path.join(home, ".local/share/cooee/agent-plugins/pr-watch/scripts");
  for (const hooksPath of [
    path.join(home, ".gemini/config/hooks.json"),
    path.join(home, ".agents/hooks.json"),
  ]) {
    const hooks = JSON.parse(fs.readFileSync(hooksPath, "utf8"));
    assert.equal(
      hooks["pr-watch"].Stop[0].hooks[0].command,
      `${expectedScripts}/pr-watch.py --harness=antigravity`,
    );
    assert.equal(
      hooks["pr-watch"].SessionStart[0].hooks[0].command,
      `${expectedScripts}/pr-watch-session-start.sh --harness=antigravity`,
    );
  }
  const configHooks = JSON.parse(fs.readFileSync(path.join(home, ".gemini/config/hooks.json"), "utf8"));
  assert.deepEqual(configHooks.existing, { Stop: [] }, "preserves existing hooks");
  assert.ok(fs.existsSync(path.join(expectedScripts, "pr-watch.py")));
  assert.ok(fs.existsSync(path.join(home, ".gemini/config/skills/pr-watch/SKILL.md")));
  assert.ok(fs.existsSync(path.join(home, ".agents/skills/pr-watch/SKILL.md")));

  const geminiMd = fs.readFileSync(path.join(home, ".gemini/GEMINI.md"), "utf8");
  assert.match(geminiMd, /# Existing rules/);
  assert.match(geminiMd, /<!-- coo\.ee\/env:plugin-pr-watch:start -->/);
  assert.match(geminiMd, /Always watch PRs\./);
  assert.match(geminiMd, /<!-- coo\.ee\/env:plugin-pr-watch:end -->/);

  // Re-running updates the managed rule block in place without duplicating it.
  fs.writeFileSync(path.join(pluginDir, "rules/AGENTS.md"), "# PR Watch\nUpdated rule.\n");
  run("agent-plugins[pr-watch]", home, stub.dir, {
    COOEE_AGENTS: "gemini",
    COOEE_AGENT_PLUGINS_SOURCE_DIR: market,
  });
  const updatedGeminiMd = fs.readFileSync(path.join(home, ".gemini/GEMINI.md"), "utf8");
  assert.equal((updatedGeminiMd.match(/plugin-pr-watch:start/g) || []).length, 1);
  assert.match(updatedGeminiMd, /Updated rule\./);
  assert.doesNotMatch(updatedGeminiMd, /Always watch PRs\./);
});

test("detects Antigravity Remote via ANTIGRAVITY_APP_DATA_DIR", () => {
  const body = render("agent-plugins").body.replace(/^main "\$@"$/m, ":");
  const file = path.join(tmp("cooee-ap-detect-"), "detect.sh");
  fs.writeFileSync(file, `${body}\ncooee_detect_provider\necho "$COOEE_PROVIDER"\n`);
  const out = execFileSync("bash", [file], {
    encoding: "utf8",
    env: {
      HOME: tmp("cooee-ap-home-"),
      PATH: "/usr/bin:/bin",
      ANTIGRAVITY_APP_DATA_DIR: "/opt/antigravity",
    },
  });
  assert.equal(out.trim(), "gemini");
});

test("cloud hook install shell-quotes paths with spaces and preserves externally-owned skills", () => {
  const base = tmp("cooee-ap-space-");
  const home = path.join(base, "home with spaces");
  fs.mkdirSync(home, { recursive: true });
  const stub = claudeStub(home);
  const market = tmp("cooee-ap-market-");
  const pluginDir = path.join(market, "plugins/pr-watch");
  fs.mkdirSync(path.join(pluginDir, "scripts"), { recursive: true });
  fs.mkdirSync(path.join(pluginDir, "skills/pr-watch"), { recursive: true });
  fs.writeFileSync(path.join(pluginDir, "scripts/pr-watch.py"), "#!/bin/sh\necho OK \"$@\"\n");
  fs.writeFileSync(path.join(pluginDir, "skills/pr-watch/SKILL.md"), "marketplace copy\n");
  fs.writeFileSync(
    path.join(pluginDir, "hooks.json"),
    JSON.stringify({
      "pr-watch": {
        Stop: [{ hooks: [{ type: "command", command: "./scripts/pr-watch.py --harness=antigravity", timeout: 30 }] }],
      },
    }),
  );

  // User already has a customized skill directory at ~/.gemini/config/skills/pr-watch.
  const userSkill = path.join(home, ".gemini/config/skills/pr-watch");
  fs.mkdirSync(userSkill, { recursive: true });
  fs.writeFileSync(path.join(userSkill, "SKILL.md"), "user customized\n");

  const out = run("agent-plugins[pr-watch]", home, stub.dir, {
    COOEE_AGENTS: "gemini",
    COOEE_AGENT_PLUGINS_SOURCE_DIR: market,
  });
  assert.match(out, /kept ~\/\.gemini\/config\/skills\/pr-watch, installed by something else/);
  assert.equal(
    fs.readFileSync(path.join(userSkill, "SKILL.md"), "utf8"),
    "user customized\n",
    "customized skill dir must not be overwritten",
  );

  const hooks = JSON.parse(fs.readFileSync(path.join(home, ".gemini/config/hooks.json"), "utf8"));
  const cmd = hooks["pr-watch"].Stop[0].hooks[0].command;
  const runOut = execFileSync("/bin/sh", ["-c", cmd], { encoding: "utf8" });
  assert.equal(runOut.trim(), "OK --harness=antigravity", "quoted hook command executes cleanly with spaces in HOME");
});

test("in Codex cloud without codex CLI, merges codex-hooks.json into CODEX_HOME/hooks.json and links skills", () => {
  const base = tmp("cooee-ap-codex-");
  const home = path.join(base, "home with spaces");
  const codexHome = path.join(home, ".codex");
  fs.mkdirSync(codexHome, { recursive: true });
  const stub = claudeStub(home);
  const market = tmp("cooee-ap-market-");
  const pluginDir = path.join(market, "plugins/pr-watch");
  fs.mkdirSync(path.join(pluginDir, "scripts"), { recursive: true });
  fs.mkdirSync(path.join(pluginDir, "hooks"), { recursive: true });
  fs.mkdirSync(path.join(pluginDir, "skills/pr-watch"), { recursive: true });
  fs.writeFileSync(path.join(pluginDir, "scripts/pr-watch.py"), "#!/bin/sh\necho CODEX \"$@\"\n");
  fs.writeFileSync(path.join(pluginDir, "scripts/pr-watch-session-start.sh"), "#!/bin/sh\necho START \"$@\"\n");
  fs.writeFileSync(path.join(pluginDir, "skills/pr-watch/SKILL.md"), "---\nname: pr-watch\n---\n");
  fs.writeFileSync(
    path.join(pluginDir, "hooks/codex-hooks.json"),
    JSON.stringify({
      hooks: {
        SessionStart: [
          {
            matcher: "startup|resume",
            hooks: [
              {
                type: "command",
                command: "\"${CLAUDE_PLUGIN_ROOT}/scripts/pr-watch-session-start.sh\" --harness=codex",
                timeout: 30,
              },
            ],
          },
        ],
        Stop: [
          {
            hooks: [
              {
                type: "command",
                command: "\"${CLAUDE_PLUGIN_ROOT}/scripts/pr-watch.py\" --harness=codex",
                timeout: 30,
              },
            ],
          },
        ],
      },
    }),
  );

  // Pre-populate an existing Codex hook to verify merge + deduplication.
  fs.writeFileSync(
    path.join(codexHome, "hooks.json"),
    JSON.stringify({ hooks: { Stop: [{ hooks: [{ type: "command", command: "/usr/bin/true" }] }] } }),
  );

  const env = {
    COOEE_AGENTS: "codex",
    CODEX_HOME: codexHome,
    COOEE_AGENT_PLUGINS_SOURCE_DIR: market,
  };
  const out = run("agent-plugins[pr-watch]", home, stub.dir, env);
  assert.match(out, /installed pr-watch into ~\/\.codex\/ \(Codex cloud\)/);
  assert.match(out, /PRESENT/);

  const hooks = JSON.parse(fs.readFileSync(path.join(codexHome, "hooks.json"), "utf8"));
  assert.equal(hooks.hooks.Stop.length, 2, "keeps existing Stop hook and appends pr-watch");
  const stopCmd = hooks.hooks.Stop[1].hooks[0].command;
  assert.equal(execFileSync("/bin/sh", ["-c", stopCmd], { encoding: "utf8" }).trim(), "CODEX --harness=codex");
  const startCmd = hooks.hooks.SessionStart[0].hooks[0].command;
  assert.equal(execFileSync("/bin/sh", ["-c", startCmd], { encoding: "utf8" }).trim(), "START --harness=codex");
  assert.ok(fs.lstatSync(path.join(home, ".agents/skills/pr-watch")).isSymbolicLink());

  // Re-running is idempotent (no duplicate hook entries).
  run("agent-plugins[pr-watch]", home, stub.dir, env);
  const hooksAfter = JSON.parse(fs.readFileSync(path.join(codexHome, "hooks.json"), "utf8"));
  assert.equal(hooksAfter.hooks.Stop.length, 2);
  assert.equal(hooksAfter.hooks.SessionStart.length, 1);

  // An existing SessionStart entry with the same command but a different matcher is NOT dropped.
  hooksAfter.hooks.SessionStart = [
    {
      matcher: "startup",
      hooks: [{ type: "command", command: startCmd, timeout: 30 }],
    },
  ];
  fs.writeFileSync(path.join(codexHome, "hooks.json"), JSON.stringify(hooksAfter));
  run("agent-plugins[pr-watch]", home, stub.dir, env);
  const hooksWithMatcher = JSON.parse(fs.readFileSync(path.join(codexHome, "hooks.json"), "utf8"));
  assert.equal(hooksWithMatcher.hooks.SessionStart.length, 2, "entry with different matcher must be added");
});

test("Antigravity cloud install does not mark Codex cloud as already installed", () => {
  const home = tmp("cooee-ap-both-");
  const codexHome = path.join(home, ".codex");
  fs.mkdirSync(codexHome, { recursive: true });
  const stub = claudeStub(home);
  const market = tmp("cooee-ap-market-");
  const pluginDir = path.join(market, "plugins/pr-watch");
  fs.mkdirSync(path.join(pluginDir, "scripts"), { recursive: true });
  fs.mkdirSync(path.join(pluginDir, "hooks"), { recursive: true });
  fs.writeFileSync(path.join(pluginDir, "scripts/pr-watch.py"), "#!/bin/sh\n");
  fs.writeFileSync(
    path.join(pluginDir, "hooks.json"),
    JSON.stringify({ "pr-watch": { Stop: [{ hooks: [{ type: "command", command: "./scripts/pr-watch.py" }] }] } }),
  );
  fs.writeFileSync(
    path.join(pluginDir, "hooks/codex-hooks.json"),
    JSON.stringify({ hooks: { Stop: [{ hooks: [{ type: "command", command: "\"${CLAUDE_PLUGIN_ROOT}/scripts/pr-watch.py\"" }] }] } }),
  );

  // Install for Antigravity only.
  run("agent-plugins[pr-watch]", home, stub.dir, {
    COOEE_AGENTS: "gemini",
    COOEE_AGENT_PLUGINS_SOURCE_DIR: market,
  });

  // Checking presence with Codex enabled must report ABSENT until Codex is installed.
  const body = render("agent-plugins[pr-watch]").body.replace(/^main "\$@"$/m, ":");
  const checkFile = path.join(tmp("cooee-ap-check-"), "check.sh");
  fs.writeFileSync(checkFile, `${body}\ncooee_init_profile\ncooee_present_agent-plugins && echo PRESENT || echo ABSENT\n`);
  const checkOut = execFileSync("bash", [checkFile], {
    encoding: "utf8",
    env: { HOME: home, PATH: `${stub.dir}:/usr/bin:/bin`, COOEE_AGENTS: "codex", CODEX_HOME: codexHome },
  });
  assert.match(checkOut, /ABSENT/);
});

test("Codex distinguishes catalog entries from enabled plugins and verifies installation", () => {
  const home = tmp("cooee-codex-");
  const stub = claudeStub(home);
  const cli = path.join(stub.dir, "codex");
  fs.writeFileSync(cli, `#!/bin/sh
case "$2" in
  list)
    status="not installed"
    if test -e "$HOME/installed"; then status="installed, enabled"; fi
    echo "pr-watch@compose-agent-plugins  $status  1.0"
    ;;
  add)
    echo "$3" >> "$HOME/adds"
    if test -z "$BAD_INSTALL"; then touch "$HOME/installed"; fi
    ;;
esac
`, { mode: 0o755 });
  const install = (extra = {}) => run("agent-plugins[pr-watch]", home, stub.dir,
    { COOEE_AGENTS: "codex", ...extra });
  assert.throws(() => install({ BAD_INSTALL: "1" }));
  assert.match(install(), /PRESENT/);
  assert.match(install(), /PRESENT/);
  assert.equal(fs.readFileSync(path.join(home, "adds"), "utf8"),
    "pr-watch@compose-agent-plugins\n".repeat(2));
});
