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
