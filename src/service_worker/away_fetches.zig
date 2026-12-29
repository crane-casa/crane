//! The fetches of one process that has no service workers' registry (away_fetch.zig says how they go; GitHub #691): those that it asks for, whose worker is
//! in another process, and those that a worker of this one is asked for. A part of its `ServiceWorkerChannel` (away.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const fetch = @import("fetch");
const messages = @import("away_messages.zig");
const away_fetch = @import("away_fetch.zig");
const manager_mod = @import("manager.zig");
const ServiceWorkerChannel = @import("away.zig").ServiceWorkerChannel;
const Manager = manager_mod.Manager;
const FetchDispatch = manager_mod.FetchDispatch;
const ReservedClient = manager_mod.ReservedClient;
const InternalRequest = fetch.internal.InternalRequest;
const service_worker_fetch = fetch.internal.service_worker_fetch;
const BodyRelay = service_worker_fetch.BodyRelay;
const Call = service_worker_fetch.Call;
const WireRequest = away_fetch.WireRequest;
const WireResponse = away_fetch.WireResponse;
const WireAnswer = away_fetch.WireAnswer;
const Outgoing = away_fetch.Outgoing;
const Incoming = away_fetch.Incoming;
const FetchName = messages.FetchName;

const log = std.log.scoped(.service_worker);

pub const Fetches = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// The process's end, whose part this is.
    channel: *ServiceWorkerChannel,
    /// What says a fetch or its answer, with headers of whatever length a script gave them, is no longer than this: else it is a network error.
    longest: usize = ipc.most_said,
    mutex: std.Io.Mutex = .init,
    // -- Under `mutex` ---------------------------------------------------------
    last: u64 = 0,
    /// Those that it asks for, by its own numbers.
    asks: std.AutoArrayHashMapUnmanaged(u64, Asked) = .empty,
    /// Those that a worker here is asked for, by the browser's.
    serves: std.AutoArrayHashMapUnmanaged(u64, Served) = .empty,

    const Asked = struct {
        /// The service worker side's reference, until it is answered.
        call: ?*Call,
        /// The request's body, until it has ended or nobody reads it.
        upload: ?*Outgoing,
        /// The writer's end of the answer's body, as `upload`.
        body: ?*BodyRelay = null,
        /// The client that is reserved for it; 0: none.
        reserved: messages.Number,

        fn isDone(self: *const Asked) bool {
            return self.call == null and self.upload == null and self.body == null;
        }
    };

    const Served = struct {
        /// The fetching side's reference, until it is answered.
        call: ?*Call,
        /// The writer's end of the request's body.
        upload: ?*BodyRelay,
        /// The answer's body.
        body: ?*Outgoing = null,
        /// The event waits for the request's body, all of it.
        whole: ?Whole,

        fn isDone(self: *const Served) bool {
            return self.call == null and self.upload == null and self.body == null;
        }
    };

    const Whole = struct {
        dispatch: *FetchDispatch,
        worker: u64,
        generation: u64,
        bytes: std.ArrayListUnmanaged(u8) = .empty,
    };

    /// Nothing is said or heard any more.
    pub fn deinit(self: *Fetches) void {
        for (self.asks.values()) |*asked| {
            if (asked.call) |call| call.release();
            if (asked.upload) |upload| {
                upload.cancel();
                upload.release();
            }
            if (asked.body) |body| body.release();
        }
        self.asks.deinit(self.allocator);
        for (self.serves.values()) |*served| self.letGo(served);
        self.serves.deinit(self.allocator);
    }

    fn lock(self: *Fetches) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *Fetches) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    // ------------------------------------------------------------------
    // Asking: the fetching thread
    // ------------------------------------------------------------------

    /// `Manager.handleFetch`, in the process of the request's client.
    pub fn handle(self: *Fetches, manager: *Manager, request: *const InternalRequest, client: u64) Allocator.Error!service_worker_fetch.Route.Start {
        const allocator = self.allocator;
        // 7-8. (Manager.decideFetch, which looks again.)
        switch (request.destination) {
            .serviceworker, .embed, .object => return .network,
            else => {},
        }
        var new: messages.NewFetch = undefined;
        var reserved_number: messages.Number = 0;
        const blocked = blocked: {
            const module_kind = Manager.moduleClientKind(request);
            if (request.isNonSubresourceRequest() and module_kind == null) {
                // 9. The browser matches its address with the registrations, where there is any.
                if (!self.channel.has_registrations.load(.acquire)) return .network;
                const reserved: *const ReservedClient = @ptrCast(@alignCast(request.reserved_client orelse return .network));
                reserved_number = reserved.number;
                new.from = .{ .reserved = reserved.number };
                break :blocked reserved.creator;
            }
            // 10-11. A client that no service worker answers for is known here.
            if (client == 0 or !self.channel.asksItsWorker(client, module_kind)) return .network;
            new.from = .{ .client = client };
            break :blocked client;
        };
        // requestForServiceWorker.
        var teed: ?service_worker_fetch.Upload = null;
        errdefer if (teed) |*its| its.abandon();
        const copy = (try manager_mod.copyRequestForWorker(allocator, request, &teed)) orelse return .network;
        defer copy.deinit();
        const number = self.newNumber();
        var upload: ?*Outgoing = null;
        errdefer if (upload) |its| {
            its.cancel();
            its.release();
        };
        const body = try self.bodyOf(copy, number, &upload);
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        new.number = number;
        new.request = try .of(arena.allocator(), copy, body);
        new.replaces_client_id = request.replaces_client_id;
        // 14.
        new.timing_start = fetch.algorithms.http_fetch.getCurrentTimeMs();
        const said = try ipc.wire.encode(allocator, messages.FromProcess, .{ .fetch = new });
        defer allocator.free(said);
        const given_up = try allocator.create(GivenUp);
        errdefer allocator.destroy(given_up);
        given_up.* = .{ .fetches = self, .number = number, .allocator = allocator };
        const call = try Call.create(allocator);
        errdefer allocator.destroy(call);
        if (said.len > self.longest) {
            allocator.destroy(given_up);
            if (upload) |its| {
                its.cancel();
                its.release();
            }
            if (teed) |*its| its.abandon();
            call.answer(.network_error);
            call.release();
            return .{ .call = call };
        }
        const begins: ?*Outgoing = if (upload) |its| its.retain() else null;
        errdefer if (begins) |its| its.release();
        {
            self.lock();
            defer self.unlock();
            try self.asks.putNoClobber(allocator, number, .{ .call = call, .upload = upload, .reserved = reserved_number });
        }
        call.asked_elsewhere = .{ .context = given_up, .run = GivenUp.run, .drop = GivenUp.drop };
        call.blocking = .{ .context = manager, .data = blocked, .before_wait = ServiceWorkerChannel.beforeBlockingWait, .after_wait = ServiceWorkerChannel.afterBlockingWait };
        call.upload = teed;
        teed = null;
        self.channel.send(said);
        if (begins) |its| {
            its.begin();
            its.release();
        }
        return .{ .call = call };
    }

    fn newNumber(self: *Fetches) u64 {
        self.lock();
        defer self.unlock();
        self.last += 1;
        return self.last;
    }

    /// How `copy`'s body crosses; `upload` has what does not go with the request.
    fn bodyOf(self: *Fetches, copy: *InternalRequest, number: u64, upload: *?*Outgoing) Allocator.Error!WireRequest.WireBody {
        const body = switch (copy.body orelse return .none) {
            .body => |body| body,
            .bytes => |bytes| return .{ .whole = bytes },
        };
        const sayer: Outgoing.Sayer = .{ .context = self, .number = number, .say = sayRequest, .over = requestSaid };
        if (body.upload_relay) |relay| {
            upload.* = try .create(self.allocator, relay, sayer);
            body.upload_relay = null;
            return .stream;
        }
        const bytes = body.getBytes();
        if (bytes.len <= away_fetch.piece) return .{ .whole = bytes };
        const relay = try BodyRelay.create(self.allocator);
        // The writer's reference: all is written.
        defer relay.release();
        errdefer relay.release();
        if (!relay.write(bytes)) return error.OutOfMemory;
        relay.close();
        upload.* = try .create(self.allocator, relay, sayer);
        return .{ .parts = bytes.len };
    }

    /// The fetching side has given up on a call (`Call.asked_elsewhere`).
    const GivenUp = struct {
        fetches: *Fetches,
        number: u64,
        /// (The last one to let go of the call may be later than `fetches`.)
        allocator: Allocator,

        fn run(context: *anyopaque) void {
            const self: *GivenUp = @ptrCast(@alignCast(context));
            const fetches = self.fetches;
            const number = self.number;
            self.allocator.destroy(self);
            const asked = asked: {
                fetches.lock();
                defer fetches.unlock();
                break :asked (fetches.asks.fetchSwapRemove(number) orelse return).value;
            };
            if (asked.upload) |upload| {
                upload.cancel();
                upload.release();
            }
            if (asked.body) |body| body.release();
            fetches.channel.tell(.{ .fetch_cancelled = .{ .asks = true, .number = number } });
            // (It is the caller's still.)
            if (asked.call) |call| call.release();
        }

        fn drop(context: *anyopaque) void {
            const self: *GivenUp = @ptrCast(@alignCast(context));
            self.allocator.destroy(self);
        }
    };

    fn sayRequest(context: *anyopaque, number: u64, bytes: []const u8, end: BodyRelay.End) void {
        const self: *Fetches = @ptrCast(@alignCast(context));
        self.channel.tell(.{ .body = .{ .of = .{ .asks = true, .number = number }, .bytes = bytes, .end = end } });
    }

    fn requestSaid(context: *anyopaque, number: u64) void {
        const self: *Fetches = @ptrCast(@alignCast(context));
        const upload = upload: {
            self.lock();
            defer self.unlock();
            const asked = self.asks.getPtr(number) orelse return;
            defer self.endAsked(number);
            defer asked.upload = null;
            break :upload asked.upload;
        };
        if (upload) |its| its.release();
    }

    /// Locked: nothing more is said of the fetch.
    fn endAsked(self: *Fetches, number: u64) void {
        if (self.asks.getPtr(number)) |asked| if (asked.isDone()) {
            _ = self.asks.swapRemove(number);
        };
    }

    fn endServed(self: *Fetches, number: u64) void {
        if (self.serves.getPtr(number)) |served| if (served.isDone()) {
            _ = self.serves.swapRemove(number);
        };
    }

    // -- Hearing: the channel's thread

    /// How the fetch `number` ended.
    pub fn answered(self: *Fetches, number: u64, reserved: ?*const messages.ReservedFacts, said: *const WireAnswer) Allocator.Error!void {
        const value: Call.Answer = switch (said.*) {
            .fallback => .fallback,
            .timing_info => |timing| .{ .timing_info = timing },
            .network_error => .network_error,
            .response => |*its| response: {
                const response = try its.head.make(self.allocator);
                errdefer response.deinit();
                const relay = if (its.has_body) try Incoming.createRelay(self.allocator, .{ .context = self, .number = number, .taken = answerTaken, .cancelled = answerCancelled }) else null;
                break :response .{ .response = .{ .response = response, .body = relay } };
            },
        };
        const relay = if (value == .response) value.response.body else null;
        const call = call: {
            self.lock();
            defer self.unlock();
            const asked = self.asks.getPtr(number) orelse break :call null;
            if (reserved) |facts| self.channel.noteReserved(asked.reserved, facts) catch |err| {
                service_worker_fetch.freeAnswer(value);
                if (relay) |its| its.release();
                return err;
            };
            asked.body = relay;
            const call = asked.call;
            asked.call = null;
            self.endAsked(number);
            break :call call;
        } orelse {
            // It was given up on meanwhile.
            service_worker_fetch.freeAnswer(value);
            if (relay) |its| its.release();
            return;
        };
        call.answer(value);
        call.release();
    }

    /// The network races the fetch event of the fetch `number`.
    pub fn races(self: *Fetches, number: u64) void {
        self.lock();
        defer self.unlock();
        const asked = self.asks.getPtr(number) orelse return;
        if (asked.call) |call| call.race();
    }

    fn answerTaken(context: *anyopaque, number: u64, bytes: u64) void {
        const self: *Fetches = @ptrCast(@alignCast(context));
        self.channel.tell(.{ .body_taken = .{ .of = .{ .asks = true, .number = number }, .bytes = bytes } });
    }

    fn answerCancelled(context: *anyopaque, number: u64) void {
        const self: *Fetches = @ptrCast(@alignCast(context));
        const body = body: {
            self.lock();
            defer self.unlock();
            const asked = self.asks.getPtr(number) orelse break :body null;
            defer self.endAsked(number);
            defer asked.body = null;
            break :body asked.body;
        };
        self.channel.tell(.{ .fetch_cancelled = .{ .asks = true, .number = number } });
        if (body) |its| its.release();
    }

    // -- Both ways

    /// A piece of a body: the answer's for whoever asked, the request's for whoever serves.
    pub fn heardPiece(self: *Fetches, manager: *Manager, said: *const messages.Piece) Allocator.Error!void {
        const number = said.of.number;
        const ready = ready: {
            self.lock();
            defer self.unlock();
            const writer: *?*BodyRelay = if (said.of.asks)
                &(self.asks.getPtr(number) orelse return).body
            else writer: {
                const served = self.serves.getPtr(number) orelse return;
                if (served.whole) |*whole| {
                    try whole.bytes.appendSlice(self.allocator, said.bytes);
                    if (said.end == .open) break :ready null;
                    defer served.whole = null;
                    break :ready served.whole;
                }
                break :writer &served.upload;
            };
            const relay = writer.* orelse return;
            if (said.bytes.len != 0) _ = relay.write(said.bytes);
            switch (said.end) {
                .open => return,
                .closed => relay.close(),
                .errored => relay.fail(),
            }
            writer.* = null;
            relay.release();
            return if (said.of.asks) self.endAsked(number) else self.endServed(number);
        };
        self.channel.tell(.{ .body_taken = .{ .of = said.of, .bytes = said.bytes.len } });
        var whole = ready orelse return;
        defer whole.bytes.deinit(self.allocator);
        if (said.end == .errored) {
            // Its event is not fired, and is over (fetch_event.fire).
            whole.dispatch.call.answer(.network_error);
            whole.dispatch.call.abandon();
        } else WireRequest.giveBody(whole.dispatch.request, whole.bytes.items) catch |err| {
            whole.dispatch.destroy();
            return err;
        };
        manager.giveHere(whole.worker, .{ .fetch = .{ .dispatch = whole.dispatch, .generation = whole.generation } });
    }

    /// The other end has read `bytes` more of a body that goes from here.
    pub fn heardTaken(self: *Fetches, of: FetchName, bytes: u64) void {
        const outgoing = outgoing: {
            self.lock();
            defer self.unlock();
            const its = (if (of.asks) (self.asks.getPtr(of.number) orelse return).upload else (self.serves.getPtr(of.number) orelse return).body) orelse return;
            break :outgoing its.retain();
        };
        defer outgoing.release();
        outgoing.taken(bytes);
    }

    /// Whoever serves wants no more of the request's body; or whoever asked has given up on the fetch, or wants no more of its answer's.
    pub fn heardCancel(self: *Fetches, manager: *Manager, of: FetchName) void {
        if (!of.asks) {
            var served = served: {
                self.lock();
                defer self.unlock();
                break :served (self.serves.fetchSwapRemove(of.number) orelse return).value;
            };
            const waiting = served.whole;
            served.whole = null;
            self.letGo(&served);
            // Its event is not fired, and is over (fetch_event.fire).
            if (waiting) |whole| {
                var bytes = whole.bytes;
                bytes.deinit(self.allocator);
                manager.giveHere(whole.worker, .{ .fetch = .{ .dispatch = whole.dispatch, .generation = whole.generation } });
            }
            return;
        }
        const upload = upload: {
            self.lock();
            defer self.unlock();
            const asked = self.asks.getPtr(of.number) orelse return;
            defer self.endAsked(of.number);
            defer asked.upload = null;
            break :upload asked.upload orelse return;
        };
        upload.cancel();
        upload.release();
    }

    // ------------------------------------------------------------------
    // Serving: a service worker of this process
    // ------------------------------------------------------------------

    fn letGo(self: *Fetches, served: *Served) void {
        if (served.call) |call| {
            call.abandon();
            call.release();
        }
        if (served.upload) |upload| {
            upload.fail();
            upload.release();
        }
        if (served.body) |body| {
            body.cancel();
            body.release();
        }
        if (served.whole) |*whole| {
            whole.bytes.deinit(self.allocator);
            whole.dispatch.destroy();
        }
    }

    /// `Host.dispatch_fetch`, for a fetch of another process: its event is fired here, now or once its request is here whole.
    pub fn serve(self: *Fetches, manager: *Manager, said: *const @FieldType(messages.ToProcess, "fetch")) Allocator.Error!void {
        const allocator = self.allocator;
        const number = said.number;
        const answering = try allocator.create(Answering);
        errdefer allocator.destroy(answering);
        answering.* = .{ .fetches = self, .number = number, .allocator = allocator };
        const call = try Call.create(allocator);
        errdefer allocator.destroy(call);
        const request = try said.request.make(allocator);
        errdefer request.deinit();
        var upload: ?*BodyRelay = null;
        // (The reader's end is the request's.)
        errdefer if (upload) |its| its.release();
        switch (said.request.body) {
            .none, .parts => {},
            .whole => |bytes| try WireRequest.giveBody(request, bytes),
            .stream => {
                upload = try Incoming.createRelay(allocator, .{ .context = self, .number = number, .taken = requestTaken, .cancelled = requestCancelled });
                WireRequest.giveStream(request, upload.?) catch |err| {
                    upload.?.release();
                    return err;
                };
            },
        }
        var facts: Manager.FetchEventFacts = .{
            .worker_id = said.worker,
            .registration_id = said.registration,
            .soft_update = said.soft_update,
            .client_id = said.client_id,
            .resulting_client_id = said.resulting_client_id,
            .blocked = 0,
            .race = false,
            .preload_header = if (said.preload_header) |value| try allocator.dupe(u8, value) else null,
        };
        errdefer if (facts.preload_header) |value| allocator.free(value);
        const waits = said.request.body == .parts;
        {
            self.lock();
            defer self.unlock();
            try self.serves.putNoClobber(allocator, number, .{ .call = call, .upload = upload, .whole = null });
        }
        errdefer {
            self.lock();
            defer self.unlock();
            _ = self.serves.swapRemove(number);
        }
        const dispatch = try FetchDispatch.create(allocator, call, request, &facts, said.replaces_client_id, said.timing_start);
        call.asker_elsewhere = .{ .context = answering, .answered = Answering.answered, .drop = Answering.drop };
        if (!waits) return manager.giveHere(said.worker, .{ .fetch = .{ .dispatch = dispatch, .generation = said.generation } });
        self.lock();
        defer self.unlock();
        // (This thread alone takes it out before it is answered.)
        self.serves.getPtr(number).?.whole = .{ .dispatch = dispatch, .worker = said.worker, .generation = said.generation };
    }

    fn requestTaken(context: *anyopaque, number: u64, bytes: u64) void {
        const self: *Fetches = @ptrCast(@alignCast(context));
        self.channel.tell(.{ .body_taken = .{ .of = .{ .asks = false, .number = number }, .bytes = bytes } });
    }

    fn requestCancelled(context: *anyopaque, number: u64) void {
        const self: *Fetches = @ptrCast(@alignCast(context));
        const upload = upload: {
            self.lock();
            defer self.unlock();
            const served = self.serves.getPtr(number) orelse break :upload null;
            defer self.endServed(number);
            defer served.upload = null;
            break :upload served.upload;
        };
        self.channel.tell(.{ .fetch_cancelled = .{ .asks = false, .number = number } });
        if (upload) |its| its.release();
    }

    /// What the worker answers goes to whoever asked (`Call.asker_elsewhere`).
    const Answering = struct {
        fetches: *Fetches,
        number: u64,
        /// (As `GivenUp.allocator`.)
        allocator: Allocator,

        fn answered(context: *anyopaque, value: Call.Answer) void {
            const self: *Answering = @ptrCast(@alignCast(context));
            const fetches = self.fetches;
            const number = self.number;
            self.allocator.destroy(self);
            fetches.answerWith(number, value) catch {
                log.err("no memory for a service worker's answer", .{});
                fetches.channel.channel.close();
            };
        }

        fn drop(context: *anyopaque) void {
            const self: *Answering = @ptrCast(@alignCast(context));
            self.allocator.destroy(self);
        }
    };

    /// `value` is taken.
    fn answerWith(self: *Fetches, number: u64, value: Call.Answer) Allocator.Error!void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const response = if (value == .response) value.response.response else null;
        defer if (response) |its| its.deinit();
        var relay = if (value == .response) value.response.body else null;
        // (Until it is an `Outgoing`'s.)
        defer if (relay) |its| {
            its.cancel();
            its.release();
        };
        const answer: WireAnswer = switch (value) {
            .fallback => .fallback,
            .timing_info => |timing| .{ .timing_info = timing },
            .network_error => .network_error,
            .response => .{ .response = .{ .head = try .of(arena.allocator(), response.?), .has_body = relay != null } },
        };
        var said = try ipc.wire.encode(arena.allocator(), messages.FromProcess, .{ .fetch_answer = .{ .number = number, .answer = answer } });
        const is_too_long = said.len > self.longest;
        if (is_too_long) said = try ipc.wire.encode(arena.allocator(), messages.FromProcess, .{ .fetch_answer = .{ .number = number, .answer = .network_error } });
        const body: ?*Outgoing = if (relay == null or is_too_long) null else try .create(self.allocator, relay.?, .{ .context = self, .number = number, .say = sayAnswer, .over = answerSaid });
        // One for `serves`, and one for here.
        if (body) |its| {
            relay = null;
            _ = its.retain();
        }
        defer if (body) |its| its.release();
        const call = call: {
            self.lock();
            defer self.unlock();
            const served = self.serves.getPtr(number) orelse break :call null;
            served.body = body;
            const call = served.call;
            served.call = null;
            self.endServed(number);
            break :call call;
        } orelse {
            // Whoever asked has given up on it.
            if (body) |its| {
                its.cancel();
                its.release();
            }
            return;
        };
        call.release();
        self.channel.send(said);
        if (body) |its| its.begin();
    }

    fn sayAnswer(context: *anyopaque, number: u64, bytes: []const u8, end: BodyRelay.End) void {
        const self: *Fetches = @ptrCast(@alignCast(context));
        self.channel.tell(.{ .body = .{ .of = .{ .asks = false, .number = number }, .bytes = bytes, .end = end } });
    }

    fn answerSaid(context: *anyopaque, number: u64) void {
        const self: *Fetches = @ptrCast(@alignCast(context));
        const body = body: {
            self.lock();
            defer self.unlock();
            const served = self.serves.getPtr(number) orelse return;
            defer self.endServed(number);
            defer served.body = null;
            break :body served.body;
        };
        if (body) |its| its.release();
    }
};
