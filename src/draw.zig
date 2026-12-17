const std = @import("std");
const mcTypes = @import("mcContext.zig");
const McWorld = mcTypes.McWorld;
const Entity = mcTypes.Entity;
const Lua = graph.Lua;
const graph = @import("graph");
const common = @import("common.zig");
const mcBlockAtlas = @import("mc_block_atlas.zig");
const bot = @import("bot.zig");
const Bot = bot.Bot;
const vector = @import("vector.zig");
const V3f = vector.V3f;
const shortV3i = vector.shortV3i;
const V3i = vector.V3i;
const V2i = vector.V2i;
const astar = @import("astar.zig");
const Reg = @import("data_reg.zig");
const DrawStuff = struct {
    const VertMapxT = std.AutoHashMap(i32, ChunkVerts);
    const VertMapT = std.AutoHashMap(i32, VertMapxT);

    const RebuildItem = struct {
        vertex_array: ?std.ArrayList(CubeVert) = null,
        index_array: ?std.ArrayList(u32) = null,

        cx: i32,
        cy: i32,
        delete: bool,
    };

    const RebuildContext = struct {
        ready: std.array_list.Managed(RebuildItem),
        ready_mutex: std.Io.Mutex = .init,
    };

    const Verts = struct {
        map: VertMapT,

        pub fn init(alloc: std.mem.Allocator) @This() {
            return .{
                .map = VertMapT.init(alloc),
            };
        }

        pub fn deinit(self: *@This()) void {
            var it = self.map.iterator();
            while (it.next()) |kv| {
                var zit = kv.value_ptr.iterator();
                while (zit.next()) |zkv| { //Cubes
                    zkv.value_ptr.cubes.deinit();
                }
                kv.value_ptr.deinit();
            }
            self.map.deinit();
        }
    };

    const ChunkVerts = struct {
        cubes: Cubes,
    };
};
pub fn chunkRebuildThread(
    alloc: std.mem.Allocator,
    world: *McWorld,
    bot1: *Bot,
    ctx: *DrawStuff.RebuildContext,
    mc_atlas: *const mcBlockAtlas.McAtlasBlock,
) !void {
    var average: i96 = 0;
    var avg_count: i96 = 0;
    defer {
        if (avg_count > 0) {
            std.debug.print("average chunk build time: {d} us\n", .{@as(f64, @floatFromInt(@divFloor(average, avg_count))) / std.time.ns_per_us});
        }
    }
    defer std.debug.print("chunk rebuild exited\n", .{});
    const io = world.io;
    while (true) {
        //TODO render chunk sections instead of chunk columns,
        //test for visibility
        //TODO for now this just spins
        const max_chunk_build_time_ns = std.time.ns_per_s / (60);
        try io.sleep(.fromNanoseconds(std.time.ns_per_s / 50), .real);
        var chunk_build_timer = std.Io.Timestamp.now(io, .real);
        var num_removed: usize = 0;

        try bot1.modify_mutex.lock(io);
        const dim = bot1.dimension_id;
        bot1.modify_mutex.unlock(io);

        const cdata = world.chunkdata(dim);
        const num_items = blk: {
            try cdata.rw_lock.lockShared(io);
            defer cdata.rw_lock.unlockShared(io);
            const num_item = cdata.rebuild_notify.items.len;
            for (cdata.rebuild_notify.items, 0..) |item, rebuild_i| {
                const cbt = chunk_build_timer.untilNow(io, .real).toNanoseconds();
                if (cbt > max_chunk_build_time_ns) {
                    num_removed = rebuild_i;
                    break;
                }
                defer num_removed += 1;

                var should_delete: bool = false;
                var this_chunk_timer = std.Io.Timestamp.now(io, .real);
                defer {
                    const took = this_chunk_timer.untilNow(io, .real).toNanoseconds();
                    average += took;
                    avg_count += 1;
                }
                var fake_cubes: Cubes = .{
                    .vertices = .empty,
                    .indicies = .empty,
                    .alloc = alloc,
                    .shader = undefined,
                    .texture = undefined,
                    .vao = undefined,
                    .vbo = undefined,
                    .ebo = undefined,
                };
                errdefer fake_cubes.vertices.deinit(alloc);
                errdefer fake_cubes.indicies.deinit(alloc);

                if (cdata.x.get(item.x)) |xx| {
                    if (xx.get(item.y)) |chunk| {
                        for (chunk.sections.items, 0..) |sec, sec_i| {
                            //if (@divTrunc(@as(i32, @intFromFloat(pos.?.y)) - cdata.y_offset, 16) - @as(i32, @intCast(sec_i)) > 3)
                            //continue; //Only render chunks close to player, for quick render when debug
                            //if (!display_caves and sec_i < 7) continue;
                            if (sec.bits_per_entry == 0) continue;
                            //var s_it = mc.ChunkSection.DataIterator{ .buffer = sec.data.items, .bits_per_entry = sec.bits_per_entry };
                            //var block = s_it.next();

                            {
                                var i: u32 = 0;
                                while (i < 16 * 16 * 16) : (i += 1) {
                                    const block = sec.getBlockFromIndex(i);
                                    const binfo = world.reg.getBlockFromState(block.block);
                                    const bid = binfo.id;
                                    if (bid == 0)
                                        continue;
                                    //const colors = if (bid == grass_block_id) [_]u32{0x77c05aff} ** 6 else null;
                                    //const cc = [_]u32{0xffffffff} ** 6;
                                    const co = block.pos;
                                    const x = co.x + item.x * 16;
                                    const y = (co.y + @as(i32, @intCast(sec_i)) * 16) + cdata.y_offset;
                                    const z = co.z + item.y * 16;
                                    const fx: f32 = @floatFromInt(x);
                                    const fy: f32 = @floatFromInt(y);
                                    const fz: f32 = @floatFromInt(z);

                                    //up down north south east west
                                    const occlusion: [6]u16 = .{
                                        (cdata.getBlockLockOwned(V3i.new(x, y + 1, z)) orelse 0),
                                        (cdata.getBlockLockOwned(V3i.new(x, y, z - 1)) orelse 0),
                                        (cdata.getBlockLockOwned(V3i.new(x + 1, y, z)) orelse 0),

                                        (cdata.getBlockLockOwned(V3i.new(x, y - 1, z)) orelse 0),
                                        (cdata.getBlockLockOwned(V3i.new(x, y, z + 1)) orelse 0),
                                        (cdata.getBlockLockOwned(V3i.new(x - 1, y, z)) orelse 0),
                                    };
                                    //const ambient_default = [6]u32{ 0xffffffff, 0x222222ff, 0x888888ff, 0x777777ff, 0x999999ff, 0x888888ff };
                                    const ambient_default: [6]u32 = @splat(0xffff_ffff);
                                    const biome_tint: [6]u32 = @splat(0x64b01bff);

                                    const tw: f32 = @floatFromInt(mc_atlas.texture.w);
                                    const th: f32 = @floatFromInt(mc_atlas.texture.h);

                                    if (mc_atlas.getModelFromState(block.block)) |model| {
                                        if (model[1].baked_index != std.math.maxInt(u16)) {
                                            const bake = &mc_atlas.baked.items[model[1].baked_index];
                                            try bake.draw(occlusion, mc_atlas, &fake_cubes, .new(fx, fy, fz), model[1].texinfo);
                                        }

                                        for (model[0].cubes) |bcube| {
                                            const cubevert = mcBlockAtlas.cubeVerts(bcube.pos.add(.new(fx, fy, fz)), bcube.ext);
                                            for (bcube.facesRotatedIndex(model[1]), occlusion, 0..) |f_i, vis, fii| {
                                                const face = bcube.faces[f_i];
                                                if (face.atlas_index == std.math.maxInt(u16)) continue;
                                                const dir: mcBlockAtlas.Direction = @fromBackingInt(@intCast(fii));

                                                if (mc_atlas.isOccluding(vis, dir)) continue;

                                                //if (vis != 0) continue;

                                                const tpp = mc_atlas.getTextureFromIdx(face.atlas_index).pos();
                                                const tp = graph.za.Vec2.new(tpp.x, tpp.y);
                                                var uv_pre = [4]graph.za.Vec2{
                                                    tp.add(face.uvs[0]),
                                                    tp.add(face.uvs[1]),
                                                    tp.add(face.uvs[2]),
                                                    tp.add(face.uvs[3]),
                                                };
                                                for (&uv_pre) |*uu| {
                                                    uu.data[0] = uu.data[0] / tw;
                                                    uu.data[1] = uu.data[1] / th;
                                                }

                                                const col: [6]u32 = if (face.tint) biome_tint else if (model[0].ambientocclusion) ambient_default else @splat(0xffff_ffff);

                                                _ = col;
                                                _ = cubevert;
                                                if (true) {
                                                    //try fake_cubes.cubeFaceNew(cubevert, dir, uv_pre, col);
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        //vz.value_ptr.cubes.setData();
                    } else {
                        should_delete = true;
                        //TODO NOTIFY REMOVE UNLOADED CHUNK

                        //_ = vx.value_ptr.remove(item.y);
                        //vert_map.main_mutex.unlock();
                    }
                }
                {
                    try ctx.ready_mutex.lock(io);
                    defer ctx.ready_mutex.unlock(io);
                    if (should_delete) {
                        try ctx.ready.append(.{ .delete = true, .cx = item.x, .cy = item.y });
                    } else {
                        try ctx.ready.append(.{
                            .delete = false,
                            .vertex_array = fake_cubes.vertices,
                            .index_array = fake_cubes.indicies,
                            .cx = item.x,
                            .cy = item.y,
                        });
                    }
                }
            }
            break :blk num_item;
        };
        if (num_items > 0) {
            try cdata.rw_lock.lock(io);
            defer cdata.rw_lock.unlock(io);
            for (0..num_removed) |_| {
                _ = cdata.rebuild_notify.orderedRemove(0);
            }
        }
    }
}

pub fn drawThread(alloc: std.mem.Allocator, world: *McWorld) std.Io.Cancelable!void {
    drawThreadErr(alloc, world) catch |err| {
        std.debug.print("draw died {t}\n", .{err});

        if (@errorReturnTrace()) |errt| {
            std.debug.dumpErrorReturnTrace(errt);
        }

        return error.Canceled;
    };
}

fn drawctx_font_preflush(ptr: ?*anyopaque) void {
    const font: *graph.OnlineFont = @ptrCast(@alignCast(ptr orelse return));
    font.syncBitmapToGL();
}

pub fn drawThreadErr(alloc: std.mem.Allocator, world: *McWorld) !void {
    const InvMap = struct {
        default: []const [2]f32,
        generic_9x3: []const [2]f32,
    };
    const inv_map = try common.readJson(world.io, std.Io.Dir.cwd(), "inv_map.json", alloc, InvMap);
    defer inv_map.deinit();
    const io = world.io;

    // track the chunks we need to gl.setData on,
    // we do this outside of the critical section since setData is expensive?
    var rebuild_list = std.ArrayList(struct { i32, i32 }).empty;
    defer rebuild_list.deinit(alloc);

    var win = try graph.SDL.Window.createWindow("Debug mcbot Window", .{}, alloc, io);
    defer win.destroyWindow();

    const zip_extract_dir = "/tmp/mcbot_client_jar";
    //for blocks
    //look for a $(block.name).json in assets/minecraft/models/block
    //
    //first key from "texures" is the name of a png to associate with block
    //
    //assets/minecraft/textures/(here is the key from models/block)

    const cwd = std.Io.Dir.cwd();
    //std.Io.Dir.deleteDirAbsolute(io, zip_extract_dir) catch {};

    const client_dir = blk: {
        if (std.Io.Dir.openDirAbsolute(io, zip_extract_dir, .{})) |zip_dir| {
            break :blk zip_dir;
        } else |_| {}

        const client_dir = try cwd.createDirPathOpen(io, zip_extract_dir, .{});

        var in_zip = try cwd.openFile(io, "client.jar", .{});
        defer in_zip.close(io);
        var read_buf: [2048]u8 = undefined;
        var reader = in_zip.reader(io, &read_buf);

        try std.zip.extract(client_dir, &reader, .{});
        break :blk client_dir;
    };
    defer client_dir.close(io);

    var mc_atlas = try mcBlockAtlas.buildAtlasBlocks(
        alloc,
        io,
        client_dir,
        world.reg.blocks,
        world.reg.statelist.items,
        world.reg.state_lut.items,
        &world.str_store,
        "debug/mc_atlas_new.png",
    );
    //const mc_atlas = try mcBlockAtlas.buildAtlasGeneric(
    //    alloc,
    //    io,
    //    std.Io.Dir.cwd(),
    //    "res_pack",
    //    world.reg.blocks,
    //    "assets/minecraft/textures/block",
    //    "debug/mc_atlas.png",
    //);
    defer mc_atlas.deinit(alloc);

    const item_atlas = try mcBlockAtlas.buildAtlasGeneric(
        alloc,
        io,
        client_dir,
        "assets/minecraft/textures",
        world.reg.items,
        "item",
        "debug/mc_itematlas.png",
    );
    defer item_atlas.deinit(alloc);

    var strbuf: [32]u8 = undefined;
    var fbs = std.Io.Writer.fixed(&strbuf);

    var invtex = try graph.Texture.initFromImgFile(alloc, io, client_dir, "assets/minecraft/textures/gui/container/inventory.png", .{ .mag_filter = graph.gl.NEAREST });
    defer invtex.deinit();

    var invtex2 = try graph.Texture.initFromImgFile(alloc, io, client_dir, "assets/minecraft/textures/gui/container/shulker_box.png", .{});
    defer invtex2.deinit();

    var camera = graph.Camera3D{};
    camera.near = 1.0 / 16.0;
    camera.far = 16 * 32;

    camera.pos.data = [_]f32{ -2.20040695e+02, 6.80385284e+01, 1.00785331e+02 };
    win.grabMouse(true);

    //A chunk is just a vertex array
    var vert_map = DrawStuff.Verts.init(alloc);
    defer vert_map.deinit();

    var position_synced = false;

    var font = try graph.OnlineFont.initFromBuffer(
        alloc,
        try std.Io.Dir.cwd().readFileAlloc(io, "ratgraph/asset/fonts/roboto.ttf", alloc, .unlimited),
        32,
        .{ .dealloc_buffer = true },
    );
    defer font.deinit();

    const M = graph.SDL.keycodes.Keymod;
    const None = comptime M.mask(&.{.NONE});
    const KeyMap = graph.Bind(&.{
        .{ .name = "print_coord", .bind = .{ .C, None } },
        .{ .name = "toggle_draw_nodes", .bind = .{ .T, None } },
        .{ .name = "toggle_inventory", .bind = .{ .E, None } },
        .{ .name = "toggle_caves", .bind = .{ .F, None } },
    });
    var testmap = KeyMap.init();

    var draw_nodes: bool = false;

    const bot1 = &(world.bot_threads[0].?.bot);
    const tp: graph.ImmediateDrawingContext.TextParam = .{ .color = 0xff, .px_size = font.font.font_size, .font = &font.font };
    //const grass_block_id = world.reg.getBlockFromName("grass_block");

    var gctx = try graph.ImmediateDrawingContext.init(alloc, &win.shaderctx);
    defer gctx.deinit();
    defer gctx.preflush_cb_ptr = null;
    gctx.preflush_cb_ptr = @ptrCast(&font);
    gctx.preflush_cb = drawctx_font_preflush;
    var cubes = Cubes.init(alloc, mc_atlas.texture, graph.ImmediateDrawingContext.textured_tri_3d_shader);
    defer cubes.deinit();

    var astar_ctx_mutex: std.Io.Mutex = .init;
    var astar_ctx = astar.AStarContext.init(alloc, world, bot1.dimension_id);
    defer astar_ctx.deinit();
    {
        gctx.begin(0x263556ff, win.screen_dimensions.toF());
        win.pumpEvents(.poll);
        graph.gl.Clear(graph.gl.DEPTH_BUFFER_BIT);
        gctx.text(.{ .x = 40, .y = 30 }, "LOADING CHUNKS", tp);
        gctx.end(null);
        win.swap();
    }
    var draw_inventory = false;
    var display_caves = false;

    var rebuild_ctx = DrawStuff.RebuildContext{
        .ready = std.array_list.Managed(DrawStuff.RebuildItem).init(alloc),
    };

    var rebuild_thread = try io.concurrent(chunkRebuildThread, .{
        alloc,
        world,
        bot1,
        &rebuild_ctx,
        &mc_atlas,
    });
    defer rebuild_thread.cancel(io) catch {};
    defer { //This must happend before rebuild_thread tries to join
        rebuild_ctx.ready_mutex.lockUncancelable(io);
        rebuild_ctx.ready.deinit();
    }

    //const ts = 30;

    //graph.c.glPolygonMode(graph.c.GL_FRONT_AND_BACK, graph.c.GL_LINE);
    while (!win.should_exit) {
        try io.checkCancel();

        try bot1.modify_mutex.lock(io);
        const dim_id = bot1.dimension_id;
        bot1.modify_mutex.unlock(io);

        graph.gl.Enable(graph.gl.CULL_FACE);
        graph.gl.CullFace(graph.gl.BACK);
        gctx.begin(0x467b8cff, win.screen_dimensions.toF());
        cubes.clear();
        win.pumpEvents(.poll);
        camera.updateDebugMove(.{
            .down = win.keyHigh(.LSHIFT),
            .up = win.keyHigh(.SPACE),
            .left = win.keyHigh(.A),
            .right = win.keyHigh(.D),
            .fwd = win.keyHigh(.W),
            .bwd = win.keyHigh(.S),
            .mouse_delta = win.mouse.delta,
            .scroll_delta = win.mouse.wheel_delta.y,
        });
        const cmatrix = camera.getMatrix(3840.0 / 2160.0);

        for (win.keys.slice()) |key| {
            switch (testmap.getWithMod(key.key_id, 0) orelse continue) {
                .print_coord => std.debug.print("Camera pos: {any}\n", .{camera.pos}),
                .toggle_draw_nodes => draw_nodes = !draw_nodes,
                .toggle_inventory => draw_inventory = !draw_inventory,
                .toggle_caves => display_caves = !display_caves,
            }
        }
        {
            try world.entities_mutex.lock(io);
            defer world.entities_mutex.unlock(io);
            var e_it = world.entities.valueIterator();
            while (e_it.next()) |e| {
                try drawTextCube(&win, &gctx, cmatrix, &cubes, e.pos, mc_atlas.getTextureRec(88), @tagName(e.kind), tp);
            }
        }
        //{
        //    world.sign_waypoints_mutex.lock();
        //    defer world.sign_waypoints_mutex.unlock();
        //    var w_it = world.sign_waypoints.iterator();
        //    while (w_it.next()) |w| {
        //        try drawTextCube(&win, &gctx, cmatrix, &cubes, w.value_ptr.pos.toF(), mc_atlas.getTextureRec(88), w.key_ptr.*, &font);
        //    }
        //}

        if (draw_nodes and astar_ctx_mutex.tryLock()) {
            defer astar_ctx_mutex.unlock(io);
            var it = astar_ctx.openq.iterator();
            while (it.next()) |item| {
                try cubes.cubeExtra(
                    @as(f32, @floatFromInt(item.x)),
                    @as(f32, @floatFromInt(item.y)),
                    @as(f32, @floatFromInt(item.z)),
                    0.7,
                    0.2,
                    0.6,
                    mc_atlas.getTextureRec(1),
                    0,
                    @splat(0xcb41dbff),
                );
            }
            var cit = astar_ctx.closed.valueIterator();
            while (cit.next()) |itemp| {
                const item = itemp.*;
                const vv = V3f.newi(item.x, item.y, item.z);
                try cubes.cubeExtra(
                    @as(f32, @floatFromInt(item.x)),
                    @as(f32, @floatFromInt(item.y)),
                    @as(f32, @floatFromInt(item.z)),
                    0.7,
                    0.2,
                    0.6,
                    mc_atlas.getTextureRec(1),
                    0,
                    @splat(0xff0000ff),
                );
                _ = fbs.consumeAll();
                const H = item.H * 20;
                try fbs.print("{d} {d}: {d}", .{ H, item.G, item.G + H });
                try drawTextCube(&win, &gctx, cmatrix, &cubes, vv, graph.Rec(0, 0, 0, 0), fbs.buffered(), tp);
            }
        }

        if (world.chunkdata(dim_id).rw_lock.tryLockShared(io)) {
            defer world.chunkdata(dim_id).rw_lock.unlockShared(io);
            {
                //Camera raycast to block
                const point_start = camera.pos;
                const count = 10;
                var t: f32 = 1;
                var i: u32 = 0;
                while (t < count) {
                    i += 1;
                    const mx = camera.front.data[0];
                    const my = camera.front.data[1];
                    const mz = camera.front.data[2];
                    t += 0.001;

                    const next_xt = if (@abs(mx) < 0.001) 100000 else ((if (mx > 0) @ceil(mx * t + point_start.data[0]) else @floor(mx * t + point_start.data[0])) - point_start.data[0]) / mx;
                    const next_yt = if (@abs(my) < 0.001) 100000 else ((if (my > 0) @ceil(my * t + point_start.data[1]) else @floor(my * t + point_start.data[1])) - point_start.data[1]) / my;
                    const next_zt = if (@abs(mz) < 0.001) 100000 else ((if (mz > 0) @ceil(mz * t + point_start.data[2]) else @floor(mz * t + point_start.data[2])) - point_start.data[2]) / mz;
                    if (i > 10) break;

                    t = @min(next_xt, next_yt, next_zt);
                    if (t > count)
                        break;

                    const point = point_start.add(camera.front.scale(t + 0.01)).data;
                    //const point = point_start.lerp(point_end, t / count).data;
                    const pi = V3i{
                        .x = @as(i32, @intFromFloat(@floor(point[0]))),
                        .y = @as(i32, @intFromFloat(@floor(point[1]))),
                        .z = @as(i32, @intFromFloat(@floor(point[2]))),
                    };
                    if (world.chunkdata(dim_id).getBlockLockOwned(pi)) |block| {
                        const cam_pos = world.chunkdata(dim_id).getBlockLockOwned(V3f.fromZa(camera.pos).toIFloor()) orelse 0;
                        if (block != 0 and cam_pos == 0) {
                            try cubes.cubeExtra(
                                @as(f32, @floatFromInt(pi.x)),
                                @as(f32, @floatFromInt(pi.y)),
                                @as(f32, @floatFromInt(pi.z)),
                                1.1,
                                1.2,
                                1.1,
                                mc_atlas.getTextureRec(1),
                                0,
                                @splat(0xcb41db66),
                            );
                            if (win.keyHigh(.LSHIFT)) {
                                const center = win.screen_dimensions.toF().smul(0.5);
                                gctx.textFmt(center, "{d}", .{block}, tp);
                            }

                            if (win.mouse.left == .rising) {
                                try bot1.modify_mutex.lock(io);
                                defer bot1.modify_mutex.unlock(io);
                                bot1.action_index = null;
                            }
                            if (win.mouse.right == .rising) {
                                std.debug.print("DOING THE FLOOD\n", .{});
                            }

                            break;
                        }
                    }
                }
            }
        }

        {
            rebuild_list.clearRetainingCapacity();
            if (rebuild_ctx.ready_mutex.tryLock()) {
                defer rebuild_ctx.ready_mutex.unlock(io);
                for (rebuild_ctx.ready.items) |rd| {
                    const vx = try vert_map.map.getOrPut(rd.cx);
                    if (!vx.found_existing) {
                        vx.value_ptr.* = DrawStuff.VertMapxT.init(alloc);
                    }
                    const vz = try vx.value_ptr.getOrPut(rd.cy);
                    if (!vz.found_existing) {
                        vz.value_ptr.cubes = Cubes.init(alloc, mc_atlas.texture, graph.ImmediateDrawingContext.textured_tri_3d_shader);
                    }
                    if (rd.delete) {
                        vz.value_ptr.cubes.deinit();
                        _ = vx.value_ptr.remove(rd.cy);
                    } else {
                        vz.value_ptr.cubes.deinit();
                        vz.value_ptr.cubes.vertices = rd.vertex_array.?;
                        vz.value_ptr.cubes.indicies = rd.index_array.?;
                        try rebuild_list.append(alloc, .{ rd.cx, rd.cy });
                    }
                }
                try rebuild_ctx.ready.resize(0);
            }

            for (rebuild_list.items) |rb| {
                const vx = vert_map.map.getPtr(rb[0]) orelse continue;
                const vz = vx.getPtr(rb[1]) orelse continue;

                vz.cubes.setData();
            }
        }

        { //Draw the chunks
            graph.gl.Enable(graph.gl.BLEND);
            var it = vert_map.map.iterator();
            while (it.next()) |kv| {
                var zit = kv.value_ptr.iterator();
                while (zit.next()) |kv2| {
                    kv2.value_ptr.cubes.draw(cmatrix, graph.za.Mat4.identity());

                    //kv2.value_ptr.cubes.draw(win.screen_dimensions, cmatrix);
                }
            }
        }

        {
            try bot1.modify_mutex.lock(io);
            defer bot1.modify_mutex.unlock(io);
            if (bot1.pos) |bpos| {
                if (!position_synced) {
                    position_synced = true;
                    camera.pos = graph.za.Vec3.new(@floatCast(bpos.x), @floatCast(bpos.y + 3), @floatCast(bpos.z));
                }
                const p = bpos.toF32();
                try cubes.cubeExtra(
                    p.x - 0.3,
                    p.y,
                    p.z - 0.3,
                    0.6,
                    1.8,
                    0.6,
                    mc_atlas.getTextureRec(1),
                    0,
                    @splat(0xcb41dbff),
                );
            }
            if (bot1.action_list.items.len > 0) {
                const list = bot1.action_list.items;
                var last_pos = bot1.pos.?;
                var i: usize = list.len;
                while (i > 0) : (i -= 1) {
                    switch (list[i - 1]) {
                        .movement => |move| {
                            const color: u32 = switch (move.kind) {
                                .walk => 0xff0000ff,
                                .fall => 0x0fff00ff,
                                .jump => 0x000fffff,
                                .ladder => 0x2222ffff,
                                .gap => 0x00ff00ff,
                                else => 0x000000ff,
                            };
                            const p = move.pos.toF32();
                            const lp = last_pos.toF32();
                            gctx.line3D(graph.za.Vec3.new(lp.x, lp.y + 1, lp.z), graph.za.Vec3.new(p.x, p.y + 1, p.z), 0xffffffff, 2);
                            last_pos = move.pos;
                            try cubes.cubeExtra(
                                p.x,
                                p.y,
                                p.z,
                                0.2,
                                0.2,
                                0.2,
                                mc_atlas.getTextureRec(1),
                                0,
                                @splat(color),
                            );
                        },
                        else => {},
                    }
                }
            }
        }

        cubes.setData();
        cubes.draw(graph.za.Mat4.identity(), cmatrix);
        //cubes.draw(win.screen_dimensions, cmatrix);

        graph.gl.Clear(graph.gl.DEPTH_BUFFER_BIT);
        if (draw_inventory) {
            try bot1.modify_mutex.lock(io);
            defer bot1.modify_mutex.unlock(io);
            try world.entities_mutex.lock(io);
            defer world.entities_mutex.unlock(io);
            const area = graph.Rec(0, 0, @divTrunc(win.screen_dimensions.x, 3), @divTrunc(win.screen_dimensions.x, 3));
            const invtexrec = graph.Rec(0, 0, 176, 166);
            const sx = area.w / invtexrec.w;
            const sy = area.h / invtexrec.h;
            gctx.rectTex(area, invtexrec, invtex);
            for (bot1.inventory.slots.items, 0..) |slot, i| {
                const rr = inv_map.value.default[i];
                const rect = graph.Rec(area.x + rr[0] * sx, area.y + rr[1] * sy, 16 * sx, 16 * sy);
                if (slot.count > 0) {
                    if (item_atlas.getTextureRecO(slot.item_id)) |tr| {
                        gctx.rectTex(rect, tr, item_atlas.texture);
                    } else {
                        const item = world.reg.getItem(slot.item_id);
                        if (world.reg.getBlockFromNameI(item.name)) |block| {
                            if (mc_atlas.getTextureRecO(block.id)) |tr| {
                                gctx.rectTex(rect, tr, mc_atlas.texture);
                            }
                        } else {
                            gctx.text(rect.pos(), item.name, tp);
                        }
                    }
                    gctx.textFmt(rect.pos().add(.{ .x = 0, .y = rect.h / 2 }), "{d}", .{slot.count}, tp);
                }
            }

            if (bot1.interacted_inventory.win_id != null) {
                drawInventory(&gctx, &mc_atlas, &item_atlas, &world.reg, area.addV(area.w + 20, 0), &bot1.interacted_inventory, tp);
            }
            const statsr = graph.Rec(0, area.y + area.h, 400, 300);
            gctx.rect(statsr, 0xffffffff);
            gctx.textFmt(
                statsr.pos().add(.{ .x = 0, .y = 10 }),
                "health :{d}/20\nhunger: {d}/20\nName: {s}\nSaturation: {d}\nEnt id: {d}\nent count: {d}",
                .{
                    bot1.health,
                    bot1.food,
                    bot1.name,
                    bot1.food_saturation,
                    bot1.e_id,
                    world.entities.count(),
                },
                tp,
            );
        }
        gctx.rect(graph.Rec(@divTrunc(win.screen_dimensions.x, 2), @divTrunc(win.screen_dimensions.y, 2), 10, 10), 0xffffffff);

        { //binding info draw
            const num_lines = KeyMap.bindlist.len;
            const px_per_line = tp.px_size;
            const h = num_lines * tp.px_size;
            const area = graph.Rec(0, @as(f32, @floatFromInt(win.screen_dimensions.y)) - h, 500, h);
            var y = area.y;
            for (KeyMap.bindlist) |b| {
                gctx.textFmt(.{ .x = area.x, .y = y }, "{s}: {s}", .{ b.name, @tagName(b.bind[0]) }, tp);
                y += px_per_line;
            }
        }
        gctx.end(null);
        //try ctx.beginDraw(graph.itc(0x2f2f2fff));
        //ctx.drawText(40, 40, "hello", &font, 16, graph.itc(0xffffffff));
        //ctx.endDraw(win.screen_width, win.screen_height);
        win.swap();
    }
}
fn drawInventory(
    gctx: *graph.ImmediateDrawingContext,
    block_atlas: *const mcBlockAtlas.McAtlasBlock,
    item_atlas: *const mcBlockAtlas.McAtlas,
    reg: *const Reg.DataReg,
    area: graph.Rect,
    inventory: *const bot.Inventory,
    tp: graph.ImmediateDrawingContext.TextParam,
) void {
    const w = area.w;
    const icx = 9;
    const padding = 4;
    const iw: f32 = w / icx;
    //const h = w;
    for (inventory.slots.items, 0..) |slot, i| {
        const rr = graph.Rec(
            area.x + @as(f32, @floatFromInt(i % icx)) * iw,
            area.y + @as(f32, @floatFromInt(i / icx)) * iw,
            iw - padding,
            iw - padding,
        );
        gctx.rect(rr, 0xffffffff);
        if (slot.count > 0) {
            if (item_atlas.getTextureRecO(slot.item_id)) |tr| {
                gctx.rectTex(rr, tr, item_atlas.texture);
            } else {
                const item = reg.getItem(slot.item_id);
                if (reg.getBlockFromNameI(item.name)) |block| {
                    if (block_atlas.getTextureRecO(block.id)) |tr| {
                        gctx.rectTex(rr, tr, block_atlas.texture);
                    }
                } else {
                    gctx.text(rr.pos(), item.name, tp);
                }
            }
            gctx.textFmt(rr.pos().add(.{ .x = 0, .y = rr.h / 2 }), "{d}", .{slot.count}, tp);
        }
    }
}
fn drawTextCube(win: *graph.SDL.Window, gctx: *graph.ImmediateDrawingContext, cmatrix: graph.za.Mat4, cubes: *Cubes, pos: V3f, tr: graph.Rect, text: []const u8, tp: graph.ImmediateDrawingContext.TextParam) !void {
    _ = cubes;
    _ = tr;
    //try cubes.cubeVec(pos, .{ .x = 0.5, .y = 0.5, .z = 0.5 }, tr);
    const tpos = cmatrix.mulByVec4(graph.za.Vec4.new(
        @floatCast(pos.x),
        @floatCast(pos.y),
        @floatCast(pos.z),
        1,
    ));
    const w = tpos.w();
    const z = tpos.z();
    const pp = graph.Vec2f.new(tpos.x() / w, tpos.y() / -w);
    const dist_in_blocks = 10;
    if (z < dist_in_blocks and z > 0 and @abs(pp.x) < 1 and @abs(pp.y) < 1) {
        const sw = win.screen_dimensions.toF().smul(0.5);
        const spos = pp.mul(sw).add(sw);
        gctx.text(spos, text, tp);
    }
}

pub const CubeVert = packed struct {
    x: f32,
    y: f32,
    z: f32,

    u: f32,
    v: f32,

    nx: f32,
    ny: f32,
    nz: f32,

    color: u32,

    tx: f32 = 0,
    ty: f32 = 0,
    tz: f32 = 0,
    ti: u16,
};

pub fn cubeVert(x: f32, y: f32, z: f32, u: f32, v: f32, nx: f32, ny: f32, nz: f32, color: u32, tx: f32, ty: f32, tz: f32, ti: u16) CubeVert {
    return .{
        .x = x,
        .y = y,
        .z = z,

        .u = u,
        .v = v,

        .nx = nx,
        .ny = ny,
        .nz = nz,

        .color = color,
        .tx = tx,
        .ty = ty,
        .tz = tz,
        .ti = ti,
    };
}

pub const Cubes = struct {
    const Rect = graph.Rect;
    const za = graph.za;
    const gl = graph.gl;
    const GL = graph.GL;
    const Self = @This();
    vertices: std.ArrayList(CubeVert),
    indicies: std.ArrayList(u32),
    alloc: std.mem.Allocator,

    shader: graph.glID,
    texture: graph.Texture,
    vao: c_uint = undefined,
    vbo: c_uint = undefined,
    ebo: c_uint = undefined,

    pub fn setData(self: *Self) void {
        gl.BindVertexArray(self.vao);
        GL.bufferData(gl.ARRAY_BUFFER, self.vbo, CubeVert, self.vertices.items);
        GL.bufferData(gl.ELEMENT_ARRAY_BUFFER, self.ebo, u32, self.indicies.items);
    }

    pub fn drawSimple(b: *Self, view: za.Mat4, model: za.Mat4, shader: graph.glID) void {
        gl.UseProgram(shader);
        GL.passUniform(b.shader, "view", view);
        GL.passUniform(b.shader, "model", model);

        gl.BindVertexArray(b.vao);
        gl.DrawElements(gl.TRIANGLES, @as(c_int, @intCast(b.indicies.items.len)), gl.UNSIGNED_INT, 0);
    }

    pub fn draw(b: *Self, view: za.Mat4, model: za.Mat4) void {
        gl.UseProgram(b.shader);
        const diffuse_loc = gl.GetUniformLocation(b.shader, "diffuse_texture");

        gl.Uniform1i(diffuse_loc, 0);
        gl.ActiveTexture(gl.TEXTURE0 + 0);
        gl.BindTexture(gl.TEXTURE_2D, b.texture.id);

        GL.passUniform(b.shader, "view", view);
        GL.passUniform(b.shader, "model", model);

        gl.BindVertexArray(b.vao);
        gl.DrawElements(gl.TRIANGLES, @as(c_int, @intCast(b.indicies.items.len)), gl.UNSIGNED_INT, 0);
        gl.ActiveTexture(gl.TEXTURE0);
    }

    pub fn init(alloc: std.mem.Allocator, texture: graph.Texture, shader: graph.glID) @This() {
        var ret = Self{
            .alloc = alloc,
            .vertices = .empty,
            .indicies = .empty,
            .texture = texture,
            .shader = shader,
        };

        gl.GenVertexArrays(1, @ptrCast(&ret.vao));
        gl.GenBuffers(1, @ptrCast(&ret.vbo));
        gl.GenBuffers(1, @ptrCast(&ret.ebo));

        GL.floatVertexAttrib(ret.vao, ret.vbo, 0, 3, CubeVert, "x"); //XYZ
        GL.floatVertexAttrib(ret.vao, ret.vbo, 1, 2, CubeVert, "u"); //RGBA
        GL.floatVertexAttrib(ret.vao, ret.vbo, 2, 3, CubeVert, "nx"); //RGBA
        GL.intVertexAttrib(ret.vao, ret.vbo, 3, 1, CubeVert, "color", gl.UNSIGNED_INT);
        GL.floatVertexAttrib(ret.vao, ret.vbo, 4, 3, CubeVert, "tx");
        GL.intVertexAttrib(ret.vao, ret.vbo, 5, 1, CubeVert, "ti", gl.UNSIGNED_SHORT);

        gl.BindVertexArray(ret.vao);
        GL.bufferData(gl.ARRAY_BUFFER, ret.vbo, CubeVert, ret.vertices.items);
        GL.bufferData(gl.ELEMENT_ARRAY_BUFFER, ret.ebo, u32, ret.indicies.items);
        return ret;
    }

    //pub fn shaded_cube(self: *Self, pos: Vec3f, extents: Vec3f, tr: Rect) !void {
    //    const p = pos;
    //    const e = extents;
    //    const white = charColorToFloat(itc(0xffffffff));
    //    const u = normalizeTexRect(tr, @as(i32, @intCast(self.texture.w)), @as(i32, @intCast(self.texture.h)));
    //    try self.vertices.appendSlice(&.{
    //        vertexTextured(p.x, p.y, p.z, u.x, u.y, white),
    //        vertexTextured(p.x, p.y, p.z + e.z, u.x, u.y, white),
    //    });
    //}
    pub fn cubeVec(self: *Self, pos: anytype, scale: anytype, tr: Rect) !void {
        const lcast = std.math.lossyCast;
        try self.cube(
            lcast(f32, pos.x),
            lcast(f32, pos.y),
            lcast(f32, pos.z),
            lcast(f32, scale.x),
            lcast(f32, scale.y),
            lcast(f32, scale.z),
            tr,
            null,
        );
    }

    fn cubeFaceNew(self: *Self, verts: [8]graph.za.Vec3, face: mcBlockAtlas.Direction, uv: [4]graph.za.Vec2, tint: [6]u32) !void {
        const ind: u32 = @intCast(self.vertices.items.len);
        try self.indicies.appendSlice(self.alloc, &[6]u32{ ind + 0, ind + 1, ind + 3, ind + 1, ind + 2, ind + 3 });

        const norms = [6]graph.za.Vec3{
            .new(0, 1, 0),
            .new(0, 0, -1),
            .new(1, 0, 0),
            .new(0, -1, 0),
            .new(0, 0, 1),
            .new(-1, 0, 0),
        };

        const vi = mcBlockAtlas.faceVerts(face);
        const ui = mcBlockAtlas.faceUv(face);

        const norm = norms[@backingInt(face)];

        try self.vertices.resize(self.alloc, ind + 4);

        for (vi, ui, self.vertices.items[ind..]) |vv, uu, *vert| {
            vert.* = .{
                .x = verts[vv].x(),
                .y = verts[vv].y(),
                .z = verts[vv].z(),
                .u = uv[uu].x(),
                .v = uv[uu].y(),

                .nx = norm.x(),
                .ny = norm.y(),
                .nz = norm.z(),

                .color = tint[@backingInt(face)],
                .ti = 0,
            };
        }
    }

    //face is 0-5
    //up down north south east west
    pub fn cubeFace(
        self: *Self,
        fx: f32,
        fy: f32,
        fz: f32,
        sx: f32,
        sy: f32,
        sz: f32,
        face: mcBlockAtlas.Direction,
        uv: [4]graph.za.Vec2,
        tint: [6]u32,
    ) !void {
        const cc = tint;
        const ti = 0;
        const cb = cubeVert;
        const ind: u32 = @intCast(self.vertices.items.len);
        try self.indicies.appendSlice(self.alloc, &[6]u32{ ind + 0, ind + 1, ind + 3, ind + 1, ind + 2, ind + 3 });
        const alloc = self.alloc;
        const new_verts = &self.vertices;
        // zig fmt: off
        switch (face) {
            .up => {
                try self.vertices.appendSlice(self.alloc, &.{
                    cb(fx     , fy + sy, fz     , uv[0].x(), uv[0].y(), 0, 1, 0, cc[3], 1, 0, 0, ti),
                    cb(fx     , fy + sy, fz + sz, uv[3].x(), uv[3].y(), 0, 1, 0, cc[3], 1, 0, 0, ti),
                    cb(fx + sx, fy + sy, fz + sz, uv[2].x(), uv[2].y(), 0, 1, 0, cc[3], 1, 0, 0, ti),
                    cb(fx + sx, fy + sy, fz     , uv[1].x(), uv[1].y(), 0, 1, 0, cc[3], 1, 0, 0, ti),
                });
            },
            .down => {
                try new_verts.appendSlice(alloc, &.{
                    cb(fx + sx, fy, fz     , uv[0].x(), uv[0].y(), 0, -1, 0, cc[2], 1, 0, 0, ti),
                    cb(fx + sx, fy, fz + sz, uv[1].x(), uv[1].y(), 0, -1, 0, cc[2], 1, 0, 0, ti),
                    cb(fx     , fy, fz + sz, uv[2].x(), uv[2].y(), 0, -1, 0, cc[2], 1, 0, 0, ti),
                    cb(fx     , fy, fz     , uv[3].x(), uv[3].y(), 0, -1, 0, cc[2], 1, 0, 0, ti),
                });
            },
            .east => {
                try new_verts.appendSlice(alloc, &.{
                    cb(fx + sx, fy + sy, fz + sz, uv[1].x(), uv[1].y(), 1, 0, 0, cc[5], 0, -1, 0, ti),
                    cb(fx + sx, fy     , fz + sz, uv[2].x(), uv[2].y(), 1, 0, 0, cc[5], 0, -1, 0, ti),
                    cb(fx + sx, fy     , fz     , uv[3].x(), uv[3].y(), 1, 0, 0, cc[5], 0, -1, 0, ti),
                    cb(fx + sx, fy + sy, fz     , uv[0].x(), uv[0].y(), 1, 0, 0, cc[5], 0, -1, 0, ti),
                });
            },
            .west => {
                try new_verts.appendSlice(alloc, &.{
                    cb(fx, fy + sy, fz     , uv[1].x(), uv[1].y(), -1, 0, 0, cc[4], 0, 1, 0, ti),
                    cb(fx, fy     , fz     , uv[2].x(), uv[2].y(), -1, 0, 0, cc[4], 0, 1, 0, ti),
                    cb(fx, fy     , fz + sz, uv[3].x(), uv[3].y(), -1, 0, 0, cc[4], 0, 1, 0, ti),
                    cb(fx, fy + sy, fz + sz, uv[0].x(), uv[0].y(), -1, 0, 0, cc[4], 0, 1, 0, ti),
                });
            },
            .north => {
                try new_verts.appendSlice(alloc, &.{
                    cb(fx + sx, fy + sy, fz, uv[1].x(), uv[1].y(), 0, 0, -1, cc[0], 1, 0, 0, ti), //0
                    cb(fx + sx, fy     , fz, uv[2].x(), uv[2].y(), 0, 0, -1, cc[0], 1, 0, 0, ti), //1
                    cb(fx     , fy     , fz, uv[3].x(), uv[3].y(), 0, 0, -1, cc[0], 1, 0, 0, ti), //2
                    cb(fx     , fy + sy, fz, uv[0].x(), uv[0].y(), 0, 0, -1, cc[0], 1, 0, 0, ti), //3
                });
            },
            .south => {
                try new_verts.appendSlice(alloc, &.{
                    cb(fx     , fy + sy, fz + sz, uv[1].x(), uv[1].y(), 0, 0, 1, cc[1], 1, 0, 0, ti), //3
                    cb(fx     , fy     , fz + sz, uv[2].x(), uv[2].y(), 0, 0, 1, cc[1], 1, 0, 0, ti), //2
                    cb(fx + sx, fy     , fz + sz, uv[3].x(), uv[3].y(), 0, 0, 1, cc[1], 1, 0, 0, ti), //1
                    cb(fx + sx, fy + sy, fz + sz, uv[0].x(), uv[0].y(), 0, 0, 1, cc[1], 1, 0, 0, ti), //0
                });
            },
        }
        // zig fmt: on
    }

    pub fn cube(self: *Self, px: f32, py: f32, pz: f32, sx: f32, sy: f32, sz: f32, tr: Rect, ti: u16) !void {
        try self.cubeExtra(px, py, pz, sx, sy, sz, tr, ti, @splat(0xffffffff));
    }

    pub fn cubeExtra(self: *Self, px: f32, py: f32, pz: f32, sx: f32, sy: f32, sz: f32, tr: Rect, ti: u16, colors: ?[6]u32) !void {
        const tx_w = self.texture.w;
        const tx_h = self.texture.h;
        const cc: [6]u32 = colors orelse @splat(0xffffffff);
        const un = GL.normalizeTexRect(tr, @as(i32, @intCast(tx_w)), @as(i32, @intCast(tx_h)));
        try self.indicies.appendSlice(self.alloc, &GL.genCubeIndicies(@as(u32, @intCast(self.vertices.items.len))));
        const nx = sx / tr.w * 512;
        const ny = sy / tr.h * 512;
        const nz = sz / tr.w * 512;

        const uxx = (un.x + un.w) * nx;
        const uyy = (un.y + un.h) * ny;
        const uzz = (un.x + un.w) * nz;
        // zig fmt: off
    try self.vertices.appendSlice(self.alloc, &.{
        // front
        cubeVert(px + sx, py + sy, pz, uxx, uyy, 0,0,-1, cc[0], 1,0,0,ti), //0
        cubeVert(px + sx, py     , pz, uxx, un.y       , 0,0,-1, cc[0], 1,0,0,ti), //1
        cubeVert(px     , py     , pz, un.x       , un.y       , 0,0,-1, cc[0], 1,0,0,ti), //2
        cubeVert(px     , py + sy, pz, un.x       , uyy, 0,0,-1, cc[0], 1,0,0,ti), //3

        // back
        cubeVert(px     , py + sy, pz + sz, un.x       , (un.y + un.h) * ny, 0,0,1, cc[1], 1,0,0,ti), //3
        cubeVert(px     , py     , pz + sz, un.x       , un.y       , 0,0,1, cc[1], 1,0,0,ti), //2
        cubeVert(px + sx, py     , pz + sz, (un.x + un.w) * nx, un.y       , 0,0,1, cc[1], 1,0,0,ti), //1
        cubeVert(px + sx, py + sy, pz + sz, (un.x + un.w) * nx, (un.y + un.h) * ny, 0,0,1, cc[1], 1,0,0,ti), //0


        cubeVert(px + sx, py, pz,      uxx,un.x, 0,-1,0,      cc[2], 1,0,0,ti),
        cubeVert(px + sx, py, pz + sz, uxx,uzz,        0,-1,0,      cc[2], 1,0,0,ti),
        cubeVert(px     , py, pz + sz, un.x,uzz,             0,-1,0,      cc[2], 1,0,0,ti),
        cubeVert(px     , py, pz     , un.x,un.y + un.h,      0,-1,0,      cc[2], 1,0,0,ti),

        cubeVert(px     , py + sy, pz     , un.x,un.y ,        0,1,0,   cc[3], 1,0,0,ti),
        cubeVert(px     , py + sy, pz + sz, un.x,(un.y + un.w) * nz,               0,1,0,   cc[3], 1,0,0,ti),
        cubeVert(px + sx, py + sy, pz + sz, (un.x + un.w) * nx,(un.y + un.w) * nz,        0,1,0,   cc[3], 1,0,0,ti),
        cubeVert(px + sx, py + sy, pz, (un.x + un.w) * nx,   un.y  ,  0,1,0,   cc[3], 1,0,0,ti),

        cubeVert(px, py + sy, pz, un.x + un.w,un.y + un.h,   -1,0,0,   cc[4], 0,1,0,ti),
        cubeVert(px, py , pz, un.x + un.w,un.y,              -1,0,0,   cc[4], 0,1,0,ti),
        cubeVert(px, py , pz + sz, un.x,un.y,                -1,0,0,   cc[4], 0,1,0,ti),
        cubeVert(px, py + sy , pz + sz, un.x,un.y + un.h,    -1,0,0,   cc[4], 0,1,0,ti),

        cubeVert(px + sx, py + sy , pz + sz , un.x       ,  un.y + un.h,     1,0,0, cc[5], 0,-1,0,ti),
        cubeVert(px + sx, py      , pz + sz , un.x       ,  un.y,            1,0,0, cc[5], 0,-1,0,ti),
        cubeVert(px + sx, py      , pz      , un.x + un.w,  un.y,            1,0,0, cc[5], 0,-1,0,ti),
        cubeVert(px + sx, py + sy , pz      , un.x + un.w,  un.y + un.h,     1,0,0, cc[5], 0,-1,0,ti),


    });
    // zig fmt: on

    }

    pub fn clear(self: *Self) void {
        self.vertices.clearRetainingCapacity();
        self.indicies.clearRetainingCapacity();
    }

    pub fn deinit(self: *Self) void {
        self.vertices.deinit(self.alloc);
        self.indicies.deinit(self.alloc);
    }
};
