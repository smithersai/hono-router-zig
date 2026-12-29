const std = @import("std");
const routes = @import("hono_router");
const Value = std.json.Value;
const Text = []const u8;

const Input = struct {
    routes: []const []const Value,
    requests: []const []const Value,
};

fn pair(row: []const Value, comptime registration: bool) !routes.Route {
    if (row.len != 2 and !(registration and row.len == 3)) return error.InvalidPair;
    for (row) |item| if (item != .string) return error.InvalidPair;
    const method = std.meta.stringToEnum(routes.Method, row[0].string) orelse return error.InvalidMethod;
    return .{ .method = method, .path = row[1].string, .prefix = if (row.len == 3) row[2].string else null };
}

fn batch(a: std.mem.Allocator, arg: Text) !Text {
    if (arg.len > 32768) return error.BatchTooLarge;
    const data = try std.json.parseFromSliceLeaky(Input, a, arg, .{ .duplicate_field_behavior = .@"error" });
    if (data.routes.len > 128 or data.requests.len > 256) return error.BatchTooLarge;
    const entries = try a.alloc(routes.Route, data.routes.len);
    for (entries, data.routes) |*entry, row| entry.* = try pair(row, true);
    var router = try routes.Router.init(a, entries);
    defer router.deinit();

    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.writeByte('[');
    for (data.requests, 0..) |row, i| {
        const request = try pair(row, false);
        var it = try router.lookup(request.method, request.path);
        if (i > 0) try w.writeByte(',');
        try w.writeByte('[');
        var first = true;
        while (it.next()) |hit| {
            if (!first) try w.writeByte(',');
            first = false;
            try w.print("{{\"index\":{d},\"params\":{{", .{hit.index});
            for (hit.params(), 0..) |param, j| {
                if (j > 0) try w.writeByte(',');
                try std.json.Stringify.value(param.name, .{}, w);
                try w.writeByte(':');
                try std.json.Stringify.value(param.value, .{}, w);
            }
            try w.writeAll("}}");
        }
        try w.writeByte(']');
    }
    try w.writeAll("]\n");
    return out.written();
}

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 2) {
        std.debug.print("usage: hono-router JSON_OBJECT\n", .{});
        return 2;
    }
    const replies = batch(a, args[1]) catch |err| {
        std.debug.print("{s}\n", .{@errorName(err)});
        return 2;
    };
    try std.Io.File.stdout().writeStreamingAll(init.io, replies);
    return 0;
}
