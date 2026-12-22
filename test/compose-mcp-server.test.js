// Tests for the compose module's MCP server prefetch: `compose-preview mcp
// serve` is run once at setup so the server ships with the box, a GitHub 403 is
// reported with its cause, and an already-cached server skips the run.
// `compose-preview` is a stub on PATH — no network, no JVM.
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
const BODY = render("compose").body.replace(/^main "\$@"$/m, ":");

/**
 * A `compose-preview` stub: logs each call, then either caches a server or fails with <error>.
 * With <byName> it fails only while COMPOSE_PREVIEW_MCP_VERSION is unset, as the CLI does when
 * GitHub refuses the newest-release lookup. `curl` is a stub too, serving <manifest>.
 */
function stub(home, error, { manifest, byName } = {}) {
  const dir = tmp("cooee-mcp-bin-");
  const log = path.join(dir, "calls.log");
  const cache = path.join(home, ".cache/composeai/preview-mcp/4.30.0/bin");
  fs.writeFileSync(
    path.join(dir, "compose-preview"),
    `#!/bin/sh\necho "$*\${COMPOSE_PREVIEW_MCP_VERSION:+ @$COMPOSE_PREVIEW_MCP_VERSION}" >> "${log}"\n` +
      (byName ? `[ -z "$COMPOSE_PREVIEW_MCP_VERSION" ] || { mkdir -p "${cache}" && touch "${cache}/compose-preview-mcp"; exit 0; }\n` : "") +
      (error
        ? `echo "Picked up JAVA_TOOL_OPTIONS: x" >&2\necho "${error}" >&2\nexit 1\n`
        : `mkdir -p "${cache}" && touch "${cache}/compose-preview-mcp"\nexit 0\n`),
  );
  fs.chmodSync(path.join(dir, "compose-preview"), 0o755);
  fs.writeFileSync(
    path.join(dir, "curl"),
    manifest ? `#!/bin/sh\ncat <<'EOF'\n${manifest}\nEOF\n` : "#!/bin/sh\nexit 22\n",
  );
  fs.chmodSync(path.join(dir, "curl"), 0o755);
  return { dir, calls: () => (fs.existsSync(log) ? fs.readFileSync(log, "utf8") : "") };
}

function run(home, binDir, env = {}) {
  const file = path.join(tmp("cooee-mcp-"), "reg.sh");
  fs.writeFileSync(file, `exec 2>&1\n${BODY}\ncooee_compose_mcp_server\necho AFTER\n`);
  return execFileSync("bash", [file], {
    encoding: "utf8",
    env: { HOME: home, PATH: `${binDir}:/usr/bin:/bin`, ...env },
  });
}

test("fetches the MCP server once through `compose-preview mcp serve`", () => {
  const home = tmp("cooee-mcp-home-");
  const s = stub(home);
  assert.match(run(home, s.dir), /MCP server cached/);
  assert.equal(s.calls().trim(), "mcp serve");
  // Cached: a second run does not start the CLI again.
  run(home, s.dir);
  assert.equal(s.calls().trim(), "mcp serve");
});

test("a GitHub 403 is a warning that names the repository to allow", () => {
  const home = tmp("cooee-mcp-home-");
  const s = stub(
    home,
    "compose-preview: could not ask https://api.github.com/repos/yschimke/compose-preview-mcp/releases/latest for the newest release (HTTP 403)",
  );
  const out = run(home, s.dir);
  assert.match(out, /could not fetch the compose-preview MCP server \(exit 1\)/);
  assert.match(out, /HTTP 403/);
  assert.match(out, /add that repository to this environment/);
  assert.doesNotMatch(out, /Picked up/);
});

const REFUSED =
  "compose-preview: could not ask https://api.github.com/repos/yschimke/compose-preview-mcp/releases/latest for the newest release (HTTP 403)";
const MANIFEST = '{\n  ".": "4.30.0"\n}';

test("a refused newest-release lookup is retried with the manifest's version", () => {
  const home = tmp("cooee-mcp-home-");
  const s = stub(home, REFUSED, { manifest: MANIFEST, byName: true });
  const out = run(home, s.dir);
  assert.match(out, /MCP server cached/);
  assert.doesNotMatch(out, /could not fetch|add that repository/);
  assert.equal(s.calls(), "mcp serve\nmcp serve @4.30.0\n");
});

test("a download that is refused by name too still names the repository", () => {
  const home = tmp("cooee-mcp-home-");
  const s = stub(home, REFUSED, { manifest: MANIFEST });
  assert.match(run(home, s.dir), /add that repository to this environment/);
  assert.equal(s.calls(), "mcp serve\nmcp serve @4.30.0\n");
});

test("a version the caller pinned is not replaced by the manifest's", () => {
  const home = tmp("cooee-mcp-home-");
  const s = stub(home, REFUSED, { manifest: MANIFEST });
  run(home, s.dir, { COMPOSE_PREVIEW_MCP_VERSION: "4.29.0" });
  assert.equal(s.calls(), "mcp serve @4.29.0\n");
});

test("COOEE_NO_COMPOSE_MCP=1 skips it", () => {
  const home = tmp("cooee-mcp-home-");
  const s = stub(home);
  run(home, s.dir, { COOEE_NO_COMPOSE_MCP: "1" });
  assert.equal(s.calls(), "");
});

test("a failure that prints only JVM banners does not abort the run", () => {
  // Under set -euo pipefail an empty filtered diagnostic must not end the script.
  const home = tmp("cooee-mcp-home-");
  const s = stub(home, "Picked up _JAVA_OPTIONS: y");
  const out = run(home, s.dir);
  assert.match(out, /could not fetch the compose-preview MCP server/);
  assert.match(out, /AFTER/);
});
