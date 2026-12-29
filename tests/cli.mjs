import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { checkMounts } from "./mount.mjs";

const get = (path) => ["GET", path];
const good = { routes: [get("/x")], requests: [get("/x")] };
const batch = JSON.stringify(good);
const fail = [
  [], [batch, batch], [""], ["null"], ["[]"], ["{}"], ["{"],
  [batch.padEnd(32769)], [batch.replace(/^\{/, '{"routes":[],')],
  ...[
    { ...good, extra: true },
    { ...good, routes: Array(129).fill(get("/x")) },
    { ...good, requests: Array(257).fill(get("/x")) },
    ...[[], ["GET"], ["GET", null], ["GET", [65]], ["GET", "/x", "/", "/"],
      ["HEAD", "/x"], ["get", "/x"], get("/a/*/b"), get("/x/:id?"),
      ["GET", "/:id", "/:id"]].map((row) => ({ ...good, routes: [row] })),
    ...[[], ["GET", "/x", "/"], ["ALL", "/"], ["GET", "/?q=1"], get("x")].map(
      (row) => ({ ...good, requests: [...good.requests, row] })),
  ].map((input) => [JSON.stringify(input)]),
];
function run(args, code) {
  const child = spawnSync("./zig-out/bin/hono-router", args, { encoding: "utf8", timeout: 10000 });
  assert.ifError(child.error);
  assert.equal(child.status, code, JSON.stringify([args[0]?.slice(0, 120), child.stderr, child.signal]));
  if (code === 2) {
    assert.equal(child.stdout, "");
    assert.ok(child.stderr.trim());
  } else {
    assert.equal(child.stderr, "");
    return JSON.parse(child.stdout);
  }
}
for (const args of fail) run(args, 2);
assert.deepEqual(run([batch.padEnd(32768)], 0), [[{ index: 0, params: {} }]]);
assert.deepEqual(run(['{"routes":[],"requests":[["GET","/"]]}'], 0), [[]]);
assert.deepEqual(run(['{"routes":[],"requests":[]}'], 0), []);
console.log("Rejected " + fail.length + " malformed batches without partial output");
await checkMounts(["/", "/v1", "/v1/", "/users/:id", "/org/:org/:team/"]);
