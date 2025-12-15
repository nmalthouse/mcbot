const std = @import("std");
const eql = std.mem.eql;

pub const Connection = struct {
    const Self = @This();
    write_buf: []u8,
    read_buf: []u8,
    connection: std.net.Server.Connection,

    reader: std.net.Stream.Reader,
    writer: std.net.Stream.Writer,

    http: ?std.http.Server,
    req: ?std.http.Server.Request,
    ws: ?std.http.Server.WebSocket,
    alloc: std.mem.Allocator,

    pub fn create(alloc: std.mem.Allocator, con: std.net.Server.Connection) !*@This() {
        const self = try alloc.create(@This());
        self.* = .{
            .alloc = alloc,
            .write_buf = try alloc.alloc(u8, 4096),
            .read_buf = try alloc.alloc(u8, 4096),
            .connection = con,
            .reader = self.connection.stream.reader(self.read_buf),
            .writer = self.connection.stream.writer(self.write_buf),
            .http = null,
            .req = null,
            .ws = null,
        };

        return self;
    }

    pub fn deinit(self: *Self) void {
        self.connection.stream.close();
        self.alloc.free(self.write_buf);
        self.alloc.free(self.read_buf);
        self.alloc.destroy(self);
    }
};

pub const Context = struct {
    alloc: std.mem.Allocator,
    mutex: std.Thread.Mutex,
    con: ?*Connection,

    pub fn init(alloc: std.mem.Allocator) @This() {
        return .{
            .con = null,
            .alloc = alloc,
            .mutex = .{},
        };
    }

    pub fn sendCom(self: *Context, to_write: anytype) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const con = self.con orelse return;

        var aw: std.Io.Writer.Allocating = .init(self.alloc);
        defer aw.deinit();

        var jwr = std.json.Stringify{
            .writer = &aw.writer,
            .options = .{},
        };
        try jwr.write(to_write);

        con.ws.?.writeMessage(aw.written(), .text) catch |err| {
            switch (err) {
                error.WriteFailed => { //Client disconnected
                    con.deinit();
                    self.con = null;
                },
            }
        };
    }
};

pub fn serverThread(ctx: *Context) !void {
    const addr: std.net.Address = try .parseIpAndPort("0.0.0.0:8080");

    var serv = try addr.listen(.{ .reuse_address = true });
    defer serv.deinit();

    while (true) {
        var con = try Connection.create(ctx.alloc, try serv.accept());

        con.http = std.http.Server.init(con.reader.interface(), &con.writer.interface);
        const http = &(con.http.?);

        con.req = try http.receiveHead();
        const req = &(con.req.?);

        var it = req.iterateHeaders();
        var is_websocket = false;
        while (it.next()) |hdr| {
            std.debug.print("{s}: {s}\n", .{ hdr.name, hdr.value });
            if (eql(u8, hdr.name, "Upgrade") and eql(u8, hdr.value, "websocket")) {
                is_websocket = true;
                break;
            }
        }

        if (is_websocket) {
            const websocket_req = req.upgradeRequested();
            if (websocket_req.websocket) |key| {
                con.ws = try req.respondWebSocket(.{ .key = key });
                //try con.ws.?.writeMessage("Hello from websocket", .text);

                {
                    ctx.mutex.lock();
                    defer ctx.mutex.unlock();
                    if (ctx.con) |cc| {
                        cc.deinit();
                    }
                    ctx.con = con;
                }
                continue;
            }
        } else {
            try req.respond(@embedFile("index.html"), .{ .keep_alive = false });
            con.deinit();
        }
    }
}
