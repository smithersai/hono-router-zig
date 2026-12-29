const std = @import("std");
const t = std.testing;
const api = @import("root.zig");
const Router = api.Router;
const Route = api.Route;

fn get(path: []const u8) Route {
    return .{ .method = .GET, .path = path };
}

fn expectIndices(router: *const Router, method: api.Method, path: []const u8, expected: []const usize) !void {
    var iter = try router.lookup(method, path);
    for (expected) |index| {
        const match = iter.next() orelse return error.MissingMatch;
        try t.expectEqual(index, match.index);
    }
    try t.expect(iter.next() == null);
    try t.expect(iter.next() == null);
}

test "stable merge preserves wildcard, parameter and literal registrations" {
    var router = try Router.init(t.allocator, &.{
        .{ .method = .ALL, .path = "*" },
        get("/items/:id"),
        get("/:area/me"),
        get("/items/me"),
        get("/items/:id"),
        .{ .method = .POST, .path = "/items/*" },
        get("/*"),
    });
    defer router.deinit();
    try expectIndices(&router, .GET, "/items/me", &.{ 0, 1, 2, 3, 4, 6 });
    try expectIndices(&router, .POST, "/items/me", &.{ 0, 5 });
    try expectIndices(&router, .OPTIONS, "/items", &.{0});
    try expectIndices(&router, .GET, "/other/me", &.{ 0, 2, 6 });
    try expectIndices(&router, .GET, "/items", &.{ 0, 6 });
}

test "wildcards include the prefix while parameter segments cannot be empty" {
    var router = try Router.init(t.allocator, &.{
        get("/"), get("/a"), get("/a/"), get("/a/*"), get("/a/:id"), get("/a/:id/"), get("/a/:id/*"),
    });
    defer router.deinit();
    try expectIndices(&router, .GET, "/", &.{0});
    try expectIndices(&router, .GET, "/a", &.{ 1, 3 });
    try expectIndices(&router, .GET, "/a/", &.{ 2, 3 });
    try expectIndices(&router, .GET, "/a/z", &.{ 3, 4, 6 });
    try expectIndices(&router, .GET, "/a/z/", &.{ 3, 5, 6 });
    try expectIndices(&router, .GET, "/a/z/more/here", &.{ 3, 6 });
    try expectIndices(&router, .GET, "/aa", &.{});
}

test "mount root preserves a trailing slash, other children take one separator" {
    var router = try Router.init(t.allocator, &.{
        .{ .method = .GET, .prefix = "/v1", .path = "/" },
        .{ .method = .GET, .prefix = "/v1/", .path = "/" },
        .{ .method = .GET, .prefix = "/v1/", .path = "/b" },
        .{ .method = .GET, .prefix = "/", .path = "/v1" },
        .{ .method = .GET, .prefix = "/v1", .path = "*" },
        .{ .method = .GET, .prefix = "/v1", .path = "/b" },
    });
    defer router.deinit();
    try expectIndices(&router, .GET, "/v1", &.{ 0, 3, 4 });
    try expectIndices(&router, .GET, "/v1/", &.{ 1, 4 });
    try expectIndices(&router, .GET, "/v1/b", &.{ 2, 4, 5 });
}

test "interleaved iterators retain independent captures, including the mount" {
    var router = try Router.init(t.allocator, &.{
        .{ .method = .PATCH, .prefix = "/:org", .path = "/items/:item_id" },
        .{ .method = .ALL, .path = "/acme/:type/*" },
    });
    defer router.deinit();
    var one = try router.lookup(.PATCH, "/acme/items/1");
    var two = try router.lookup(.PATCH, "/beta/items/2");
    const first = one.next().?;
    const second = two.next().?;
    const third = one.next().?;
    try t.expectEqualStrings("1", first.get("item_id").?);
    try t.expectEqualStrings("beta", second.get("org").?);
    try t.expectEqualStrings("items", third.get("type").?);
    try t.expect(third.get("org") == null);
    try t.expect(two.next() == null);
}

test "literal dots are not patterns, names and values retain case" {
    var buffer = [_]u8{ '/', 'v', '1', '.', '0', '/', ':', 'I', 'd' };
    var router = try Router.init(t.allocator, &.{get(&buffer)});
    defer router.deinit();
    @memset(&buffer, 'x');
    var it = try router.lookup(.GET, "/v1.0/Z_0-A");
    const hit = it.next().?;
    try t.expectEqualStrings("Z_0-A", hit.get("Id").?);
    try t.expect(hit.get("id") == null);
    try expectIndices(&router, .GET, "/v1x0/Z", &.{});
    try expectIndices(&router, .GET, "/V1.0/Z", &.{});
}

test "reject unsupported path syntax before returning matches" {
    var router = try Router.init(t.allocator, &.{get("*")});
    defer router.deinit();
    for ([_][]const u8{ "", "a", "/a//b", "/a/.", "/../" }) |path| {
        try t.expectError(error.InvalidPath, router.lookup(.GET, path));
    }
    for ([_][]const u8{ "/x?t=1", "/x#t", "/é", "/a%20b", "/:x", "/*" }) |path| {
        try t.expectError(error.UnsupportedSegment, router.lookup(.GET, path));
    }
    try t.expectError(error.InvalidMethod, router.lookup(.ALL, "/"));
}

test "the parameter limit counts the prefix and every child capture" {
    const base = "/:a/:b/:c/:d/:e/:f/:g/:h";
    const child = "/:i/:j/:k/:l/:m/:n/:o/:p";
    var router = try Router.init(t.allocator, &.{
        .{ .method = .GET, .prefix = base, .path = child },
    });
    defer router.deinit();
    var it = try router.lookup(.GET, "/A/B/C/D/E/F/G/H/I/J/K/L/M/N/O/P");
    const hit = it.next() orelse return error.MissingMatch;
    try t.expectEqual(16, hit.params().len);
    for (hit.params(), 0..) |param, i| {
        try t.expectEqualStrings("abcdefghijklmnop"[i..][0..1], param.name);
        try t.expectEqualStrings("ABCDEFGHIJKLMNOP"[i..][0..1], param.value);
    }
    try t.expect(it.next() == null);
    try t.expectError(error.TooManyParams, Router.init(t.allocator, &.{
        .{ .method = .GET, .prefix = base, .path = child ++ "/:q" },
    }));
}

test "abort the entire build for unsupported or ambiguous route definitions" {
    try t.expectError(error.InvalidPath, Router.init(t.allocator, &.{get("users")}));
    try t.expectError(error.InvalidWildcard, Router.init(t.allocator, &.{get("/a/*/extra")}));
    try t.expectError(error.InvalidWildcard, Router.init(t.allocator, &.{.{ .method = .GET, .prefix = "/*", .path = "/" }}));
    try t.expectError(error.InvalidParam, Router.init(t.allocator, &.{get("/:")}));
    try t.expectError(error.InvalidParam, Router.init(t.allocator, &.{get("/:id?")}));
    try t.expectError(error.DuplicateParam, Router.init(t.allocator, &.{ get("/ok"), get("/:id/:id") }));
    try t.expectError(error.TooManyParams, Router.init(t.allocator, &.{get("/:a/:b/:c/:d/:e/:f/:g/:h/:i/:j/:k/:l/:m/:n/:o/:p/:q")}));
}

fn allocations(a: std.mem.Allocator) !void {
    var router = try Router.init(a, &.{
        get("*"),
        .{ .method = .GET, .path = "/:id", .prefix = "/items" },
        get("/items/me"),
    });
    defer router.deinit();
    try expectIndices(&router, .GET, "/items/me", &.{ 0, 1, 2 });
}

test "release every partial route table on allocation failure" {
    try t.checkAllAllocationFailures(t.allocator, allocations, .{});
}
