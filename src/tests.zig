const std = @import("std");
const Reg = @import("data_reg.zig");
const StringStorage = graph.StringStorage;
const graph = @import("graph");
const Proto = @import("protocol.zig");
const mcblockatlas = @import("mc_block_atlas.zig");

const Ctx = struct {
    alloc: std.mem.Allocator,
    str_store: StringStorage,
    reg: Reg.DataReg,

    pub fn init(alloc: std.mem.Allocator, io: std.Io) !*Ctx {
        const self = try alloc.create(@This());

        self.* = .{
            .alloc = alloc,
            .str_store = try .init(alloc),
            .reg = try .init(alloc, io, Proto.minecraftVersion, &self.str_store),
        };
        return self;
    }

    pub fn deinit(self: *Ctx) void {
        self.reg.deinit();
        self.str_store.deinit();
        self.alloc.destroy(self);
    }
};

fn vertToId(comptime vo: graph.za.Vec3) u8 {
    const v = vo.round();
    var num: u8 = 0;
    for (v.data) |d| {
        if (!(d == 0 or d == 1)) {
            @compileError("broke");
        }
        num = num << 1;
        num |= if (d > 0) 1 else 0;
    }

    //bit xyz
    //    4 2 1
    return switch (num) {
        else => @compileError("broke"),
        0 => 0,
        4 => 1,
        5 => 2,
        1 => 3,
        2 => 4,
        6 => 5,
        7 => 6,
        3 => 7,
    };
}

/// generate a lut:
/// index given by encodeRotation(eulerAngles)
pub fn main(init: std.process.Init) !void {
    const alloc = init.gpa;
    const io = init.io;

    var ctx = try Ctx.init(alloc, io);
    defer ctx.deinit();

    const client_dir = try std.Io.Dir.openDirAbsolute(io, "/tmp/mcbot_client_jar", .{});
    defer client_dir.close(io);
    //this will crash because opengl is not init, but the debug png is written before that
    var atlas = try mcblockatlas.buildAtlasBlocks(
        alloc,
        io,
        client_dir,
        ctx.reg.blocks,
        ctx.reg.statelist.items,
        ctx.reg.state_lut.items,
        &ctx.str_store,
        "debug/fuck.png",
    );
    atlas.deinit(alloc);
}
