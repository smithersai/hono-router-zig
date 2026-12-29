//! In-memory route selection for the simple Hono patterns used by our callers.
//! Supply a path after URL processing. There is no HTTP server in this library.
const std = @import("std");
const Text = []const u8;
const Allocator = std.mem.Allocator;

pub const Method = enum { GET, POST, PUT, DELETE, OPTIONS, PATCH, ALL };
pub const Route = struct {
    method: Method,
    path: Text,
    /// Mount a child registration beneath this optional path.
    prefix: ?Text = null,
};
pub const Param = struct { name: Text, value: Text };
pub const max_params = 16;

pub const Match = struct {
    index: usize,
    count: usize = 0,
    values: [max_params]Param = undefined,

    /// The returned slice belongs to this match. Keep the router and the
    /// request path alive while reading the names and values.
    pub fn params(self: *const Match) []const Param {
        return self.values[0..self.count];
    }

    pub fn get(self: *const Match, name: Text) ?Text {
        for (self.params()) |param| {
            if (std.mem.eql(u8, param.name, name)) return param.value;
        }
        return null;
    }
};

const Segment = union(enum) { literal: Text, param: Text };
const Pattern = struct {
    index: usize,
    method: Method,
    segments: []const Segment,
    tail: bool,

    fn match(self: Pattern, method: Method, path: Text) ?Match {
        if (self.method != .ALL and self.method != method) return null;
        var parts = std.mem.splitScalar(u8, path[1..], '/');
        var result = Match{ .index = self.index };
        for (self.segments) |segment| {
            const part = parts.next() orelse return null;
            switch (segment) {
                .literal => |text| if (!std.mem.eql(u8, text, part)) return null,
                .param => |name| {
                    if (part.len == 0) return null;
                    result.values[result.count] = .{ .name = name, .value = part };
                    result.count += 1;
                },
            }
        }
        if (!self.tail and parts.next() != null) return null;
        return result;
    }
};

const PathError = error{ InvalidPath, UnsupportedSegment };
const BuildError = Allocator.Error || PathError || error{ InvalidParam, DuplicateParam, TooManyParams, InvalidWildcard };

fn literal(segment: Text) PathError!void {
    if (std.mem.eql(u8, segment, ".") or std.mem.eql(u8, segment, "..")) return error.InvalidPath;
    for (segment) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_' and c != '.') return error.UnsupportedSegment;
    }
}

fn partsOf(path: Text) PathError!std.mem.SplitIterator(u8, .scalar) {
    if (!std.mem.startsWith(u8, path, "/") or std.mem.find(u8, path, "//") != null) return error.InvalidPath;
    return std.mem.splitScalar(u8, path[1..], '/');
}

fn joined(a: Allocator, route: Route) BuildError!Text {
    const path = if (std.mem.eql(u8, route.path, "*")) "/*" else route.path;
    const base = route.prefix orelse return path;
    _ = try partsOf(base);
    _ = try partsOf(path);
    if (std.mem.findScalar(u8, base, '*') != null) return error.InvalidWildcard;
    // A root child preserves the base's trailing slash. Other children
    // always introduce one separator, including a wildcard child.
    if (std.mem.eql(u8, path, "/")) return base;
    if (std.mem.eql(u8, base, "/")) return path;
    const end = if (base[base.len - 1] == '/') base.len - 1 else base.len;
    return std.mem.concat(a, u8, &.{ base[0..end], path });
}

fn compile(a: Allocator, route: Route, index: usize) BuildError!Pattern {
    const path = try joined(a, route);
    var iter = try partsOf(path);
    var segments: std.ArrayList(Segment) = .empty;
    var tail = false;
    var names: [max_params]Text = undefined;
    var count: usize = 0;
    while (iter.next()) |part| {
        if (std.mem.eql(u8, part, "*")) {
            if (iter.next() != null) return error.InvalidWildcard;
            tail = true;
            break;
        }
        if (std.mem.startsWith(u8, part, ":")) {
            const name = part[1..];
            if (name.len == 0) return error.InvalidParam;
            for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return error.InvalidParam;
            if (count == max_params) return error.TooManyParams;
            for (names[0..count]) |seen| if (std.mem.eql(u8, name, seen)) return error.DuplicateParam;
            names[count] = name;
            count += 1;
            try segments.append(a, .{ .param = try a.dupe(u8, name) });
        } else {
            try literal(part);
            try segments.append(a, .{ .literal = try a.dupe(u8, part) });
        }
    }
    return .{ .index = index, .method = route.method, .segments = segments.items, .tail = tail };
}

const Bucket = std.ArrayList(Pattern);

pub const Router = struct {
    arena: std.heap.ArenaAllocator,
    literals: std.StringHashMapUnmanaged(Bucket) = .empty,
    dynamic: Bucket = .empty,

    /// Compile once. All route text is copied. Give each registration a
    /// handler in your own table at the same zero-based index.
    pub fn init(allocator: Allocator, routes: []const Route) BuildError!Router {
        var router = Router{ .arena = .init(allocator) };
        errdefer router.deinit();
        const a = router.arena.allocator();
        for (routes, 0..) |route, i| {
            const pattern = try compile(a, route, i);
            if (pattern.segments.len > 0 and pattern.segments[0] == .literal) {
                const entry = try router.literals.getOrPut(a, pattern.segments[0].literal);
                if (!entry.found_existing) entry.value_ptr.* = .empty;
                try entry.value_ptr.append(a, pattern);
            } else {
                try router.dynamic.append(a, pattern);
            }
        }
        return router;
    }

    pub fn deinit(self: *Router) void {
        self.arena.deinit();
    }

    /// Validate before returning any matches. ALL is registration-only.
    /// Lookups do not allocate or mutate the router.
    pub fn lookup(self: *const Router, method: Method, path: Text) (PathError || error{InvalidMethod})!Iterator {
        if (method == .ALL) return error.InvalidMethod;
        var parts = try partsOf(path);
        const first = parts.next().?;
        try literal(first);
        while (parts.next()) |part| try literal(part);
        return .{
            .method = method,
            .path = path,
            .specific = if (self.literals.get(first)) |bucket| bucket.items else &.{},
            .dynamic = self.dynamic.items,
        };
    }
};

pub const Iterator = struct {
    method: Method,
    path: Text,
    specific: []const Pattern,
    dynamic: []const Pattern,

    /// Merge the two already ordered lists so that a matching middleware
    /// registration stays in its original position among specific routes.
    pub fn next(self: *Iterator) ?Match {
        while (self.specific.len > 0 or self.dynamic.len > 0) {
            const take_specific = self.dynamic.len == 0 or
                (self.specific.len > 0 and self.specific[0].index < self.dynamic[0].index);
            const list = if (take_specific) &self.specific else &self.dynamic;
            const pattern = list.*[0];
            list.* = list.*[1..];
            if (pattern.match(self.method, self.path)) |hit| return hit;
        }
        return null;
    }
};

test {
    _ = @import("tests.zig");
}
