# Hono route selection for Zig

Find which handlers match a method and path, in registration order.
The library copies the route definitions into an immutable table. Requests
use borrowed slices and lookup allocates no memory. Use the result to
compare route selection with Hono 4.13.27 before moving a caller.

This covers static segments, named parameters, trailing wildcards and
mounts. It returns indices and captured text. Your application still owns
the handlers, middleware, URL processing and responses.

## Try it

Start in an empty directory on x86-64 Linux with Bash, Git and Zig 0.17.1.

```bash
git clone https://github.com/smithersai/hono-router-zig.git
cd hono-router-zig
zig build
tool=./zig-out/bin/hono-router
sample='{"routes":[["ALL","*"],["GET","/:id","/items"]],"requests":[["GET","/items/7"],["POST","/items/7"]]}'
"$tool" "$sample"
```

Expect exit 0 and this JSON line. GET matches both registrations. POST
matches only the first.

```json
[[{"index":0,"params":{}},{"index":1,"params":{"id":"7"}}],[{"index":0,"params":{}}]]
```

Try `"$tool" '{"routes":[],"requests":[["ALL","/"]]}'`. Expect exit
2, empty standard output and `InvalidMethod` on standard error. Run
`"$tool" "$sample"` again to recover.

The command takes one JSON object. Give each route a method, a pattern
and an optional third string for a parent prefix. Requests have only a
method and a path. Use at most 128 routes and 256 requests per batch.
The argument limit is 32,768 UTF-8 bytes. One invalid entry rejects the
whole batch. Use synthetic paths in the CLI because command arguments
may be visible in process listings.

## Use the module

In the same shell create a disposable sibling project.

```bash
cd ..
mkdir reader
cd reader
zig init
```

In the reader's `build.zig.zon`, add this line inside `.dependencies`.

```zig
.routes = .{ .path = "../hono-router-zig" },
```

Immediately after the declaration of `exe` in the reader's `build.zig`,
insert these lines.

```zig
const routes = b.dependency("routes", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("routes", routes.module("hono_router"));
```

Replace the reader's `src/main.zig` with this program.

```zig
const std = @import("std");
const routes = @import("routes");

pub fn main(init: std.process.Init) !void {
    var router = try routes.Router.init(init.gpa, &.{
        .{ .method = .GET, .prefix = "/items", .path = "/:id" },
    });
    defer router.deinit();

    var matches = try router.lookup(.GET, "/items/7");
    const out = std.Io.File.stdout();
    if (matches.next()) |hit| {
        try out.writeStreamingAll(init.io, hit.get("id").?);
        try out.writeStreamingAll(init.io, "\n");
    } else {
        try out.writeStreamingAll(init.io, "no match\n");
    }
}
```

Run `zig build run`. Expect a line containing `7`. Change only the
lookup method from `.GET` to `.POST` and run again. Expect `no match`.
Restore `.GET` in the lookup to get `7` again. Return to the library
with `cd ../hono-router-zig`. You can now remove the disposable reader.

## Matching contract

- Use GET, POST, PUT, DELETE, OPTIONS or PATCH. ALL is for registration.
  The caller decides how to handle HEAD and other methods.
- Pass the path after the host's URL processing. Use an initial slash
  and ASCII letters, digits, underscores, dots or hyphens in each
  segment. Preserve case and trailing slash. Empty internal segments,
  standalone dot segments, queries, fragments, percent escapes and
  non-ASCII text are outside the accepted grammar.
- A segment such as `:id` captures exactly one nonempty segment. Names
  allow letters, digits and underscores. Use at most 16 parameters with
  distinct names across a pattern and its prefix. Optional parameters,
  regular expressions and partial segment wildcards are unsupported.
- A terminal `/*` matches the prefix itself and its descendants.
  A lone `*` matches all paths. For a root child, a parent of `/a/`
  preserves the trailing slash. A parent of `/a` matches just `/a`.
  Other children use one separator. Prefixes cannot contain wildcards.
- `Router.init` copies strings. Call `deinit` once after all lookups
  are finished. Keep the router and the request text alive while using a
  match. The slice from `hit.params()` also borrows the match itself.
- `lookup` checks the entire path, then merges the bucket for its first
  literal segment with the dynamic registrations. An iterator yields all
  matching indices, including duplicates. A live handler can end the
  chain early. This library never calls a handler.

### Version boundary

The [differential suite](tests/oracle.mjs) compares every result with
the default Hono 4.13.27 router. It also runs Hono 4.12.14, which omits
one matching registration in each of 34 generated cases. The differences
involve overlapping named segments and trailing wildcards. For example,
different names at the same depth can matter when one pattern continues
with `/*`. [The recorded cases](tests/legacy.json) list the set name,
zero-based request position and omitted registration index. CI checks
the exact differences. Keep 4.12.14 callers on their existing router
until you have checked their own registration and middleware traces.

## Verify and clean up

Run these commands from the library directory. Expect ten tests per mode.

```bash
zig fmt --check build.zig build.zig.zon src
zig build test --summary all
zig build test -Doptimize=ReleaseSafe --summary all
```

The comparison needs Node 24.22.2, npm and network access to the npm
registry. It calls the two Hono packages in memory.

```bash
zig build
npm ci --prefix tests --ignore-scripts --no-fund --no-audit
bash tests/compare.sh
```

Expect 27 malformed batches rejected, 160 mounted requests compared,
and 5,896 requests across 120 route sets per release. All requests match
4.13.27. The 34 documented differences remain for 4.12.14. CI repeats
the comparison on Node 26.15.1.

To clean this checkout run
`rm -rf .zig-cache zig-out zig-pkg tests/node_modules`. Run `zig build`
again to restore the command.

[Release notes](CHANGELOG.md) · [MIT license](LICENSE)
