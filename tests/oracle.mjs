// Differential oracle: compares the Zig router CLI with Hono's default router, in memory only.
// Usage: node tests/oracle.mjs [path-to-hono-router]
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { Hono as Hono412 } from "hono412";
import { Hono as Hono413 } from "hono413";

const BIN = process.argv[2] ?? fileURLToPath(new URL("../zig-out/bin/hono-router", import.meta.url));
const RELEASES = [
  { alias: "hono412", version: "4.12.14", Hono: Hono412, compared: 0, matches: 0 },
  { alias: "hono413", version: "4.13.27", Hono: Hono413, compared: 0, matches: 0 },
];
const METHODS = ["GET", "POST", "PATCH", "PUT", "DELETE", "OPTIONS"];
const LITERALS = ["a", "b", "item", "items", "users", "v1.0", "x-y", "x_y"];
const VALUES = [...LITERALS, "1", "42", "v1x0", "zz", "Items", "app.min.js", "x_y-z"];
const NAMES = ["id", "name", "slug", "key", "org"];
const RANDOM_SETS = 110;
const REQUESTS_PER_SET = 48;
const EXPECTED_COMPARISONS = 5896; // 60 paths * 6 methods + 110 * 48 + 256
const legacy = JSON.parse(readFileSync(new URL("./legacy.json", import.meta.url), "utf8"));

// Each fixed set runs every path with every request method.
const FIXED = [
  ["duplicates",
    "GET /items/:id|GET /items/:id|ALL /items/:id|POST /items/:id|GET /items/:id|ALL /items/:id",
    "/items/1 /items /items/ /items/1/ /items/1/x /"],
  ["wildcard-prefix",
    "ALL *|ALL /*|GET /api/*|ALL /api/*|POST /api/v1/*|GET /api/v1/users|ALL /api",
    "/ /api /api/ /apis /api/v1 /api/v1/ /api/v1/users /api/v1/users/7/posts"],
  ["param-wildcard",
    "ALL /:org/*|GET /:org/:repo/*|GET /:org/:repo|PUT /:org/:repo/tree/*|ALL /:one/:two/:three",
    "/ /acme /acme/ /acme/core /acme/core/ /acme/core/tree /acme/core/tree/a/b /acme/core/blob"],
  ["captures",
    "GET /:a/:b/:c/:d|ALL /u/:uid/p/:pid|GET /u/:uid/p/:pid/c/:cid|GET /u/:x/:y/:z",
    "/u/1/p/2 /u/1/p /u/1/p/2/c/3 /w/x/y/z /u/u/u/u /u/1/p/2/"],
  ["literal-param-overlap",
    "GET /users/me|GET /users/:id|GET /users/me|GET /users/:name|ALL /:kind/me|ALL /:kind/:id|GET /users/me/*",
    "/users/me /users/you /teams/me /teams/9 /users/me/x /users/me/"],
  ["registration-order",
    "ALL /*|GET /a/:x|ALL /a/*|GET /a/b|ALL /*|GET /:p/b|ALL /a/b",
    "/a/b /a/c /a /z/b /z /"],
  ["trailing-slash",
    "ALL /|GET /a|GET /a/|POST /a/|ALL /:v|GET /:v/|GET /a/b/",
    "/ /a /a/ /b /b/ /a/b /a/b/"],
  ["literal-characters",
    "GET /v1.0|GET /v1.0/:file|ALL /x-y|ALL /x_y|GET /item|GET /items|GET /Items",
    "/v1.0 /v1x0 /v1.0/app.min.js /x-y /x_y /xy /item /items /ITEMS /Items"],
  ["methods",
    "GET /m|POST /m|PATCH /m|PUT /m|DELETE /m|OPTIONS /m|ALL /m/*|ALL /m|PATCH /m/:id",
    "/m /m/1 /n"],
].map(([name, routes, paths]) => ({
  name,
  routes: routes.split("|").map((route) => route.split(" ")),
  requests: paths.split(" ").flatMap((path) => METHODS.map((method) => [method, path])),
}));

let state = 0x5eed1234;
function rand(limit) {
  state = (state + 0x6d2b79f5) | 0;
  let t = Math.imul(state ^ (state >>> 15), 1 | state);
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
  return ((t ^ (t >>> 14)) >>> 0) % limit;
}
const pick = (values) => values[rand(values.length)];

// Alternating sets keep literals and params at separate depths, which avoids most
// ambiguity and favors RegExpRouter. Mixed sets favor the TrieRouter fallback.
function randomRoute(alternating) {
  const depth = rand(5);
  const offset = rand(NAMES.length);
  const segments = Array.from({ length: depth }, (_, i) =>
    (alternating ? i % 2 === 1 : rand(5) < 2) ? `:${NAMES[(offset + i) % NAMES.length]}` : pick(LITERALS));
  let path = `/${segments.join("/")}`;
  const tail = rand(10);
  if (tail < 3) path = depth ? `${path}/*` : pick(["*", "/*"]);
  else if (tail === 3 && depth) path += "/";
  return [rand(3) === 0 ? "ALL" : rand(2) ? "GET" : pick(METHODS), path];
}

function randomRequest(routes) {
  const [method, pattern] = pick(routes);
  const segments = pattern.split("/").filter((s) => s && s !== "*").map((s) => (s[0] === ":" ? pick(VALUES) : s));
  if (pattern.endsWith("*")) for (let n = rand(4); n > 0; n--) segments.push(pick(VALUES));
  const mutation = rand(10);
  if (mutation === 0) segments.pop();
  if (mutation === 1) segments.push(pick(VALUES));
  if (mutation === 2 && segments.length) segments[rand(segments.length)] = pick(VALUES);
  const slash = segments.length > 0 && (pattern.endsWith("/") ? mutation !== 3 : mutation === 4);
  return [method === "ALL" || rand(5) === 0 ? pick(METHODS) : method, `/${segments.join("/")}${slash ? "/" : ""}`];
}

function randomSet(name, routeCount, requestCount, alternating) {
  const routes = [];
  while (routes.length < routeCount) {
    const route = randomRoute(alternating);
    if (routes.length && rand(6) === 0) route[1] = pick(routes)[1];
    routes.push(route);
  }
  const requests = new Map();
  for (let tries = 0; requests.size < requestCount; tries++) {
    assert.ok(tries < 20000, `${name}: could not generate ${requestCount} unique requests`);
    const request = randomRequest(routes);
    requests.set(request.join(" "), request);
  }
  return { name, routes, requests: [...requests.values()] };
}

async function runHono(Hono, { name, routes, requests }) {
  const app = new Hono();
  let trace;
  routes.forEach(([method, path], index) => {
    const handler = async (c, next) => {
      trace.push({ index, params: { ...c.req.param() } });
      await next();
    };
    if (method === "ALL") app.all(path, handler);
    else app.on(method, path, handler);
  });
  app.notFound((c) => c.body(null, 404));
  const results = [];
  for (const [method, path] of requests) {
    trace = [];
    const response = await app.request(path, { method });
    assert.equal(response.status, 404, `${name}: Hono failed on ${method} ${path}`);
    results.push(trace);
  }
  return results;
}

function runZig({ name, routes, requests }) {
  const argument = JSON.stringify({ routes, requests });
  assert.ok(routes.length <= 128 && requests.length <= 256 && Buffer.byteLength(argument) <= 32768, `${name}: over CLI limits`);
  const run = spawnSync(BIN, [argument], {
    encoding: "utf8", timeout: 10000, killSignal: "SIGKILL", maxBuffer: 16 << 20, stdio: ["ignore", "pipe", "pipe"],
  });
  if (run.error) throw new Error(`${name}: CLI failed: ${run.error.message}`);
  assert.equal(run.status, 0, `${name}: CLI status ${run.status}, signal ${run.signal}: ${run.stderr.slice(0, 500)}`);
  let output;
  try { output = JSON.parse(run.stdout); } catch { throw new Error(`${name}: invalid JSON: ${run.stdout.slice(0, 200)}`); }
  assert.ok(Array.isArray(output) && output.length === requests.length, `${name}: expected ${requests.length} results`);
  return output;
}

for (const { alias, version } of RELEASES) {
  const manifest = new URL("../package.json", import.meta.resolve(alias));
  assert.equal(JSON.parse(readFileSync(manifest, "utf8")).version, version, `${alias}: wrong installed version`);
}
const sets = [...FIXED];
for (let i = 0; i < RANDOM_SETS; i++) sets.push(randomSet(`random-${i}`, 6 + rand(27), REQUESTS_PER_SET, i % 2 === 0));
sets.push(randomSet("capacity", 128, 256, false));

// The two reference releases disagree on 34 requests. Check the current
// behavior unconditionally, then pin every difference from the older API.
const changes = [];
for (const set of sets) {
  const actual = runZig(set);
  const [older, current] = await Promise.all(RELEASES.map(async (release) => {
    const expected = await runHono(release.Hono, set);
    release.compared += expected.length;
    release.matches += expected.flat().length;
    return expected;
  }));
  for (const [i, value] of current.entries()) {
    const context = JSON.stringify([set.name, ...set.requests[i]]);
    assert.deepStrictEqual(actual[i], value, `4.13.27 mismatch for ${context}`);
    const missing = value.filter(({ index }) => !older[i].some((match) => match.index === index));
    assert.deepStrictEqual(older[i], value.filter((hit) => !missing.includes(hit)), `4.12.14 drift for ${context}`);
    if (missing.length) changes.push([set.name, i, ...missing.map((match) => match.index)]);
  }
}
assert.equal(changes.length, 34, "unexpected number of affected requests");
for (const row of changes) assert.equal(row.length, 3, "expected one missing registration per request");
assert.deepStrictEqual(changes, legacy, "legacy behavior changed");
for (const { alias, version, compared, matches } of RELEASES) {
  assert.equal(compared, EXPECTED_COMPARISONS, `${alias}: comparison count changed`);
  assert.ok(matches > 0);
  console.log(`${alias}@${version} compared ${compared} requests in ${sets.length} sets with ${matches} matches`);
}
console.log(`4.13.27 matched every request. 4.12.14 differs on ${changes.length} requests.`);
