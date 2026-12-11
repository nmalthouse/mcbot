// fuck it

const std = @import("std");

const Node = struct {
    const empty: Node = .{ .key = 0, .ptrs = &.{} };

    user_id: u32 = 0,
    key: u8,
    ptrs: []Node,

    pub fn deinit(n: Node, alloc: std.mem.Allocator) void {
        for (n.ptrs) |*ptr|
            ptr.deinit(alloc);

        alloc.free(n.ptrs);
    }

    pub fn insert(n: *Node, alloc: std.mem.Allocator, string: []const u8, user_id: u32) !void {
        if (string.len == 0) {
            if (n.user_id != 0) {
                std.debug.print("clobbering user_id: {d}\n", .{n.user_id});
            }
            n.user_id = user_id;
            return;
        }
        const p = string[0];
        // search for an existing prefix
        for (n.ptrs) |*child| {
            if (child.key == p) { //found prefix;
                return child.insert(alloc, string[1..], user_id);
            }
        }

        // no prefix found, create a new key

        const i = n.ptrs.len;
        n.ptrs = try alloc.realloc(n.ptrs, i + 1);

        n.ptrs[i] = .empty;
        n.ptrs[i].key = p;

        return n.ptrs[i].insert(alloc, string[1..], user_id);
    }

    pub fn jsonStringify(v: Node, jwr: anytype) !void {
        try jwr.beginObject();
        {
            if (v.user_id != 0) {
                try jwr.objectField("id");
                try jwr.write(v.user_id);
            }
            try jwr.objectField("key");
            try jwr.write(@as([]const u8, &.{v.key}));
            try jwr.objectField("child");
            try jwr.write(v.ptrs);
        }
        try jwr.endObject();
    }
};

const Trie = struct {
    alloc: std.mem.Allocator,
    root: Node,

    pub fn init(alloc: std.mem.Allocator) !@This() {
        const r: @This() = .{
            .root = .empty,
            .alloc = alloc,
        };

        return r;
    }

    pub fn deinit(self: *@This()) void {
        self.root.deinit(self.alloc);
    }

    pub fn toJson(self: *Trie, wr: *std.Io.Writer) !void {
        var jwr = std.json.Stringify{
            .writer = wr,
        };

        try jwr.write(self.root);
    }
};

test {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    var t = try Trie.init(alloc);
    defer t.deinit();

    try t.root.insert(alloc, "hello", 1);
    try t.root.insert(alloc, "help", 2);
    try t.root.insert(alloc, "doctor", 3);
    try t.root.insert(alloc, "dolittle", 4);
    try t.root.insert(alloc, "doth", 5);

    var out = try std.Io.Dir.cwd().createFile(io, "trie.json", .{});
    defer out.close(io);
    var buf: [256]u8 = undefined;

    var wr = out.writer(io, &buf);

    try t.toJson(&wr.interface);

    try wr.flush();
}
