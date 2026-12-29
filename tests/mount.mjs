import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { Hono as Hono412 } from "hono412";
import { Hono as Hono413 } from "hono413";

export async function checkMounts(prefixes) {
  const paths = ["/", "/alpha", "/beta/:capture", "/alpha/*", "/*"];
  let compared = 0;
  for (const prefix of prefixes) {
    const base = prefix.replace(/:[A-Za-z0-9_]+/g, (_, i) => "m" + i).replace(/\/$/, "");
    const requests = ["", "/", "/alpha", "/alpha/", "/alpha/x", "/beta/v", "/beta/v/", "/other"]
      .map((suffix) => ["GET", (base + suffix) || "/"]);
    const routes = paths.map((path) => ["GET", path, prefix]);
    const input = JSON.stringify({ routes, requests });
    const matches = JSON.parse(execFileSync("./zig-out/bin/hono-router", [input], {
      timeout: 10000, encoding: "utf8",
    }));
    for (const Hono of [Hono412, Hono413]) {
      for (const kind of ["basePath", "route"]) {
        const target = kind === "basePath" ? new Hono().basePath(prefix) : new Hono();
        let trace;
        paths.forEach((pattern, index) => {
          target.get(pattern, async (c, next) => {
            trace.push({ index, params: { ...c.req.param() } });
            await next();
          });
        });
        const parent = kind === "route" ? new Hono().route(prefix, target) : target;
        parent.notFound((c) => c.text("done"));
        for (const [i, [, path]] of requests.entries()) {
          trace = [];
          assert.equal((await parent.request(path)).status, 200);
          assert.deepEqual(matches[i], trace, JSON.stringify([prefix, kind, path]));
          compared++;
        }
      }
    }
  }
  console.log(`Compared ${compared} mounted requests across ${prefixes.length} prefixes`);
}
