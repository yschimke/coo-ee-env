// Resolve a URL path through vercel.json's rewrites, first match wins, so the
// local server and the tests follow the routing that is actually deployed.
// Covers the two source forms used there: `:name` is one path segment, and
// `:name(regex)` is whatever the regex matches.

const { rewrites } = require("../vercel.json");

const routes = rewrites.map(({ source, destination }) => ({
  re: new RegExp(`^${source.replace(/:\w+(\(.*\))?$/, (_, group) => group || "([^/]+)")}$`),
  destination,
}));

// -> { fn: "render" | "recommend", query } or null when nothing matches.
function resolve(pathname) {
  for (const { re, destination } of routes) {
    const m = pathname.match(re);
    if (!m) continue;
    const [dest, param] = destination.split("?");
    const value = decodeURIComponent(m[1]);
    const segment = dest.split("/").pop();
    const query = { modules: segment.startsWith(":") ? value : segment };
    if (param) query[param.split("=")[0]] = value;
    return { fn: dest.startsWith("/api/env/recommend/") ? "recommend" : "render", query };
  }
  return null;
}

module.exports = { resolve };
