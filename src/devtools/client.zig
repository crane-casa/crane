//! A client of the DevTools protocol as Crane's own are: the MCP server's (mcp/client.zig), over an in-process link (`Server.openLocal`), and a
//! WebDriver session's (src/webdriver/session.zig), over that or over the pipe of a browser that is a program of its own. Commands are answered by
//! the same handlers that every client reaches. Used by one thread, which blocks in `call` while the browser works; events that come
//! meanwhile go to the sink as they arrive, so that the client's records are current whenever it reads them.
//!
//! Nothing of a browser is behind this file: a program that only drives one has it too (client_side.zig).

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const held_commands = @import("held_commands.zig");
const invariant = @import("invariant");
const platform = @import("platform");
const json_reader = @import("json_reader.zig");

/// A command's answer: the whole message, parsed. `deinit` frees it.
pub const Response = struct {
    parsed: std.json.Parsed(std.json.Value),

    pub fn deinit(self: *Response) void {
        self.parsed.deinit();
    }

    /// The `result` object, or null for an error answer.
    pub fn result(self: *const Response) ?std.json.Value {
        return self.parsed.value.object.get("result");
    }

    /// The error's message, or null for a result.
    pub fn errorMessage(self: *const Response) ?[]const u8 {
        const e = self.parsed.value.object.get("error") orelse return null;
        if (e != .object) return "error";
        const m = e.object.get("message") orelse return "error";
        return if (m == .string) m.string else "error";
    }
};

/// A command's answer kept as its text (`callText`), for a caller that reads
/// it with a reader of its own. `deinit` frees it.
pub const TextResponse = struct {
    allocator: Allocator,
    text: []u8,

    pub fn deinit(self: *TextResponse) void {
        self.allocator.free(self.text);
    }
};

/// Where events go: `method` and `params` are borrowed for the call;
/// `session_id` is empty for the browser session's.
pub const EventSink = struct {
    context: *anyopaque,
    on_event: *const fn (context: *anyopaque, method: []const u8, params: std.json.Value, session_id: []const u8) void,
    /// What has become of the tab of `session_id`, as the events so far say.
    fate: ?*const fn (context: *anyopaque, session_id: []const u8) Fate = null,
};

/// A tab, for who waits on it: it may have crashed, and not be back, or be
/// closed, or stand in a dialog that nobody has answered: `stands` in its own,
/// `held` in another tab's, by the thread that both are on.
pub const Fate = enum { open, crashed, closed, stands, held };

/// The tab a call waits on. One that crashes answers nothing any more: its
/// browser holds the command that was running, and most that come after it,
/// until the tab is reloaded (`held_commands.waitsForReload`; GitHub #831).
/// Nor does one that is closed, with whatever waited in it (GitHub #1346).
/// One that opens a dialog answers once somebody has answered that, which is
/// for who waits here to do (GitHub #1848).
const Tab = struct {
    sink: ?EventSink,
    session_id: []const u8,
    fate: Fate = .open,
    /// Whether the command is one that an open dialog of the tab holds up, and whether one of another tab does.
    waits_for_its: bool = true,
    waits_for_others: bool = true,

    fn of(sink: ?EventSink, session_id: []const u8) Tab {
        var tab: Tab = .{ .sink = sink, .session_id = session_id };
        tab.fate = tab.fateNow();
        return tab;
    }

    fn fateNow(self: *const Tab) Fate {
        if (self.session_id.len == 0) return .open;
        const sink = self.sink orelse return .open;
        const fate = sink.fate orelse return .open;
        return fate(sink.context, self.session_id);
    }

    /// Whether a command that is sent now is answered.
    fn takes(self: *Tab, method: []const u8) error{ PageCrashed, PageClosed, DialogOpen }!void {
        self.waits_for_its = held_commands.waitsForDialog(method);
        self.waits_for_others = self.waits_for_its or held_commands.navigates(method);
        switch (self.fate) {
            .open => {},
            .crashed => if (held_commands.waitsForReload(method)) return error.PageCrashed,
            .closed => return error.PageClosed,
            .stands => if (self.waits_for_its) return error.DialogOpen,
            .held => if (self.waits_for_others) return error.DialogOpen,
        }
    }

    /// The tab crashed, was closed or opened a dialog since the last look, with
    /// the command there.
    fn check(self: *Tab) error{ PageCrashed, PageClosed, DialogOpen }!void {
        const before = self.fate;
        self.fate = self.fateNow();
        if (self.fate == before) return;
        return switch (self.fate) {
            .open => {},
            .crashed => error.PageCrashed,
            .closed => error.PageClosed,
            .stands => if (self.waits_for_its) error.DialogOpen else {},
            .held => if (self.waits_for_others) error.DialogOpen else {},
        };
    }
};

/// A client over `Link`: its message to the server (`send`; `sendToPage` for one that the page alone answers), the next one of the server's
/// (`receive`), how many lie there (`taken` of them taken out of the queue, `queued` not), `wake` for whoever waits beside it, and `closed`.
pub fn ClientOf(comptime Link: type) type {
    return struct {
        const Self = @This();

        allocator: Allocator,
        link: *Link,
        next_id: i64 = 1,
        sink: ?EventSink = null,
        /// Set while a tool is at work that may wait long (tools.zig `call`).
        turns: ?Turns = null,
        /// How long a call waits for its answer before others have their turn: most answers are there by then. (A test has none, and others act
        /// before each answer.)
        own_turn_ms: u32 = 10,
        /// The answers that threads wait for whose turn it is not.
        expected: std.ArrayList(*Expected) = .empty,
        /// The program ends (`hangUp`).
        is_over: std.atomic.Value(bool) = .init(false),
        /// Debug builds: what the client did with the messages it took (GitHub
        /// #618's tests read it).
        counts: if (builtin.mode == .debug) Counts else void = if (builtin.mode == .debug) .{} else {},

        pub const Counts = struct {
            /// Bytes of messages parsed into std.json.Value.
            parsed_bytes: usize = 0,
            /// Answers kept as their text for the caller's own reader
            /// (`callText`), and their bytes.
            text_answers: usize = 0,
            text_answer_bytes: usize = 0,
            /// Of those, answers not in the id-first form, known by a parse.
            text_fallbacks: usize = 0,
        };

        /// PageCrashed: the tab of the call's session crashed, before it or in it,
        /// and would answer only at its reload. PageClosed: the tab is closed.
        /// DialogOpen: it stands in a dialog, its own or another tab's, and would answer once that is gone.
        pub const Error = error{ Timeout, Closed, OutOfMemory, PageCrashed, PageClosed, DialogOpen };

        /// Send `method` with `params_json` (an object's text; "{}" when none)
        /// on `session_id` (empty: the browser session) and wait up to
        /// `timeout_ms` of wall time for its answer, dispatching events as they
        /// come. The deadline is the clock's: events arriving never push it
        /// back (GH #120 - a page that logged at every timer turn kept a wait
        /// that counted only its quiet 10 ms slices from ever ending).
        pub fn call(self: *Self, method: []const u8, params_json: []const u8, session_id: []const u8, timeout_ms: u32) Error!Response {
            const never = false;
            return self.callOrAbort(method, params_json, session_id, timeout_ms, &never) catch |err| switch (err) {
                error.Aborted => invariant.fail(@src(), "a call that nobody ends was ended"),
                else => |other| other,
            };
        }

        /// Like `call` (the same deadline, events dispatched as they come), but
        /// the answer is kept as its text, never parsed here: for an answer the
        /// caller reads in one pass itself (take_snapshot's getFullAXTree, GitHub
        /// #618: parsing it into JSON values was three quarters of the
        /// snapshot's cost over the tree).
        pub fn callText(self: *Self, method: []const u8, params_json: []const u8, session_id: []const u8, timeout_ms: u32) Error!TextResponse {
            const never = false;
            return self.callTextOrAbort(method, params_json, session_id, timeout_ms, &never) catch |err| switch (err) {
                error.Aborted => invariant.fail(@src(), "a call that nobody ends was ended"),
                else => |other| other,
            };
        }

        /// Like `call` (the same wall-clock deadline), but stops waiting
        /// immediately and returns `error.Aborted`
        /// once `abort.*` becomes true (e.g., an event such as
        /// `Page.javascriptDialogOpening` paused the Browser thread during an
        /// interactive action). Any reply that arrives later is ignored by `take`.
        pub fn callOrAbort(self: *Self, method: []const u8, params_json: []const u8, session_id: []const u8, timeout_ms: u32, abort: *const bool) (Error || error{Aborted})!Response {
            return self.asked(Response, method, params_json, session_id, timeout_ms, abort);
        }

        /// `callOrAbort` whose answer is kept as its text (`callText`).
        pub fn callTextOrAbort(self: *Self, method: []const u8, params_json: []const u8, session_id: []const u8, timeout_ms: u32, abort: *const bool) (Error || error{Aborted})!TextResponse {
            return self.asked(TextResponse, method, params_json, session_id, timeout_ms, abort);
        }

        fn asked(self: *Self, comptime Kept: type, method: []const u8, params_json: []const u8, session_id: []const u8, timeout_ms: u32, abort: *const bool) (Error || error{Aborted})!Kept {
            var tab: Tab = .of(self.sink, session_id);
            try tab.takes(method);
            const id = try self.send(method, params_json, session_id);
            const deadline = Deadline.after(timeout_ms);
            var mine: Expected = .{ .id = id };
            // Others may take this answer out of the queue once they have had their turn.
            var is_listed = false;
            defer if (is_listed) self.unlist(&mine);
            var own_turn: Deadline = .after(self.own_turn_ms);
            while (true) {
                const left_ns = deadline.leftNs() orelse if (mine.text == null) return error.Timeout else 0;
                if (abort.*) return error.Aborted;
                var text = mine.text;
                mine.text = null;
                const stands_back = text == null and self.turns != null and self.isOwed();
                if (text == null and !stands_back and (is_listed or self.turns == null or self.own_turn_ms != 0)) {
                    text = try self.receive(if (is_listed) 0 else @min(left_ns, slice_ns));
                }
                if (text) |its| {
                    if (Kept == TextResponse) {
                        if (try self.takeText(its, id)) |answer| return .{ .allocator = self.allocator, .text = answer };
                    } else if (try self.take(its, id)) |response| return response;
                } else if (self.link.closed) return error.Closed;
                if (abort.*) return error.Aborted;
                try tab.check();
                // What is there is taken first, but not for longer than a turn: a page may speak all the time.
                if (self.turns == null or (!stands_back and (text != null or !is_listed) and own_turn.leftNs() != null)) continue;
                if (!is_listed) try self.expected.append(self.allocator, &mine);
                is_listed = true;
                self.rest(@min(left_ns, slice_ns));
                own_turn = .after(self.own_turn_ms);
                // As if this call had heard of it itself, before its answer.
                try tab.check();
            }
        }

        /// An answer that somebody waits for whose turn it is not.
        const Expected = struct {
            id: i64,
            /// OWNED by the client's allocator until its waiter takes it.
            text: ?[]u8 = null,
        };

        fn unlist(self: *Self, mine: *Expected) void {
            if (mine.text) |text| self.allocator.free(text);
            for (self.expected.items, 0..) |one, i| if (one == mine) {
                _ = self.expected.swapRemove(i);
                return;
            };
        }

        /// Whose the answer `text` (OWNED) to the command `id` is, if somebody's: they have it from here on.
        fn handOver(self: *Self, id: i64, text: []u8) bool {
            for (self.expected.items) |one| if (one.id == id) {
                one.text = text;
                self.link.wake();
                return true;
            };
            return false;
        }

        /// Whether an answer has been taken out of the queue whose waiter has not had its turn since. What the browser has said behind that stays in
        /// the queue until then: a tool makes something of an answer before anything that came after it is recorded (`Page.new_document` after
        /// Page.navigate's, say), whoever takes the messages out.
        fn isOwed(self: *const Self) bool {
            for (self.expected.items) |one| if (one.text != null) return true;
            return false;
        }

        /// How a tool that waits lets the server's other clients at the session (server.zig, GitHub #1847): the lock that it holds
        /// is given back for so many milliseconds at most.
        pub const Turns = struct {
            context: *anyopaque,
            give: *const fn (context: *anyopaque, ms: i64) void,
        };

        /// Others have their turn for `most_ns` at most. What the caller knew of the session may be old afterwards.
        pub fn rest(self: *Self, most_ns: u64) void {
            const turns = self.turns orelse return;
            // Whoever has the session meanwhile may be nobody who can wait so.
            self.turns = null;
            defer self.turns = turns;
            // Messages that somebody has taken out of the queue and not come to are no reason to sleep.
            const there = self.link.taken() != 0 and !self.isOwed();
            turns.give(turns.context, if (there) 0 else @intCast(@max(1, most_ns / std.time.ns_per_ms)));
        }

        /// A tool begins: everything that the browser has said until now is recorded, in between with others' turns.
        pub fn hear(self: *Self) Error!void {
            var left = self.link.taken() + self.link.queued();
            while (left != 0) {
                if (self.turns != null and self.isOwed()) {
                    self.rest(slice_ns);
                    continue;
                }
                const text = try self.receive(0) orelse return;
                left -= 1;
                try self.dispatchStray(text);
            }
        }

        /// From any thread: nothing is waited for here any more. Whoever waits, for an answer or for
        /// something to happen, hears `error.Closed` within `slice_ns`, and so does whoever asks later:
        /// the program ends, and what a page runs or waits for may have no end (GitHub #2053).
        pub fn hangUp(self: *Self) void {
            self.is_over.store(true, .release);
        }

        /// The next message, for which somebody waits up to `wait_ns`.
        fn receive(self: *Self, wait_ns: u64) Error!?[]u8 {
            const end_ns = nowNs() +| wait_ns;
            while (true) {
                if (self.is_over.load(.acquire)) return error.Closed;
                const now_ns = nowNs();
                const left_ns = end_ns -| now_ns;
                if (self.link.receive(@min(left_ns, slice_ns))) |text| return text;
                if (self.link.closed or left_ns <= slice_ns) return null;
            }
        }

        /// Send a command without waiting: its answer is dropped when it comes
        /// (Puppeteer's `void dialog.accept()`). Safe inside an event's
        /// dispatch, where a waiting `call` would take the answers of the call
        /// that dispatched it.
        pub fn post(self: *Self, method: []const u8, params_json: []const u8, session_id: []const u8) Error!void {
            _ = try self.send(method, params_json, session_id);
        }

        fn send(self: *Self, method: []const u8, params_json: []const u8, session_id: []const u8) Error!i64 {
            if (self.is_over.load(.acquire)) return error.Closed;
            const id = self.next_id;
            self.next_id += 1;
            var out: std.Io.Writer.Allocating = try .initCapacity(self.allocator, 128 + method.len + params_json.len + session_id.len);
            defer out.deinit();
            const w = &out.writer;
            w.print("{{\"id\":{d},\"method\":", .{id}) catch return error.OutOfMemory;
            std.json.Stringify.encodeJsonString(method, .{}, w) catch return error.OutOfMemory;
            w.writeAll(",\"params\":") catch return error.OutOfMemory;
            w.writeAll(params_json) catch return error.OutOfMemory;
            if (session_id.len != 0) {
                w.writeAll(",\"sessionId\":") catch return error.OutOfMemory;
                std.json.Stringify.encodeJsonString(session_id, .{}, w) catch return error.OutOfMemory;
            }
            w.writeAll("}") catch return error.OutOfMemory;
            const is_pages = session_id.len != 0 and held_commands.isThePagesAlone(method);
            (if (is_pages) self.link.sendToPage(session_id, id, out.written()) else self.link.send(out.written())) catch |err| return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                else => error.Closed,
            };
            return id;
        }

        /// Dispatch every message that is there or comes before `wait_ns` of
        /// wall time has passed since the call (0: only what is there now,
        /// `pumpQueued`), then return - also while messages keep coming, so a
        /// caller waiting on a condition or a deadline gets control back at least
        /// every `wait_ns`. Whether any came.
        pub fn pump(self: *Self, wait_ns: u64) Error!bool {
            if (wait_ns == 0) return self.pumpQueued();
            var any = false;
            const end_ns = nowNs() + wait_ns;
            var left_ns = wait_ns;
            while (if (self.isOwed()) null else try self.receive(left_ns)) |text| {
                any = true;
                try self.dispatchStray(text);
                const now_ns = nowNs();
                if (now_ns >= end_ns) break;
                left_ns = end_ns - now_ns;
            }
            return any;
        }

        /// Dispatch the first message that comes before `wait_ns` of wall time has passed, with
        /// all that is there by then: for a caller whose condition only a message can change.
        /// Whether any came.
        pub fn pumpNext(self: *Self, wait_ns: u64) Error!bool {
            const text = try self.receive(wait_ns) orelse return false;
            try self.dispatchStray(text);
            _ = try self.pumpQueued();
            return true;
        }

        /// pump(0): what is there now, and no more - what an earlier, time-bound
        /// pump left taken (LocalLink.pending), then the server's whole queue as
        /// one receive takes it into `pending` once those are dispatched. Not
        /// "until nothing is left": events that come faster than this thread
        /// dispatches them (a page logging at every timer turn, under
        /// ThreadSanitizer and a leak-checking allocator) would keep a tool
        /// call's opening pump from ever ending (GH #120). And not what is behind
        /// an answer that somebody waits for (`isOwed`).
        fn pumpQueued(self: *Self) Error!bool {
            var any = false;
            var left = self.link.taken();
            var took = false;
            while (!self.isOwed()) {
                if (left == 0) {
                    if (took) break;
                    took = true;
                    const text = try self.receive(0) orelse break;
                    any = true;
                    try self.dispatchStray(text);
                    left = self.link.taken();
                    continue;
                }
                // A receive may skip what is no message: `left` bounds the loop
                // whatever it counts.
                const text = try self.receive(0) orelse break;
                left -= 1;
                any = true;
                try self.dispatchStray(text);
            }
            return any;
        }

        /// An event to the sink, or an answer nobody waits for dropped.
        fn dispatchStray(self: *Self, text: []u8) Error!void {
            if (try self.take(text, null)) |r| {
                var stray = r;
                stray.deinit();
            }
        }

        /// Parse `text` (OWNED: freed here): the answer to `want` when it is
        /// that, else an event (to the sink) or a stray answer (dropped).
        fn take(self: *Self, text: []u8, want: ?i64) Error!?Response {
            var is_mine = true;
            defer if (is_mine) self.allocator.free(text);
            if (self.expected.items.len != 0) if (responseId(text)) |id| if (id != want and self.handOver(id, text)) {
                is_mine = false;
                return null;
            };
            const parsed = (try self.parse(text)) orelse return null;
            // An answer in another form than the id-first one.
            if (self.expected.items.len != 0) if (parsed.value.object.get("id")) |id| if (id == .integer and id.integer != want and self.handOver(id.integer, text)) {
                is_mine = false;
                parsed.deinit();
                return null;
            };
            return self.route(parsed, want);
        }

        /// `text` (OWNED) when it is the answer to `want`, kept as text: an
        /// answer in the id-first form Crane's encoders and V8's inspector write
        /// (responseId) is known by its id without a parse. A
        /// message in any other form is parsed as `take` parses it, and kept
        /// when it is that answer after all; else it is an event (to the sink)
        /// or a stray answer (dropped), as in `take`.
        fn takeText(self: *Self, text: []u8, want: i64) Error!?[]u8 {
            if (responseId(text)) |id| {
                if (id != want) {
                    // Another waiter's, or one nobody waits for, as `take` drops it.
                    if (!self.handOver(id, text)) self.allocator.free(text);
                    return null;
                }
                self.countText(text, false);
                return text;
            }
            const parsed = (self.parse(text) catch |err| {
                self.allocator.free(text);
                return err;
            }) orelse {
                self.allocator.free(text);
                return null;
            };
            if (parsed.value.object.get("id")) |id| if (id == .integer and id.integer != want and self.handOver(id.integer, text)) {
                parsed.deinit();
                return null;
            };
            if (self.route(parsed, want)) |answer| {
                var known = answer;
                known.deinit();
                self.countText(text, true);
                return text;
            }
            self.allocator.free(text);
            return null;
        }

        fn countText(self: *Self, text: []const u8, fallback: bool) void {
            if (builtin.mode != .debug) return;
            self.counts.text_answers += 1;
            self.counts.text_answer_bytes += text.len;
            if (fallback) self.counts.text_fallbacks += 1;
        }

        /// `text` (borrowed) as JSON values that own their bytes, or null when
        /// it is no JSON object.
        fn parse(self: *Self, text: []const u8) Error!?std.json.Parsed(std.json.Value) {
            if (builtin.mode == .debug) self.counts.parsed_bytes += text.len;
            const parsed = json_reader.parseOwned(self.allocator, text) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return null,
            };
            if (parsed.value != .object) {
                parsed.deinit();
                return null;
            }
            return parsed;
        }

        /// A parsed message (OWNED): the answer to `want` when it is that, else
        /// an event (to the sink) or a stray answer, both freed here.
        fn route(self: *Self, parsed: std.json.Parsed(std.json.Value), want: ?i64) ?Response {
            const object = parsed.value.object;
            if (object.get("id")) |id| {
                if (want != null and id == .integer and id.integer == want.?) return .{ .parsed = parsed };
                parsed.deinit();
                return null;
            }
            defer parsed.deinit();
            const method = object.get("method") orelse return null;
            if (method != .string) return null;
            const params: std.json.Value = object.get("params") orelse .{ .object = .empty };
            const session: []const u8 = if (object.get("sessionId")) |s| (if (s == .string) s.string else "") else "";
            if (self.sink) |sink| sink.on_event(sink.context, method.string, params, session);
            return null;
        }
    };
}

/// The id of the response `message` is - Crane's encoders and V8's
/// inspector both write a response's "id" first - or null for an event.
pub fn responseId(message: []const u8) ?i64 {
    const prefix = "{\"id\":";
    if (!std.mem.startsWith(u8, message, prefix)) return null;
    var stop: usize = prefix.len;
    if (stop < message.len and message[stop] == '-') stop += 1;
    while (stop < message.len and std.ascii.isDigit(message[stop])) stop += 1;
    return std.fmt.parseInt(i64, message[prefix.len..stop], 10) catch null;
}

/// The longest single wait on the link: a call checks its deadline (and
/// callOrAbort its abort flag) at least this often.
const slice_ns: u64 = 10 * std.time.ns_per_ms;

/// The monotonic clock, in ns (the platform's).
fn nowNs() u64 {
    return platform.monotonicNow().ns;
}

/// A wall-clock deadline `ms` from now.
pub const Deadline = struct {
    end_ns: u64,

    pub fn after(ms: u32) Deadline {
        return .{ .end_ns = nowNs() + @as(u64, ms) * std.time.ns_per_ms };
    }

    /// The time left, or null once it has passed.
    pub fn leftNs(self: Deadline) ?u64 {
        const now_ns = nowNs();
        return if (now_ns < self.end_ns) self.end_ns - now_ns else null;
    }

    /// The time left in whole ms (0 once it has passed), for a wait that
    /// takes a timeout in ms.
    pub fn leftMs(self: Deadline) u32 {
        const left_ns = self.leftNs() orelse return 0;
        return @intCast(@min(std.math.divCeil(u64, left_ns, std.time.ns_per_ms) catch |err| invariant.unexpected(err, @src()), std.math.maxInt(u32)));
    }
};

/// `value` as JSON text (a string's quoted form), in `arena`.
pub fn jsonText(arena: Allocator, value: anytype) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(arena, value, .{ .emit_null_optional_fields = false });
}

test "an answer kept as text: known by the id-first form without a parse, by a parse in any other form; other messages dispatched or dropped" {
    const testing = std.testing;
    const Events = struct {
        count: usize = 0,
        fn on(context: *anyopaque, method: []const u8, params: std.json.Value, session_id: []const u8) void {
            _ = params;
            _ = session_id;
            const self: *@This() = @ptrCast(@alignCast(context));
            if (std.mem.eql(u8, method, "Page.loadEventFired")) self.count += 1;
        }
    };
    const NoLink = struct {
        pub fn wake(_: *@This()) void {}
    };
    var events: Events = .{};
    // takeText reads no link: the messages are handed to it as the link
    // would hand them.
    var client: ClientOf(NoLink) = .{ .allocator = testing.allocator, .link = undefined, .sink = .{ .context = &events, .on_event = Events.on } };
    // Crane's form, the id first: kept with no parse.
    const first = (try client.takeText(try testing.allocator.dupe(u8, "{\"id\":7,\"result\":{\"nodes\":[]}}"), 7)).?;
    defer testing.allocator.free(first);
    try testing.expectEqualStrings("{\"id\":7,\"result\":{\"nodes\":[]}}", first);
    if (builtin.mode == .debug) try testing.expectEqual(@as(usize, 0), client.counts.parsed_bytes);
    // Any other form: known by a parse, kept whole.
    const last = (try client.takeText(try testing.allocator.dupe(u8, "{\"result\":{\"nodes\":[]},\"id\":8}"), 8)).?;
    defer testing.allocator.free(last);
    try testing.expectEqualStrings("{\"result\":{\"nodes\":[]},\"id\":8}", last);
    // Another command's answer, either form: dropped, as `take` drops it.
    try testing.expect((try client.takeText(try testing.allocator.dupe(u8, "{\"id\":3,\"result\":{}}"), 9)) == null);
    try testing.expect((try client.takeText(try testing.allocator.dupe(u8, "{\"result\":{},\"id\":3}"), 9)) == null);
    // An event: to the sink; text that is no JSON object: dropped.
    try testing.expect((try client.takeText(try testing.allocator.dupe(u8, "{\"method\":\"Page.loadEventFired\",\"params\":{}}"), 9)) == null);
    try testing.expectEqual(@as(usize, 1), events.count);
    try testing.expect((try client.takeText(try testing.allocator.dupe(u8, "[1,2]"), 9)) == null);
    if (builtin.mode == .debug) {
        try testing.expectEqual(@as(usize, 2), client.counts.text_answers);
        try testing.expectEqual(@as(usize, 1), client.counts.text_fallbacks);
    }
}
