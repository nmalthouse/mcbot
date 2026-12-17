const std = @import("std");
const graph = @import("graph");
const StringStorage = graph.StringStorage;
const dreg = @import("data_reg.zig");
const Vec3 = graph.za.Vec3;
const ATLAS_SIZE = 1024 / 16;

pub const Direction = enum {
    up, // +y
    north, // -z
    east, //+x

    down, //-y
    south, //+z
    west, //-x
};

const BlockModelJson = struct {
    const Face = struct {
        uv: ?[4]f32 = null,
        texture: []const u8,
        cullface: ?Direction = null,
        rotation: u32 = 0,
        tintindex: i8 = -1,

        fn calcUvs(f: Face) [4]graph.za.Vec2 {
            if (f.uv) |uv| {
                var uu = [4]graph.za.Vec2{
                    .new(uv[0], uv[1]),
                    .new(uv[2], uv[1]),
                    .new(uv[2], uv[3]),
                    .new(uv[0], uv[3]),
                };
                std.mem.rotate(graph.za.Vec2, &uu, 4 - @divFloor(f.rotation, 90));
                return uu;
            } else {
                return .{
                    .new(0, 0),
                    .new(16, 0),
                    .new(16, 16),
                    .new(0, 16),
                };
            }
        }
    };
    const Element = struct {
        const Faces = struct { //the order of this must match Direction
            up: ?Face = null,
            north: ?Face = null,
            east: ?Face = null,

            down: ?Face = null,
            south: ?Face = null,
            west: ?Face = null,
        };
        from: [3]f32,
        to: [3]f32,
        faces: Faces,

        rotation: ?struct {
            origin: [3]f32,
            axis: enum { x, y, z },
            angle: f32,
            rescale: bool = false,
        } = null,
    };
    parent: []const u8 = "",
    elements: []const Element = &.{},
    textures: std.json.Value = .{ .object = .empty },
    ambientocclusion: bool = true,

    pub fn resolveTexture(self: *const BlockModelJson, texture: []const u8) ?[]const u8 {
        var tex_name = texture;

        var i: usize = 0;
        while (std.mem.startsWith(u8, tex_name, "#")) : (i += 1) {
            if (i > 10) return null; // sanity
            if (self.textures.object.get(tex_name[1..])) |ref| {
                tex_name = ref.string;
            } else {
                return null;
            }
        }
        return tex_name;
    }
};

const BakedTextureInfo = struct {
    const empty: BakedTextureInfo = .{ .pos = &.{}, .faces = &.{} };
    pos: []const graph.za.Vec2, // list of materials

    faces: []const u8, // indicies into pos

    pub fn deinit(self: *@This(), alloc: std.mem.Allocator) void {
        alloc.free(self.pos);
        alloc.free(self.faces);
    }
};

const BlockModelBaked = struct {
    const norms = [6]graph.za.Vec3{
        .new(0, 1, 0),
        .new(0, 0, -1),
        .new(1, 0, 0),
        .new(0, -1, 0),
        .new(0, 0, 1),
        .new(-1, 0, 0),
    };
    const CubeBaked = struct {
        const FaceBaked = struct {
            uvs: [4]graph.za.Vec2,
            verts: [4]graph.za.Vec3,
            tint: bool = false,
        };

        faces: [6]FaceBaked,
        has: [6]bool,
    };

    ambientocclusion: bool = true,
    cubes: []CubeBaked,

    fn normIndex(norm: Vec3) u8 {
        for (&norms, 0..) |n, i| {
            if (n.distance(norm) < 0.1)
                return @intCast(i);
        }
        return 0;
    }

    pub fn rotate(baked: *const @This(), rot: u8) void {
        if (rot == 0) return;
        const xf: f32 = @as(f32, @floatFromInt(rot >> 4 & 0b11)) * 90;
        const yf: f32 = @as(f32, @floatFromInt(rot >> 2 & 0b11)) * 90;
        const zf: f32 = @as(f32, @floatFromInt(rot & 0b11)) * 90;

        const xr = graph.za.Mat4.fromRotation(360 - xf, .new(1, 0, 0));
        const yr = graph.za.Mat4.fromRotation(360 - yf, .new(0, 1, 0));
        const zr = graph.za.Mat4.fromRotation(360 - zf, .new(0, 0, 1));

        const mat = zr.mul(yr.mul(xr));
        for (baked.cubes) |*cube| {
            var faces_reorder = cube.faces;
            var has_reorder: [6]bool = @splat(false);
            for (&cube.faces, cube.has, &norms) |*f, has, norm| {
                if (!has) continue;
                for (&f.verts) |*v| {
                    v.* = mat.mulByVec3(v.sub(.set(0.5))).add(.set(0.5));
                }
                const new_norm = mat.mulByVec3(norm);
                const new_index = normIndex(new_norm);
                faces_reorder[new_index] = f.*;
                has_reorder[new_index] = true;
            }

            cube.faces = faces_reorder;
            cube.has = has_reorder;
        }
    }

    pub fn draw(baked: *const @This(), occlusion: [6]u16, mc_atlas: *const McAtlasBlock, cubes: anytype, world_pos: Vec3, texinfo: BakedTextureInfo) !void {
        const ambient_default: [6]u32 = @splat(0xffff_ffff);
        const biome_tint: [6]u32 = @splat(0x64b01bff);
        const tw: f32 = @floatFromInt(mc_atlas.texture.w);
        const th: f32 = @floatFromInt(mc_atlas.texture.h);
        var total_face_i: usize = 0;
        for (baked.cubes) |cube| {
            for (cube.has, cube.faces, occlusion, 0..) |has, face, vis, fii| {
                if (!has) continue;
                defer total_face_i += 1;
                const dir: Direction = @fromBackingInt(@intCast(fii));

                if (mc_atlas.isOccluding(vis, dir)) continue;

                //if (vis != 0) continue;

                const tp = texinfo.pos[texinfo.faces[total_face_i]];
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

                const col: u32 = if (face.tint) biome_tint[fii] else if (baked.ambientocclusion) ambient_default[fii] else 0xffff_ffff;

                const ind: u32 = @intCast(cubes.vertices.items.len);
                try cubes.indicies.appendSlice(cubes.alloc, &[6]u32{ ind + 0, ind + 1, ind + 3, ind + 1, ind + 2, ind + 3 });

                const norm = norms[fii];

                try cubes.vertices.resize(cubes.alloc, ind + 4);

                for (face.verts, uv_pre, cubes.vertices.items[ind..]) |vv, uu, *vert| {
                    const p = world_pos.add(vv);
                    vert.* = .{
                        .x = p.x(),
                        .y = p.y(),
                        .z = p.z(),
                        .u = uu.x(),
                        .v = uu.y(),

                        .nx = norm.x(),
                        .ny = norm.y(),
                        .nz = norm.z(),

                        .color = col,
                    };
                }
            }
        }
    }
};

const BlockModel = struct {
    const BlockCube = struct {
        const Face = struct {
            const blank_face = Face{ .atlas_index = std.math.maxInt(u16), .cull_face = null, .uvs = .{
                .new(0, 0),
                .new(16, 0),
                .new(16, 16),
                .new(0, 16),
            } };
            //max int indicates this face is null
            atlas_index: u16,
            uvs: [4]graph.za.Vec2,

            cull_face: ?Direction,
            tint: bool = false,
        };
        pos: Vec3,
        ext: Vec3,

        //up down north south east west
        faces: [6]Face,

        pub fn facesRotatedIndex(self: *const BlockCube, bs: McAtlasBlock.BlockStateModel) [6]usize {
            _ = self;
            _ = bs;

            return .{ 0, 1, 2, 3, 4, 5 };
        }
    };

    ambientocclusion: bool = true,
    cubes: []const BlockCube,

    occludes: [6]bool,

    pub fn deinit(self: *BlockModel, alloc: std.mem.Allocator) void {
        alloc.free(self.cubes);
    }

    pub fn initFromJson(alloc: std.mem.Allocator, jm: BlockModelJson, png_map: anytype, debug_name: []const u8) !@This() {
        const cubes_ = try alloc.alloc(BlockCube, jm.elements.len);
        var occludes: [6]bool = @splat(false);

        for (jm.elements, cubes_) |elm, *cube| {
            const from = (Vec3{ .data = elm.from });
            const to = (Vec3{ .data = elm.to });
            cube.* = .{
                .pos = from,
                .ext = to.sub(from),
                .faces = @splat(.blank_face),
            };
            inline for (@typeInfo(BlockModelJson.Element.Faces).@"struct".field_names, 0..) |face_name, i| {
                if (@field(elm.faces, face_name)) |f| {
                    const tex_name = jm.resolveTexture(f.texture);
                    if (tex_name) |tex| {
                        const strip = stripMcBlockPrefix(tex);
                        if (png_map.get(strip)) |atlas_index| {
                            cube.faces[i] = .{
                                .atlas_index = atlas_index,
                                .cull_face = f.cullface,
                                .tint = f.tintindex != -1,
                                .uvs = f.calcUvs(),
                            };
                            if (cube.pos.eql(.new(0, 0, 0)) and cube.ext.eql(.new(16, 16, 16))) { //small hack, only do full blocks for now

                                occludes[i] = true;
                            }
                        }
                    } else {
                        _ = debug_name;
                        //std.debug.print("couldn't resolve texture {s}\n", .{debug_name});
                    }
                }
            }
            cube.pos = cube.pos.scale(1.0 / 16.0);
            cube.ext = cube.ext.scale(1.0 / 16.0);
        }

        return .{
            .occludes = occludes,
            .ambientocclusion = jm.ambientocclusion,
            .cubes = cubes_,
        };
    }

    pub fn bake(self: *const BlockModel, alloc: std.mem.Allocator, rot: u8) !struct { BlockModelBaked, BakedTextureInfo } {
        var ret = BlockModelBaked{
            .ambientocclusion = self.ambientocclusion,
            .cubes = try alloc.alloc(BlockModelBaked.CubeBaked, self.cubes.len),
        };
        var pos: std.ArrayList(graph.za.Vec2) = .empty;
        var faces: std.ArrayList(u8) = .empty;

        for (self.cubes, ret.cubes) |pre, *bak| {
            const cubevert = cubeVerts(pre.pos, pre.ext);
            for (pre.faces, &bak.faces, &bak.has, 0..) |pf, *bf, *has, f_i| {
                if (pf.atlas_index == std.math.maxInt(u16)) {
                    has.* = false;
                    continue;
                }
                const tpp = getTextureFromIdx(ATLAS_SIZE, 16, pf.atlas_index).pos();
                const tp = graph.za.Vec2.new(tpp.x, tpp.y);
                const pos_i = blk: {
                    for (pos.items, 0..) |pp, i| {
                        if (pp.eql(tp)) {
                            break :blk i;
                        }
                    }

                    try pos.append(alloc, tp);
                    break :blk pos.items.len - 1;
                };
                try faces.append(alloc, @intCast(pos_i));

                const vi = faceVerts(@fromBackingInt(@intCast(f_i)));
                const ui = faceUv(@fromBackingInt(@intCast(f_i)));
                has.* = true;
                bf.* = .{
                    .tint = pf.tint,
                    .verts = .{
                        cubevert[vi[0]],
                        cubevert[vi[1]],
                        cubevert[vi[2]],
                        cubevert[vi[3]],
                    },
                    .uvs = .{
                        pf.uvs[ui[0]],
                        pf.uvs[ui[1]],
                        pf.uvs[ui[2]],
                        pf.uvs[ui[3]],
                    },
                };
            }
        }

        ret.rotate(rot);
        return .{ ret, .{
            .pos = try pos.toOwnedSlice(alloc),
            .faces = try faces.toOwnedSlice(alloc),
        } };
    }
};

pub const McAtlas = struct {
    const left_out_sentinal = std.math.maxInt(u16);
    texture: graph.Texture,
    protocol_id_to_atlas_map: []const u16,
    entry_w: usize,
    entry_span: usize,

    pub fn getTextureRec(self: *const @This(), protocol_id: u32) graph.Rect {
        const atlas_id_o = self.protocol_id_to_atlas_map[protocol_id];
        const atlas_id = if (atlas_id_o == left_out_sentinal) 0 else atlas_id_o;

        return graph.Rec(
            @as(f32, @floatFromInt((atlas_id % self.entry_span) * self.entry_w)),
            @as(f32, @floatFromInt((atlas_id / self.entry_span) * self.entry_w)),
            @as(f32, @floatFromInt(self.entry_w)),
            @as(f32, @floatFromInt(self.entry_w)),
        );
    }

    pub fn getTextureRecO(self: *const @This(), protocol_id: u32) ?graph.Rect {
        const atlas_id_o = self.protocol_id_to_atlas_map[protocol_id];
        if (atlas_id_o == left_out_sentinal) return null;
        return self.getTextureRec(protocol_id);
    }

    pub fn deinit(self: *const McAtlas, alloc: std.mem.Allocator) void {
        alloc.free(self.protocol_id_to_atlas_map);
    }
};

/// Builds a texture atlas given a directory of pngs and any array of structs with the fields {name:[]const u8, id:usize}.
/// Matches "name" with "name".png
/// The atlas returned can be indexed with the id field
pub fn buildAtlasGeneric(
    alloc: std.mem.Allocator,
    io: std.Io,
    dir: std.Io.Dir,
    texture_pack_filename: []const u8,
    /// any struct with name, id
    name_id_slice: anytype,
    res_path: []const u8, //Path to folder containing all the pngs we will atlas. Relative to the pack folder we pass in
    debug_img_path: []const u8, //Relative to cwd
) !McAtlas {
    const blocks = name_id_slice;
    var pack_dir = try dir.openDir(io, texture_pack_filename, .{});
    defer pack_dir.close(io);
    var itdir = try pack_dir.openDir(io, res_path, .{ .iterate = true });
    defer itdir.close(io);

    // list of png files
    var pngs = std.ArrayList([]const u8).empty;
    defer {
        for (pngs.items) |png| {
            alloc.free(png);
        }
        pngs.deinit(alloc);
    }

    var it = itdir.iterate();
    var item = try it.next(io);
    while (item != null) : (item = try it.next(io)) {
        if (item.?.kind == .file) {
            const slice = try alloc.dupe(u8, item.?.name);
            try pngs.append(alloc, slice);
        }
    }

    const entry_w = 16;
    const width = @as(u32, @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(pngs.items.len))))));
    var atlas_bitmap = try graph.Bitmap.initBlank(alloc, width * entry_w, width * entry_w, .rgba_8, 0x0);
    defer atlas_bitmap.deinit();

    var proto_map = std.ArrayList(u16).empty;
    try proto_map.appendNTimes(alloc, McAtlas.left_out_sentinal, blocks.len);

    const Match = struct {
        pub fn ln(ctx: u8, a: @This(), b: @This()) bool {
            _ = ctx;
            return a.len < b.len;
        }
        index: usize,
        len: usize,
    };
    var matches = std.ArrayList(Match).empty;
    defer matches.deinit(alloc);

    var left_out_count: usize = 0;
    var atlas_index: usize = 0;
    for (blocks) |block| {
        try matches.resize(alloc, 0);
        for (pngs.items, 0..) |png_file, pi| {
            const idiff = std.mem.indexOfDiff(u8, png_file, block.name);
            if (idiff == block.name.len)
                try matches.append(alloc, .{ .index = pi, .len = png_file.len });
        }

        std.sort.insertion(Match, matches.items, @as(u8, 0), Match.ln);
        if (matches.items.len > 0) {
            const png_filename = pngs.items[matches.items[0].index];
            const pngbuf = try itdir.readFileAlloc(io, png_filename, alloc, .unlimited);
            defer alloc.free(pngbuf);
            var bmp = try graph.Bitmap.initFromPngBuffer(alloc, pngbuf);
            defer bmp.deinit();
            if (bmp.w != entry_w or bmp.h != entry_w) {
                std.debug.print("invalid size, omitting {s} {d}x{d}\n", .{ png_filename, bmp.w, bmp.h });
                continue;
            }
            atlas_bitmap.copySubRect(
                @as(u32, @intCast((atlas_index % width) * entry_w)),
                @as(u32, @intCast((atlas_index / width) * entry_w)),
                &bmp,
                0,
                0,
                entry_w,
                entry_w,
                //bmp.w * bmp.format.toChannelCount(),
            ) catch {
                continue;
            };
            proto_map.items[block.id] = @as(u16, @intCast(atlas_index));

            atlas_index += 1;
        } else {
            left_out_count += 1;
        }
    }
    try atlas_bitmap.writeToPngFile(io, std.Io.Dir.cwd(), debug_img_path);
    return McAtlas{
        .texture = graph.Texture.initFromBitmap(atlas_bitmap, .{ .mag_filter = graph.gl.NEAREST }),
        .protocol_id_to_atlas_map = try proto_map.toOwnedSlice(alloc),
        .entry_w = entry_w,
        .entry_span = width,
    };
}

pub fn getTextureFromIdx(span: u32, w: u32, atlas_index: u16) graph.Rect {
    const atlas_id = if (atlas_index == std.math.maxInt(u16)) 0 else atlas_index;

    return graph.Rec(
        @as(f32, @floatFromInt((atlas_id % span) * w)),
        @as(f32, @floatFromInt((atlas_id / span) * w)),
        @as(f32, @floatFromInt(w)),
        @as(f32, @floatFromInt(w)),
    );
}

pub const McAtlasBlock = struct {
    const BlockStateModel = struct {
        model_index: u16,

        uvlock: bool = false,
        rot: u8,

        baked_index: u16,
        texinfo: BakedTextureInfo = .empty,
    };
    const left_out_sentinal = std.math.maxInt(u16);

    texture: graph.Texture,
    block_id_to_model: []const u16,
    models: std.array_hash_map.String(BlockModel),
    baked: std.ArrayList(BlockModelBaked),
    entry_w: usize,
    entry_span: usize,
    stateid_lut: std.ArrayList(BlockStateModel),

    pub fn getTextureFromIdx(self: *const @This(), atlas_index: u16) graph.Rect {
        const atlas_id = if (atlas_index == left_out_sentinal) 0 else atlas_index;

        return graph.Rec(
            @as(f32, @floatFromInt((atlas_id % self.entry_span) * self.entry_w)),
            @as(f32, @floatFromInt((atlas_id / self.entry_span) * self.entry_w)),
            @as(f32, @floatFromInt(self.entry_w)),
            @as(f32, @floatFromInt(self.entry_w)),
        );
    }

    /// direction is your faces direction
    pub fn isOccluding(self: *const @This(), stateid: u32, direction: Direction) bool {
        if (self.getModelFromState(stateid)) |mod| {
            const other = ((@as(u8, @backingInt(direction)) + 3) % 6);

            return mod[0].occludes[other];
        }

        return false;
    }

    pub fn getModelFromState(self: *const @This(), stateid: u32) ?struct { BlockModel, BlockStateModel } {
        const mod = self.stateid_lut.items[stateid];
        if (mod.model_index == left_out_sentinal) return null;
        return .{ self.models.values()[mod.model_index], mod };
    }

    pub fn getModel(self: *const @This(), block_id: u16) ?BlockModel {
        const mod = self.block_id_to_model[block_id];
        if (mod == left_out_sentinal) return null;
        return self.models.values()[mod.model_index];
    }

    pub fn getTextureRecO(self: *const @This(), proto: u16) ?graph.Rect {
        const mod = self.block_id_to_model[proto];
        if (mod == left_out_sentinal) return null;
        const model = self.models.values()[mod];

        for (model.cubes) |cube| {
            for (cube.faces) |face| {
                if (face.atlas_index != left_out_sentinal) {
                    return self.getTextureFromIdx(face.atlas_index);
                }
            }
        }

        return null;
    }

    pub fn getTextureRec(self: *const @This(), protocol_id: u16) graph.Rect {
        return self.getTextureRecO(protocol_id) orelse self.getTextureFromIdx(0);
    }

    pub fn deinit(self: *@This(), alloc: std.mem.Allocator) void {
        alloc.free(self.block_id_to_model);
        for (self.models.values()) |*mod|
            mod.deinit(alloc);
        for (self.baked.items) |bake| {
            alloc.free(bake.cubes);
        }
        self.baked.deinit(alloc);
        self.models.deinit(alloc);
        self.stateid_lut.deinit(alloc);
    }
};

pub fn buildAtlasBlocks(
    alloc: std.mem.Allocator,
    io: std.Io,
    client_dir: std.Io.Dir,
    blocks: anytype,
    state_list_common: anytype,
    state_lut: anytype,
    strings: *StringStorage,
    debug_img_path: []const u8, //Relative to cwd
) !McAtlasBlock {
    //const ModelIndex = u16;

    var garbage_arena = std.heap.ArenaAllocator.init(alloc);
    defer garbage_arena.deinit();
    //TODO this is slightly wrong
    //it should load blockstates/$blockname and use that to determine which model to load

    // we want
    // list of models
    // list of textures
    //
    // list mapping block state id to:
    //      index of a model

    const entry_w = 16;
    //TODO this is shit
    var atlas_bitmap = try graph.Bitmap.initBlank(alloc, ATLAS_SIZE * entry_w, ATLAS_SIZE * entry_w, .rgba_8, 0x0);
    defer atlas_bitmap.deinit();
    var atlas_index: usize = 0;
    var proto_map = std.ArrayList(u16).empty;
    try proto_map.appendNTimes(alloc, McAtlas.left_out_sentinal, blocks.len);

    // keys are in garbage_arena
    var png_to_atlas_index = std.StringHashMap(u16).init(alloc);
    defer png_to_atlas_index.deinit();

    {
        const block_png_dir = try client_dir.openDir(io, "assets/minecraft/textures/block", .{ .iterate = true });
        defer block_png_dir.close(io);

        var it = block_png_dir.iterate();
        while (try it.next(io)) |entry| {
            const png_filename = entry.name;
            const no_ext = std.mem.cutSuffix(u8, png_filename, ".png") orelse continue;
            const pngbuf = try block_png_dir.readFileAlloc(io, png_filename, alloc, .unlimited);
            defer alloc.free(pngbuf);
            var bmp = try graph.Bitmap.initFromPngBuffer(alloc, pngbuf);
            defer bmp.deinit();
            if (bmp.w != entry_w or bmp.h != entry_w) {
                std.debug.print("invalid size, omitting {s} {d}x{d}\n", .{ png_filename, bmp.w, bmp.h });
                continue;
            }
            atlas_bitmap.copySubRect(
                @as(u32, @intCast((atlas_index % ATLAS_SIZE) * entry_w)),
                @as(u32, @intCast((atlas_index / ATLAS_SIZE) * entry_w)),
                &bmp,
                0,
                0,
                entry_w,
                entry_w,
                //bmp.w * bmp.format.toChannelCount(),
            ) catch {
                continue;
            };

            try png_to_atlas_index.put(try garbage_arena.allocator().dupe(u8, no_ext), @intCast(atlas_index));

            atlas_index += 1;
        }
    }

    // keys are in stringstorage
    var models = std.array_hash_map.String(BlockModel).empty;

    {
        const block_model_dir = try client_dir.openDir(io, "assets/minecraft/models/block", .{ .iterate = true });
        defer block_model_dir.close(io);
        var model_resolve = FuckingModelJsonResolver{
            .garbage_alloc = garbage_arena.allocator(),
            .alloc = alloc,
            .json_models = .init(alloc),
            .dir = block_model_dir,
            .io = io,
        };
        defer model_resolve.deinit();

        const debug_out = undefined;
        //const debug_out = try std.Io.Dir.cwd().openDir(io, "/tmp/dump", .{});
        //defer debug_out.close(io);

        var it = block_model_dir.iterate();
        while (try it.next(io)) |entry| {
            const strip = std.mem.cutSuffix(u8, entry.name, ".json") orelse continue;
            const jm = try model_resolve.resolveModel(entry.name);

            if (false) {
                const out = try debug_out.createFile(io, entry.name, .{});
                defer out.close(io);

                var out_buf: [1024]u8 = undefined;
                var out_wr = out.writer(io, &out_buf);

                var jstr = std.json.Stringify{
                    .writer = &out_wr.interface,
                    .options = .{
                        .whitespace = .indent_2,
                    },
                };

                try jstr.write(jm);

                try out_wr.flush();
            }

            const newmodel = try BlockModel.initFromJson(alloc, jm, &png_to_atlas_index, strip);

            try models.put(alloc, strings.store(strip), newmodel);

            // if the json doesn't exist load it and all of its parents
            // then overide any fields

        }
    }

    const ModelIndex = u16;
    var stateid_lut: std.ArrayList(McAtlasBlock.BlockStateModel) = .empty;
    try stateid_lut.appendNTimes(alloc, .{
        .baked_index = std.math.maxInt(ModelIndex),
        .model_index = std.math.maxInt(ModelIndex),
        .rot = 0,
    }, state_lut.len);
    const BlockStateVariantJson = struct {
        model: []const u8,
        uvlock: bool = false,
        y: f32 = 0,
        x: f32 = 0,
        z: f32 = 0,
    };

    var baked: std.ArrayList(BlockModelBaked) = .empty;
    {
        const block_states_dir = try client_dir.openDir(io, "assets/minecraft/blockstates", .{ .iterate = true });
        defer block_states_dir.close(io);
        var temp_ids = std.ArrayList(dreg.StateId).empty;
        defer temp_ids.deinit(alloc);

        for (blocks) |block| {
            errdefer std.debug.print("block failed {s}\n", .{block.name});
            if (models.getIndex(block.name)) |mod| {
                proto_map.items[block.id] = @intCast(mod);
            }

            var aw = std.ArrayList(u8).empty;
            try aw.print(garbage_arena.allocator(), "{s}.json", .{block.name});

            const jslice = try block_states_dir.readFileAlloc(io, aw.items, alloc, .unlimited);
            defer alloc.free(jslice);

            const jb = std.json.parseFromSlice(struct {
                variants: std.json.Value,
            }, alloc, jslice, .{}) catch continue;
            defer jb.deinit();
            if (jb.value.variants != .object) return error.invalidJson;
            const state_preds = jb.value.variants.object.keys();
            const variants = jb.value.variants.object.values();
            pred_loop: for (state_preds, variants) |pred, variant| {
                var mod_id: McAtlasBlock.BlockStateModel = blk: switch (variant) {
                    else => return error.invalidJson,
                    .object => {
                        const v = try std.json.parseFromValue(BlockStateVariantJson, alloc, variant, .{ .ignore_unknown_fields = true });
                        defer v.deinit();

                        const strip = stripMcBlockPrefix(v.value.model);
                        if (models.getIndex(strip)) |mod| {
                            break :blk .{
                                .uvlock = v.value.uvlock,
                                .model_index = @intCast(mod),
                                .rot = encodeRotation(.new(v.value.x, v.value.y, v.value.z)),
                                .baked_index = undefined,
                            };
                        }
                        continue :pred_loop;
                    },
                    .array => |a| {
                        for (a.items) |item| {
                            const v = try std.json.parseFromValue(BlockStateVariantJson, alloc, item, .{ .ignore_unknown_fields = true });
                            defer v.deinit();

                            const strip = stripMcBlockPrefix(v.value.model);
                            if (models.getIndex(strip)) |mod| {
                                break :blk .{
                                    .uvlock = v.value.uvlock,
                                    .model_index = @intCast(mod),
                                    .rot = encodeRotation(.new(v.value.x, v.value.y, v.value.z)),
                                    .baked_index = undefined,
                                };
                            }
                        }
                        continue :pred_loop;
                    },
                };

                mod_id.baked_index = std.math.maxInt(u16);
                if (mod_id.model_index != std.math.maxInt(u16)) {
                    const mod = models.values()[mod_id.model_index];

                    mod_id.baked_index = @intCast(baked.items.len);

                    const bake, const texinfo = try mod.bake(alloc, mod_id.rot);
                    try baked.append(alloc, bake);
                    mod_id.texinfo = texinfo;
                }

                const stateids = try block.getStateIdFromJsonString(state_list_common, pred, &temp_ids, alloc);
                for (stateids) |sid| {
                    stateid_lut.items[sid] = mod_id;
                }
            }
        }
    }

    try atlas_bitmap.writeToPngFile(io, std.Io.Dir.cwd(), debug_img_path);
    return .{
        .stateid_lut = stateid_lut,
        .texture = graph.Texture.initFromBitmap(atlas_bitmap, .{ .mag_filter = graph.gl.NEAREST }),
        .block_id_to_model = try proto_map.toOwnedSlice(alloc),
        .models = models,
        .baked = baked,
        .entry_w = entry_w,
        .entry_span = ATLAS_SIZE,
    };
}

const FuckingModelJsonResolver = struct {
    garbage_alloc: std.mem.Allocator,
    alloc: std.mem.Allocator,

    json_models: std.StringHashMap(BlockModelJson),

    dir: std.Io.Dir,
    io: std.Io,

    pub fn deinit(self: *@This()) void {
        self.json_models.deinit();
    }

    pub fn resolveModel(self: *@This(), file_name: []const u8) !BlockModelJson {
        const model_name = std.mem.cutSuffix(u8, file_name, ".json") orelse return error.expectedJsonFile;
        errdefer std.debug.print("MODEL NAME {s}\n", .{file_name});

        if (self.json_models.get(model_name)) |mod| {
            return mod;
        }

        //Otherwise, load this one, if it has a parent, resolve that recursively

        const model_json_slice = try self.dir.readFileAlloc(self.io, file_name, self.alloc, .unlimited);
        defer self.alloc.free(model_json_slice);

        const jm = try std.json.parseFromSliceLeaky(BlockModelJson, self.garbage_alloc, model_json_slice, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        });
        if (jm.textures != .object) return error.invalidJson;

        var new_model = jm;

        //Resolve its parent

        //merge in the textures list

        //replace the elements list
        const no_mc = std.mem.cutPrefix(u8, jm.parent, "minecraft:") orelse jm.parent;
        const stripped = std.mem.cutPrefix(u8, no_mc, "block/") orelse no_mc;
        if (stripped.len > 0) {
            var wr = std.ArrayList(u8).empty;
            try wr.print(self.garbage_alloc, "{s}.json", .{stripped});
            new_model = try self.resolveModel(wr.items);
            if (jm.elements.len > 0) { //replace the elements
                new_model.elements = jm.elements;
            }

            //don't clobber the old map
            new_model.textures.object = try new_model.textures.object.clone(self.garbage_alloc);

            for (jm.textures.object.keys(), jm.textures.object.values()) |k, v| {
                try new_model.textures.object.put(self.garbage_alloc, k, v);
            }
        }

        const name_alloced = try self.garbage_alloc.dupe(u8, model_name);

        try self.json_models.put(name_alloced, new_model);
        return new_model;
    }
};

fn stripMcBlockPrefix(name: []const u8) []const u8 {
    const no_mc = std.mem.cutPrefix(u8, name, "minecraft:") orelse name;
    return std.mem.cutPrefix(u8, no_mc, "block/") orelse no_mc;
}

pub fn encodeRotation(vec: graph.za.Vec3) u8 {
    const xi: u8 = @intFromFloat(@abs(@round(vec.x() / 90.0)));
    const yi: u8 = @intFromFloat(@abs(@round(vec.y() / 90.0)));
    const zi: u8 = @intFromFloat(@abs(@round(vec.z() / 90.0)));
    return (xi << 4) | (yi << 2) | (zi);
}

pub const rotation_lut = genRotationTable();

fn defaultUvs(dir: Direction, pos: Vec3, ext: Vec3) [4]f32 {
    _ = pos;
    _ = ext;

    return switch (dir) {
        else => .{ 0, 0, 16, 16 },
    };
}

pub fn faceVerts(dir: Direction) [4]u8 {
    return switch (dir) {
        .down => .{ 2, 3, 0, 1 },
        .up => .{ 5, 4, 7, 6 },
        .north => .{ 4, 5, 1, 0 },
        .south => .{ 6, 7, 3, 2 },
        .west => .{ 7, 4, 0, 3 },
        .east => .{ 5, 6, 2, 1 },
    };
}

pub fn faceUv(dir: Direction) [4]u8 {
    return switch (dir) {
        //.up => .{ 3, 2, 1, 0 },
        else => .{ 1, 0, 3, 2 },
    };
}

pub fn cubeVerts(pos: Vec3, ext: Vec3) [8]Vec3 {
    const ex, const ey, const ez = ext.data;
    return .{
        pos.add(.new(0, 0, 0)),
        pos.add(.new(ex, 0, 0)),
        pos.add(.new(ex, 0, ez)),
        pos.add(.new(0, 0, ez)),

        pos.add(.new(0, ey, 0)),
        pos.add(.new(ex, ey, 0)),
        pos.add(.new(ex, ey, ez)),
        pos.add(.new(0, ey, ez)),
    };
}

fn genRotationTable() [64][8]u8 {
    @setEvalBranchQuota(25_000);
    const Vert = struct {
        pos: graph.za.Vec3,
        id: u8,
    };

    const verts = [8]Vert{
        .{ .id = 0, .pos = .new(0, 0, 0) },
        .{ .id = 1, .pos = .new(1, 0, 0) },
        .{ .id = 2, .pos = .new(1, 0, 1) },
        .{ .id = 3, .pos = .new(0, 0, 1) },

        .{ .id = 4, .pos = .new(0, 1, 0) },
        .{ .id = 5, .pos = .new(1, 1, 0) },
        .{ .id = 6, .pos = .new(1, 1, 1) },
        .{ .id = 7, .pos = .new(0, 1, 1) },
    };

    const angles = [4]f32{ 0, 90, 180, 270 };

    var table: [64][8]u8 = undefined;

    for (angles) |x| {
        for (angles) |y| {
            for (angles) |z| {
                const xr = graph.za.Mat4.fromRotation(x, .new(1, 0, 0));
                const yr = graph.za.Mat4.fromRotation(y, .new(0, 1, 0));
                const zr = graph.za.Mat4.fromRotation(z, .new(0, 0, 1));

                const mat = zr.mul(yr.mul(xr));
                var rot_verts = verts;
                var row: [8]u8 = undefined;
                for (&rot_verts, &row) |*v, *id| {
                    v.pos = mat.mulByVec3(v.pos.sub(.set(0.5))).add(.set(0.5));
                    id.* = vertToId(v.pos);
                }
                const angle_id = encodeRotation(.new(x, y, z));
                table[angle_id] = row;
            }
        }
    }
    return table;
}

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
