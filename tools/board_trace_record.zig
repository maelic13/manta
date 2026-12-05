//! Records Manta's real `bench` search board-operation stream for `board_replay`.
const std = @import("std");
const manta = @import("manta");

const bench = manta.engine.bench;
const board_trace = manta.search.board_trace;

const TraceWriter = struct {
    io: std.Io,
    trace_file: std.Io.File,
    fens_file: std.Io.File,
    buf: [256 * 1024]u8 = undefined,
    buf_len: usize = 0,
    total_records: u64 = 0,
    root_count: u32 = 0,
    had_error: bool = false,

    fn flush(self: *TraceWriter) void {
        if (self.buf_len == 0 or self.had_error) return;
        self.trace_file.writeStreamingAll(self.io, self.buf[0..self.buf_len]) catch {
            self.had_error = true;
            return;
        };
        self.buf_len = 0;
    }

    fn writeRec(self: *TraceWriter, rec: board_trace.Rec) void {
        if (self.had_error) return;
        const bytes = std.mem.asBytes(&rec);
        if (self.buf_len + bytes.len > self.buf.len) self.flush();
        if (self.had_error) return;
        @memcpy(self.buf[self.buf_len .. self.buf_len + bytes.len], bytes);
        self.buf_len += bytes.len;
        self.total_records += 1;
    }

    fn writeRoot(self: *TraceWriter, fen_text: []const u8) u32 {
        const idx = self.root_count;
        self.root_count += 1;
        if (!self.had_error) {
            self.fens_file.writeStreamingAll(self.io, fen_text) catch {
                self.had_error = true;
                return idx;
            };
            self.fens_file.writeStreamingAll(self.io, "\n") catch {
                self.had_error = true;
                return idx;
            };
        }
        return idx;
    }
};

var global_writer: ?*TraceWriter = null;

fn recSink(rec: board_trace.Rec) void {
    if (global_writer) |w| w.writeRec(rec);
}

fn rootSink(fen_text: []const u8) u32 {
    if (global_writer) |w| return w.writeRoot(fen_text);
    return 0;
}

const WallClock = struct {
    io: std.Io,
    pub fn nowNs(self: *const WallClock) u64 {
        const ns = std.Io.Clock.awake.now(self.io).nanoseconds;
        return if (ns > 0) @intCast(ns) else 0;
    }
};

pub fn main(init: std.process.Init) !u8 {
    if (!board_trace.enabled) {
        std.debug.print("board-trace-record must be compiled with board_trace enabled\n", .{});
        return 2;
    }
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    if (args.len < 2 or args.len > 3) {
        std.debug.print("usage: manta-board-trace-record <out.trace> [depth]\n", .{});
        return 2;
    }
    const trace_path = args[1];
    const depth: u16 = if (args.len == 3) try std.fmt.parseInt(u16, args[2], 10) else bench.default_depth;
    const fens_path = try std.fmt.allocPrint(alloc, "{s}.fens", .{trace_path});

    if (std.fs.path.dirname(trace_path)) |dir_name| {
        try std.Io.Dir.cwd().createDirPath(init.io, dir_name);
    }

    const trace_file = try std.Io.Dir.cwd().createFile(init.io, trace_path, .{});
    defer trace_file.close(init.io);
    const fens_file = try std.Io.Dir.cwd().createFile(init.io, fens_path, .{});
    defer fens_file.close(init.io);

    var writer = TraceWriter{
        .io = init.io,
        .trace_file = trace_file,
        .fens_file = fens_file,
    };
    global_writer = &writer;
    board_trace.install(&recSink, &rootSink);
    defer {
        board_trace.install(null, null);
        global_writer = null;
    }

    var hash = try manta.engine.runtime.HashResource.init(alloc, bench.hash_bytes / (1024 * 1024));
    defer hash.deinit(alloc);

    const thread = try alloc.create(manta.search.types.ThreadState);
    thread.* = manta.search.types.ThreadState.init();
    const heuristics = try alloc.create(manta.search.ordering.State);
    heuristics.* = .{};

    var clock = WallClock{ .io = init.io };
    var control: manta.search.types.NeverStop = .{};
    const report = bench.run(
        .{ .depth = depth, .repeats = 1 },
        &clock,
        &control,
        thread,
        &hash.table,
        heuristics,
    );
    writer.flush();

    if (report.failed or report.cancelled or writer.had_error) {
        std.debug.print("board-trace-record: FAILED\n", .{});
        return 1;
    }

    var out_buf: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &out_buf);
    const out = &stdout_writer.interface;
    try out.print("trace: {s}\n", .{trace_path});
    try out.print("depth: {d}\n", .{depth});
    try out.print("roots: {d}\n", .{writer.root_count});
    try out.print("records: {d}\n", .{writer.total_records});
    try out.print("Nodes searched  : {d}\n", .{report.fingerprint_nodes});
    try out.flush();
    return 0;
}
