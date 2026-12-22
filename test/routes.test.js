// The documented `skills[owner/repo]` URLs carry a raw slash, which a plain
// `:modules` rewrite (one path segment) never matches: they were 404s.

const test = require("node:test");
const assert = require("node:assert/strict");
const { resolve } = require("../tests/routes.js");
const renderHandler = require("../api/env/[modules].js");
const recommendHandler = require("../api/env/recommend/[modules].js");

function get(pathname, query = {}) {
  const route = resolve(pathname);
  if (!route) return { status: 404 };
  const headers = {};
  let body;
  const res = { setHeader: (k, v) => (headers[k] = v), end: (b) => (body = b) };
  const handler = route.fn === "recommend" ? recommendHandler : renderHandler;
  handler({ query: { ...query, ...route.query }, headers: {} }, res);
  return { status: res.statusCode, headers, body };
}

const REQUESTS = [
  "java",
  "java[17,21],node",
  "skills[yschimke/skills]",
  "skills[yschimke/skills@v1,owner/more-skills],java",
  "skills[yschimke/skills/compose-preview]",
  "dotfiles[yschimke/dotfiles@main],tools[ripgrep]",
];

for (const spec of REQUESTS) {
  test(`${spec} is served raw, bracket-encoded and fully encoded`, () => {
    const brackets = spec.replace(/\[/g, "%5B").replace(/\]/g, "%5D");
    const want = get(`/${encodeURIComponent(spec)}`);
    assert.equal(want.status, 200);
    for (const prefix of ["/", "/env/"]) {
      for (const form of [spec, brackets, brackets.toLowerCase()]) {
        const got = get(prefix + form);
        assert.equal(got.status, 200, prefix + form);
        assert.equal(got.headers["x-cooee-modules"], want.headers["x-cooee-modules"]);
        assert.equal(got.body, want.body);
      }
    }
    const rec = get(`/recommend/${encodeURIComponent(spec)}`);
    for (const prefix of ["/recommend/", "/env/recommend/"]) {
      assert.equal(get(prefix + spec).body, rec.body, prefix + spec);
    }
  });
}

test("a slash outside brackets is still not a module request", () => {
  for (const p of ["/nope/nope", "/java/x", "/api/env/skills[a/b]", "/img/a[1].png"]) {
    assert.equal(resolve(p), null, p);
  }
});

test("a caller's own ?path= does not change a plain request", () => {
  assert.equal(get("/java", { path: "node" }).body, get("/java").body);
});
