//! The memory that a body arrives in is filled again by what arrives after it, and is not written over between
//! (GitHub #2023; fetch.network's Exchange.recycle, BodyPipe.giveRoom). No reader may see what was in it before: not
//! of an earlier response, one read to its end or one aborted half way; not after a read that is shorter than the one
//! before it; not in the room that is left in a buffer of the reader's own.
//!
//! Deterministic: the server sends a body piece by piece, each when the page has had the one before it and asks.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const clock = @import("clock");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// `/pieces`, by turns longer and shorter than the ones before.
const pieces = [_]struct { u8, usize }{ .{ 'a', 1 }, .{ 'b', 70_000 }, .{ 'c', 3 }, .{ 'd', 20_000 }, .{ 'e', 2 } };
/// Of 'S', in the bodies before it.
const secret_len = 300_000;

const Server = struct {
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    active: std.atomic.Value(u32) = .init(0),
    ended: std.atomic.Value(bool) = .init(false),
    /// How many pieces have been asked for since the last `/pieces` came.
    asked: std.atomic.Value(u32) = .init(0),

    fn serve(self: *Server) void {
        while (self.listener.accept()) |stream| {
            _ = self.active.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, answerAndClose, .{ self, stream }) catch {
                stream.close(testing.io);
                _ = self.active.fetchSub(1, .acq_rel);
                continue;
            };
            thread.detach();
        }
    }

    fn stop(self: *Server) void {
        self.ended.store(true, .release);
        self.listener.stop();
        self.thread.?.join();
        self.listener.close();
        while (self.active.load(.acquire) != 0) clock.sleep(std.time.ns_per_ms);
    }

    fn answerAndClose(self: *Server, stream: std.Io.net.Stream) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer stream.close(testing.io);
        self.answer(stream) catch {};
    }

    fn answer(self: *Server, stream: std.Io.net.Stream) !void {
        var input: [8192]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const request = reader.interface.buffered();
        var output: [0]u8 = .{};
        var writer = stream.writer(testing.io, &output);
        const out = &writer.interface;
        if (std.mem.startsWith(u8, request, "GET /secret")) {
            const held = std.mem.startsWith(u8, request, "GET /secret-held");
            try head(out, if (held) 2 * secret_len else secret_len);
            try run(out, 'S', secret_len);
            while (held and !self.ended.load(.acquire)) clock.sleep(std.time.ns_per_ms);
        } else if (std.mem.startsWith(u8, request, "GET /pieces")) {
            self.asked.store(0, .release);
            var whole: usize = 0;
            for (pieces) |piece| whole += piece[1];
            try head(out, whole);
            for (pieces, 0..) |piece, i| {
                while (self.asked.load(.acquire) < i) {
                    if (self.ended.load(.acquire)) return;
                    clock.sleep(std.time.ns_per_ms / 4);
                }
                try run(out, piece[0], piece[1]);
            }
        } else {
            if (std.mem.startsWith(u8, request, "GET /more")) _ = self.asked.fetchAdd(1, .acq_rel);
            try head(out, 0);
        }
    }

    fn head(out: *std.Io.Writer, length: usize) !void {
        try out.print("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: {d}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n", .{length});
        try out.flush();
    }

    fn run(out: *std.Io.Writer, byte: u8, length: usize) !void {
        var block: [4096]u8 = undefined;
        @memset(&block, byte);
        var left = length;
        while (left > 0) : (left -= @min(left, block.len)) try out.writeAll(block[0..@min(left, block.len)]);
        try out.flush();
    }
};

const script =
    \\const sizes = [1, 70000, 3, 20000, 2], own = 90000;
    \\/** `bytes` as runs: "3 of c, 2 of e". */
    \\const runs = (bytes) => { const out = []; for (const b of bytes) { const last = out[out.length - 1]; if (last && last[1] === b) last[0]++; else out.push([1, b]); } return out.map(([n, b]) => n + ' of ' + String.fromCharCode(b)).join(', '); };
    \\/** A body read piece by piece: what the reads gave, and what else is in the buffers that they came in. */
    \\async function readPieces(options) {
    \\  const reader = (await fetch('/pieces')).body.getReader(options), all = [], beside = new Set();
    \\  let had = 0, due = 0, piece = 0;
    \\  for (;;) {
    \\    if (had === due && piece < sizes.length) { due += sizes[piece++]; if (piece > 1) await fetch('/more'); }
    \\    const { value, done } = await (options ? reader.read(new Uint8Array(own).fill(46)) : reader.read());
    \\    if (done) break;
    \\    had += value.length;
    \\    for (const b of value) all.push(b);
    \\    new Uint8Array(value.buffer).forEach((b, i) => { if (i < value.byteOffset || i >= value.byteOffset + value.length) beside.add(String.fromCharCode(b)); });
    \\  }
    \\  return runs(all) + '; beside them ' + (Array.from(beside).join(' ') || 'nothing');
    \\}
    \\async function readWhole(how) {
    \\  const reading = fetch('/pieces').then((r) => r[how]());
    \\  // (The body is read by nobody else, so its pieces are asked for blindly: the server counts from its request on.)
    \\  const asking = (async () => { let over = false; reading.finally(() => { over = true; }); while (!over) await fetch('/more'); })();
    \\  const read = await reading; await asking;
    \\  return runs(typeof read === 'string' ? new TextEncoder().encode(read) : new Uint8Array(read));
    \\}
    \\async function secrets() {
    \\  const whole = (await fetch('/secret')).body.getReader(); let n = 0;
    \\  for (let r; !(r = await whole.read()).done;) n += r.value.length;
    \\  const stop = new AbortController(), half = (await fetch('/secret-held', { signal: stop.signal })).body.getReader(); let m = 0;
    \\  while (m < 100000) m += (await half.read()).value.length;
    \\  stop.abort();
    \\  return n + (await half.read().then(() => ' read on', (e) => ' ' + e.name));
    \\}
    \\(async () => {
    \\  const out = [];
    \\  for (const read of [() => readPieces(), () => readPieces({ mode: 'byob' }), () => readWhole('text'), () => readWhole('arrayBuffer')]) out.push(await secrets(), await read());
    \\  return out.join('\n');
    \\})().then((a) => { globalThis.answer = a; }, (e) => { globalThis.answer = 'threw ' + e; });
;

test "no reader of a body sees what was in the memory that it arrives in" {
    var server: Server = .{ .listener = try LoopbackListener.open(.{}) };
    server.thread = std.Thread.spawn(.{}, Server.serve, .{&server}) catch |err| {
        server.listener.close();
        return err;
    };
    defer server.stop();
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    var url_buf: [64]u8 = undefined;
    const base = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/", .{server.listener.port()});
    try browser.navigateWithOptions(base, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><link rel=\"icon\" href=\"data:,\"><body>", .{ .base_url = base });
    try page.runScript("globalThis.answer = '';\n" ++ script);
    const waiting: give_up.Deadline = .default();
    while (true) {
        const answer = try page.evaluateScriptToString("answer", testing.allocator);
        defer testing.allocator.free(answer);
        if (answer.len != 0) {
            const secret = "300000 AbortError\n";
            const whole = "1 of a, 70000 of b, 3 of c, 20000 of d, 2 of e";
            return testing.expectEqualStrings(secret ++ whole ++ "; beside them nothing\n" ++ secret ++ whole ++ "; beside them .\n" ++ secret ++ whole ++ "\n" ++ secret ++ whole, answer);
        }
        try waiting.check("the script's answer");
        _ = try browser.runEventLoopBlocking(10);
    }
}
