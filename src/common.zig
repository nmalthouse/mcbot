const std = @import("std");
const J = std.json;

///User must call deinit on returned object
pub fn readJson(io: std.Io, dir: std.Io.Dir, filename: []const u8, alloc: std.mem.Allocator, comptime T: type) !J.Parsed(T) {
    const slice = try dir.readFileAlloc(io, filename, alloc, .unlimited);
    defer alloc.free(slice);
    const parsed = try J.parseFromSlice(T, alloc, slice, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
    return parsed;
}

pub fn freeJson(comptime T: type, alloc: std.mem.Allocator, item: T) void {
    std.json.parseFree(T, item, .{ .allocator = alloc, .ignore_unknown_fields = true });
}
