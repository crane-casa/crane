//! A service that a page's process asks and the browser answers later (GitHub #691): a
//! cache, a database. `Channel.call` is for a script that stands still until the answer is
//! there; here nobody waits, and questions and answers may be longer than a message.
//!
//! The page's end (`Asker`) numbers its questions; the browser's (`Answerer`) looks each
//! number up in what this one process has said, and in nothing that others share.
//!
//! - A question is heard in the order asked, with the notes between them.
//! - The answers are heard in the order GIVEN: a long one holds up those behind it, as the
//!   tasks of one thread do in one process.
//! - What is longer than `piece` goes in pieces of that. The browser says no more than
//!   `ahead` of them past what the page has read (`taken`), so an answer of any length
//!   is never "a page's process that does not read" (`Channel.most_waiting`), and what
//!   others are told in between goes on.
//!
//! The browser's end never waits: `asked` runs on the thread that reads all that its page's
//! process says. It hands the question on, and `answer` is said from any thread.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const wire = @import("wire.zig");
const channel_mod = @import("channel.zig");
const Channel = channel_mod.Channel;
const Message = channel_mod.Message;
const Service = channel_mod.Service;

const log = std.log.scoped(.ipc);

/// The page's number for a question.
pub const Id = u64;

/// How many bytes of a value one message has at most.
pub const piece: usize = 4 << 20;
/// How many pieces the browser says that the page has not read.
const ahead = 4;
/// The longest question: one whose body is a quarter of all memory is the browser's end, and
/// not its page's alone. `Asker.ask` refuses a longer one before anything is said.
pub const most_asked: usize = 2 << 30;

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

/// A `T` that came from the other process, with the memory that it stands in.
pub fn Received(comptime T: type) type {
    return struct {
        value: T,
        allocator: Allocator,
        /// OWNED.
        bytes: []u8,
        arena: std.heap.ArenaAllocator.State,

        const Self = @This();

        /// `bytes` (taken where it succeeds) as a `T`.
        fn of(allocator: Allocator, bytes: []u8) wire.Error!Self {
            var arena: std.heap.ArenaAllocator = .init(allocator);
            errdefer arena.deinit();
            const value = try wire.decodeIn(bytes, arena.allocator(), T);
            return .{ .value = value, .allocator = allocator, .bytes = bytes, .arena = arena.state };
        }

        pub fn deinit(self: *Self) void {
            self.arena.promote(self.allocator).deinit();
            self.allocator.free(self.bytes);
            self.* = undefined;
        }
    };
}

fn FromPage(comptime Question: type, comptime Note: type) type {
    return union(enum) {
        ask: struct { id: Id, question: Question },
        /// Of a question that is longer than a piece.
        piece: struct { id: Id, bytes: []const u8, is_last: bool },
        /// It has read a piece of the answer that is on its way.
        taken,
        note: Note,
    };
}

fn FromBrowser(comptime Answer: type, comptime News: type) type {
    return union(enum) {
        answer: struct { id: Id, answer: Answer },
        /// Of the one answer that is on its way in pieces.
        piece: struct { id: Id, bytes: []const u8, is_last: bool },
        news: News,
    };
}

/// The pieces of one value, as they come.
const Gathered = struct {
    id: Id,
    bytes: std.ArrayList(u8) = .empty,
};

/// The page's end. `Question`, `Note`, `Answer` and `News` are plain data (wire.zig); a service
/// without notes or news has `void` there.
pub fn Asker(comptime service: Service, comptime Question: type, comptime Note: type, comptime Answer: type, comptime News: type) type {
    return struct {
        /// Thread-safe.
        allocator: Allocator,
        /// BORROWED: the process's.
        channel: *Channel,
        mutex: std.Io.Mutex = .init,
        /// Under `mutex`: who waits for an answer.
        waiting: std.AutoArrayHashMapUnmanaged(Id, *Waiting) = .empty,
        last: Id = 0,
        /// Nobody hears what is asked any more.
        is_over: bool = false,
        /// Held while a question goes in pieces: those of two would be taken for one's.
        saying: std.Io.Mutex = .init,
        /// The reading thread's.
        gathered: ?Gathered = null,
        /// Who hears what the browser says by itself. Before `channel` runs.
        hearer: ?Hearer = null,

        const Self = @This();
        const Said = FromPage(Question, Note);
        const Heard = FromBrowser(Answer, News);
        pub const Answered = Received(Answer);

        pub const Hearer = struct {
            context: *anyopaque,
            /// The reading thread: `news` is BORROWED for the call.
            heard: *const fn (context: *anyopaque, news: News) void,
        };

        /// Whoever asked: part of what waits. It is his again as `answered` is called: on the
        /// channel's reading thread, with the answer, his from there on; or with null, on any thread
        /// and as early as in `ask`: the browser's process has gone, and this one ends.
        pub const Waiting = struct {
            answered: *const fn (waiting: *Waiting, answer: ?Answered) void,
        };

        /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
        pub fn create(allocator: Allocator, channel: *Channel, hearer: ?Hearer) Allocator.Error!*Self {
            const self = try allocator.create(Self);
            self.* = .{ .allocator = allocator, .channel = channel, .hearer = hearer };
            channel.listen(service, .{ .context = self, .heard = heardOne, .over = over });
            return self;
        }

        /// Nobody asks any more.
        pub fn destroy(self: *Self) void {
            self.settleAll();
            self.waiting.deinit(self.allocator);
            if (self.gathered) |*gathered| gathered.bytes.deinit(self.allocator);
            self.allocator.destroy(self);
        }

        /// Ask `question` (BORROWED) for `waiting`, which must be there until it is answered. Any
        /// thread but the reading one. Where this fails nothing was asked, and nothing is answered.
        /// error.TooLong: `most_asked`.
        pub fn ask(self: *Self, waiting: *Waiting, question: Question) error{ OutOfMemory, TooLong }!void {
            const id = self.nextId();
            var writer: wire.Writer = .init(self.allocator);
            defer writer.deinit();
            try writer.put(Said, .{ .ask = .{ .id = id, .question = question } });
            const bytes = writer.bytes.items;
            if (bytes.len > most_asked) return error.TooLong;
            const is_heard = heard: {
                lock(&self.mutex);
                defer unlock(&self.mutex);
                if (self.is_over) break :heard false;
                try self.waiting.put(self.allocator, id, waiting);
                break :heard true;
            };
            if (!is_heard) return waiting.answered(waiting, null);
            // (Where the channel is over meanwhile, `over` answers.)
            self.send(id, bytes);
        }

        fn nextId(self: *Self) Id {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            self.last += 1;
            return self.last;
        }

        /// A question or a note, encoded, in pieces where it is long.
        fn send(self: *Self, id: Id, bytes: []const u8) void {
            if (bytes.len <= piece) {
                _ = self.channel.send(service, bytes);
                return;
            }
            lock(&self.saying);
            defer unlock(&self.saying);
            var at: usize = 0;
            while (at < bytes.len) {
                const part = bytes[at..@min(bytes.len, at + piece)];
                at += part.len;
                if (!self.channel.tell(service, Said, .{ .piece = .{ .id = id, .bytes = part, .is_last = at == bytes.len } })) return;
            }
        }

        /// Say `said` (BORROWED), which has no answer. Any thread. Where there is no memory for it, or
        /// it is longer than `most_asked`, the process is at its end: what the browser has of it is
        /// not what it has itself.
        pub fn note(self: *Self, said: Note) void {
            var writer: wire.Writer = .init(self.allocator);
            defer writer.deinit();
            writer.put(Said, .{ .note = said }) catch return self.channel.close();
            if (writer.bytes.items.len > most_asked) return self.channel.close();
            self.send(self.nextId(), writer.bytes.items);
        }

        /// `ask`, and stand still until the answer is there. Never on the reading thread. Null: the
        /// browser's process has gone.
        pub fn askAndWait(self: *Self, question: Question) error{ OutOfMemory, TooLong }!?Answered {
            const Standing = struct {
                waiting: Waiting = .{ .answered = answered },
                answer: ?Answered = null,
                done: std.atomic.Value(u32) = .init(0),

                fn answered(waiting: *Waiting, answer: ?Answered) void {
                    const standing: *@This() = @fieldParentPtr("waiting", waiting);
                    standing.answer = answer;
                    // Whoever stands may be on his way with his stack once he reads this.
                    const word = &standing.done;
                    word.store(1, .release);
                    std.Io.Threaded.global_single_threaded.io().futexWake(u32, &word.raw, 1);
                }
            };
            var standing: Standing = .{};
            try self.ask(&standing.waiting, question);
            while (standing.done.load(.acquire) == 0) {
                std.Io.Threaded.global_single_threaded.io().futexWaitTimeout(u32, &standing.done.raw, 0, .none) catch {};
            }
            return standing.answer;
        }

        fn heardOne(context: *anyopaque, _: *Channel, message: Message) wire.Error!void {
            const self: *Self = @ptrCast(@alignCast(context));
            // A piece is taken out of the message itself, and all else out of a copy that goes on
            // with it.
            {
                var none: std.heap.ArenaAllocator = .init(self.allocator);
                defer none.deinit();
                switch (try wire.tagOf(Heard, message.bytes)) {
                    .answer => {},
                    .piece => return self.takePiece(try wire.decode(message.bytes, none.allocator(), Heard)),
                    .news => {
                        const said = try wire.decode(message.bytes, none.allocator(), Heard);
                        if (self.hearer) |hearer| hearer.heard(hearer.context, said.news);
                        return;
                    },
                }
            }
            const bytes = try self.allocator.dupe(u8, message.bytes);
            try self.settle(bytes);
        }

        fn takePiece(self: *Self, said: Heard) wire.Error!void {
            const part = said.piece;
            if (self.gathered == null) self.gathered = .{ .id = part.id };
            const gathered = &self.gathered.?;
            if (gathered.id != part.id) return error.Malformed;
            try gathered.bytes.appendSlice(self.allocator, part.bytes);
            _ = self.channel.tell(service, Said, .taken);
            if (!part.is_last) return;
            const bytes = try gathered.bytes.toOwnedSlice(self.allocator);
            self.gathered = null;
            try self.settle(bytes);
        }

        /// `bytes`, taken: an answer, whole.
        fn settle(self: *Self, bytes: []u8) wire.Error!void {
            var said = Received(Heard).of(self.allocator, bytes) catch |err| {
                self.allocator.free(bytes);
                return err;
            };
            if (said.value != .answer) {
                said.deinit();
                return error.Malformed;
            }
            const waiting = waiting: {
                lock(&self.mutex);
                defer unlock(&self.mutex);
                break :waiting (self.waiting.fetchSwapRemove(said.value.answer.id) orelse {
                    said.deinit();
                    return error.Malformed;
                }).value;
            };
            waiting.answered(waiting, .{ .value = said.value.answer.answer, .allocator = said.allocator, .bytes = said.bytes, .arena = said.arena });
        }

        fn over(context: *anyopaque, _: *Channel) void {
            const self: *Self = @ptrCast(@alignCast(context));
            self.settleAll();
        }

        fn settleAll(self: *Self) void {
            var left: std.AutoArrayHashMapUnmanaged(Id, *Waiting) = .empty;
            defer left.deinit(self.allocator);
            {
                lock(&self.mutex);
                defer unlock(&self.mutex);
                self.is_over = true;
                std.mem.swap(@TypeOf(left), &left, &self.waiting);
            }
            for (left.values()) |waiting| waiting.answered(waiting, null);
        }
    };
}

/// The browser's end, one for each page's process. Counted: whoever answers later has a
/// reference.
pub fn Answerer(comptime service: Service, comptime Question: type, comptime Note: type, comptime Answer: type, comptime News: type) type {
    return struct {
        /// Thread-safe.
        allocator: Allocator,
        refs: std.atomic.Value(u32) = .init(1),
        channel: *Channel,
        hears: Hears,
        mutex: std.Io.Mutex = .init,
        /// Under `mutex`: the answer that is on its way in pieces, and those behind it.
        current: ?Going = null,
        behind: std.Deque(Going) = .empty,
        /// How many pieces the page's process has not read.
        untaken: u32 = 0,
        is_over: bool = false,
        /// The reading thread's.
        gathered: ?Gathered = null,

        const Self = @This();
        const Heard = FromPage(Question, Note);
        const Said = FromBrowser(Answer, News);
        pub const Asked = Received(Question);
        pub const Noted = Received(Note);

        pub const Hears = struct {
            context: *anyopaque,
            /// A question, the hearer's from here on. On the thread that reads all that the process
            /// says: it does not wait. `error.Malformed`: no such process asks that, and it is ended;
            /// `question` has then been let go.
            asked: *const fn (context: *anyopaque, id: Id, question: Asked) wire.Error!void,
            /// A note, as `asked`.
            noted: ?*const fn (context: *anyopaque, note: Noted) wire.Error!void = null,
        };

        const Going = struct {
            id: Id,
            /// OWNED: the message.
            bytes: []u8,
            at: usize = 0,
        };

        /// Before `channel` runs.
        pub fn create(allocator: Allocator, channel: *Channel, hears: Hears) Allocator.Error!*Self {
            const self = try allocator.create(Self);
            self.* = .{ .allocator = allocator, .channel = channel.retain(), .hears = hears };
            channel.listen(service, .{ .context = self, .heard = heardOne, .over = over });
            return self;
        }

        pub fn retain(self: *Self) *Self {
            _ = self.refs.fetchAdd(1, .monotonic);
            return self;
        }

        pub fn release(self: *Self) void {
            if (self.refs.fetchSub(1, .acq_rel) != 1) return;
            self.dropAnswers();
            self.behind.deinit(self.allocator);
            if (self.gathered) |*gathered| gathered.bytes.deinit(self.allocator);
            self.channel.release();
            self.allocator.destroy(self);
        }

        /// Answer question `id`, once. Any thread. `value` is BORROWED.
        pub fn answer(self: *Self, id: Id, value: Answer) void {
            var writer: wire.Writer = .init(self.allocator);
            defer writer.deinit();
            writer.put(Said, .{ .answer = .{ .id = id, .answer = value } }) catch return self.cutOff();
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (self.is_over) return;
            if (self.current == null and self.behind.len == 0 and writer.bytes.items.len <= piece) {
                _ = self.channel.send(service, writer.bytes.items);
                return;
            }
            const bytes = writer.bytes.toOwnedSlice(self.allocator) catch return self.cutOff();
            self.behind.pushBack(self.allocator, .{ .id = id, .bytes = bytes }) catch {
                self.allocator.free(bytes);
                return self.cutOff();
            };
            self.goOn();
        }

        /// Say `news`, which nobody asked for. Any thread. It does not wait for the answers before it.
        pub fn tell(self: *Self, news: News) void {
            _ = self.channel.tell(service, Said, .{ .news = news });
        }

        /// What was asked or noted is what no such process says, found out behind `asked`. Any thread.
        pub fn refuse(self: *Self) void {
            self.channel.refuseMessage(service);
        }

        /// No memory for an answer: a page whose promise never settles has no way on, and one
        /// that hears a wrong answer is worse.
        fn cutOff(self: *Self) void {
            log.err("no memory to answer a page's process: it is cut off", .{});
            self.channel.close();
        }

        /// `mutex` held: what may be said now.
        fn goOn(self: *Self) void {
            while (true) {
                if (self.current == null) self.current = self.behind.popFront() orelse return;
                const its = &self.current.?;
                if (its.at == 0 and its.bytes.len <= piece) {
                    _ = self.channel.send(service, its.bytes);
                } else while (its.at < its.bytes.len) {
                    if (self.untaken == ahead) return;
                    const part = its.bytes[its.at..@min(its.bytes.len, its.at + piece)];
                    its.at += part.len;
                    self.untaken += 1;
                    if (!self.channel.tell(service, Said, .{ .piece = .{ .id = its.id, .bytes = part, .is_last = its.at == its.bytes.len } })) return;
                }
                self.allocator.free(its.bytes);
                self.current = null;
            }
        }

        fn dropAnswers(self: *Self) void {
            if (self.current) |its| self.allocator.free(its.bytes);
            self.current = null;
            while (self.behind.popFront()) |its| self.allocator.free(its.bytes);
        }

        fn heardOne(context: *anyopaque, _: *Channel, message: Message) wire.Error!void {
            const self: *Self = @ptrCast(@alignCast(context));
            if (message.call != null) return error.Malformed;
            {
                var none: std.heap.ArenaAllocator = .init(self.allocator);
                defer none.deinit();
                switch (try wire.tagOf(Heard, message.bytes)) {
                    .ask, .note => {},
                    .piece => return self.takePiece(try wire.decode(message.bytes, none.allocator(), Heard)),
                    .taken => {
                        _ = try wire.decode(message.bytes, none.allocator(), Heard);
                        lock(&self.mutex);
                        defer unlock(&self.mutex);
                        if (self.untaken == 0) return error.Malformed;
                        self.untaken -= 1;
                        return self.goOn();
                    },
                }
            }
            try self.heardWhole(try self.allocator.dupe(u8, message.bytes));
        }

        fn takePiece(self: *Self, said: Heard) wire.Error!void {
            const part = said.piece;
            if (self.gathered == null) self.gathered = .{ .id = part.id };
            const gathered = &self.gathered.?;
            // One question after the other.
            if (gathered.id != part.id or gathered.bytes.items.len + part.bytes.len > most_asked) return error.Malformed;
            // It grows with what has come, never with what is only said.
            try gathered.bytes.appendSlice(self.allocator, part.bytes);
            if (!part.is_last) return;
            const bytes = try gathered.bytes.toOwnedSlice(self.allocator);
            self.gathered = null;
            try self.heardWhole(bytes);
        }

        /// `bytes`, taken: a question or a note, whole.
        fn heardWhole(self: *Self, bytes: []u8) wire.Error!void {
            var said = Received(Heard).of(self.allocator, bytes) catch |err| {
                self.allocator.free(bytes);
                return err;
            };
            switch (said.value) {
                .ask => |its| return self.hears.asked(self.hears.context, its.id, .{ .value = its.question, .allocator = said.allocator, .bytes = said.bytes, .arena = said.arena }),
                .note => |note| if (self.hears.noted) |noted| return noted(self.hears.context, .{ .value = note, .allocator = said.allocator, .bytes = said.bytes, .arena = said.arena }),
                .piece, .taken => {},
            }
            said.deinit();
            return error.Malformed;
        }

        fn over(context: *anyopaque, _: *Channel) void {
            const self: *Self = @ptrCast(@alignCast(context));
            lock(&self.mutex);
            defer unlock(&self.mutex);
            self.is_over = true;
            self.dropAnswers();
        }
    };
}

// ============================================================================
// Tests: both ends in one process, each on a thread of its own
// ============================================================================

const testing = std.testing;
const platform = @import("platform");

const TestQuestion = union(enum) { reversed: []u8, sum: []const u32 };
const TestAnswer = union(enum) { text: []u8, number: u64 };
const TestAsker = Asker(.cache_storage, TestQuestion, u32, TestAnswer, []const u8);
const TestAnswerer = Answerer(.cache_storage, TestQuestion, u32, TestAnswer, []const u8);

/// The two ends; the browser's answers on a thread of its own, or once it is let.
const Two = struct {
    browser: *Channel,
    page: *Channel,
    asker: *TestAsker,
    answerer: *TestAnswerer,
    threads: [2]std.Thread = undefined,
    mutex: std.Io.Mutex = .init,
    held: std.ArrayList(struct { id: Id, question: TestAnswerer.Asked }) = .empty,
    holds: std.atomic.Value(bool) = .init(false),
    notes: std.atomic.Value(u32) = .init(0),
    news: std.atomic.Value(u32) = .init(0),

    fn start(self: *Two) !void {
        const ends = try platform.newPageChannelPair();
        self.* = .{ .browser = undefined, .page = undefined, .asker = undefined, .answerer = undefined };
        self.browser = try .create(testing.allocator, ends[0], .browser);
        self.page = try .create(testing.allocator, ends[1], .page);
        self.answerer = try .create(testing.allocator, self.browser, .{ .context = self, .asked = asked, .noted = noted });
        self.asker = try .create(testing.allocator, self.page, .{ .context = self, .heard = heardNews });
        for (&self.threads, [_]*Channel{ self.browser, self.page }) |*thread, channel| thread.* = try .spawn(.{}, Channel.run, .{channel});
    }

    fn stop(self: *Two) void {
        self.page.close();
        for (self.threads) |thread| thread.join();
        for (self.held.items) |*one| one.question.deinit();
        self.held.deinit(testing.allocator);
        self.answerer.release();
        self.browser.release();
        self.asker.destroy();
        self.page.release();
    }

    fn asked(context: *anyopaque, id: Id, question: TestAnswerer.Asked) wire.Error!void {
        const self: *Two = @ptrCast(@alignCast(context));
        var its = question;
        if (its.value == .sum and its.value.sum.len == 0) {
            its.deinit();
            return error.Malformed;
        }
        if (self.holds.load(.acquire)) {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            return self.held.append(testing.allocator, .{ .id = id, .question = its });
        }
        self.answerOne(id, &its);
    }

    fn answerOne(self: *Two, id: Id, question: *TestAnswerer.Asked) void {
        defer question.deinit();
        switch (question.value) {
            .reversed => |text| {
                std.mem.reverse(u8, text);
                self.answerer.answer(id, .{ .text = text });
            },
            .sum => |numbers| {
                var sum: u64 = 0;
                for (numbers) |number| sum += number;
                self.answerer.answer(id, .{ .number = sum });
            },
        }
    }

    fn noted(context: *anyopaque, note: TestAnswerer.Noted) wire.Error!void {
        const self: *Two = @ptrCast(@alignCast(context));
        var its = note;
        defer its.deinit();
        _ = self.notes.fetchAdd(its.value, .release);
    }

    fn heardNews(context: *anyopaque, news: []const u8) void {
        const self: *Two = @ptrCast(@alignCast(context));
        _ = self.news.fetchAdd(@intCast(news.len), .release);
    }
};

/// Asks, and keeps the places in which the answers came.
const Kept = struct {
    waiting: TestAsker.Waiting = .{ .answered = answered },
    order: *std.atomic.Value(u32),
    place: std.atomic.Value(u32) = .init(0),
    answer: ?TestAsker.Answered = null,

    fn answered(waiting: *TestAsker.Waiting, answer: ?TestAsker.Answered) void {
        const self: *Kept = @fieldParentPtr("waiting", waiting);
        self.answer = answer;
        const place = self.order.fetchAdd(1, .acq_rel) + 1;
        self.place.store(place, .release);
    }

    fn wait(self: *Kept) void {
        // (The test program ends a test that hangs.)
        while (self.place.load(.acquire) == 0) std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
};

test "a question is answered, however long the two are, and the answers come in the order given" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    var small = "abc".*;
    var answer = (try two.asker.askAndWait(.{ .reversed = &small })).?;
    try testing.expectEqualStrings("cba", answer.value.text);
    answer.deinit();

    // Ten pieces and a bit, both ways.
    const long = try testing.allocator.alloc(u8, 10 * piece + 12_345);
    defer testing.allocator.free(long);
    for (long, 0..) |*byte, i| byte.* = @truncate(i *% 31 +% i / 251);
    var order: std.atomic.Value(u32) = .init(0);
    var first: Kept = .{ .order = &order };
    var second: Kept = .{ .order = &order };
    two.asker.note(7);
    try two.asker.ask(&first.waiting, .{ .reversed = long });
    try two.asker.ask(&second.waiting, .{ .sum = &.{ 1, 2, 3 } });
    second.wait();
    defer first.answer.?.deinit();
    defer second.answer.?.deinit();
    try testing.expectEqual(1, first.place.load(.acquire));
    try testing.expectEqual(2, second.place.load(.acquire));
    try testing.expectEqual(6, second.answer.?.value.number);
    try testing.expectEqual(7, two.notes.load(.acquire));
    const back = first.answer.?.value.text;
    try testing.expectEqual(long.len, back.len);
    std.mem.reverse(u8, back);
    try testing.expect(std.mem.eql(u8, long, back));
}

test "the browser says what nobody asked for" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    two.answerer.tell("news");
    while (two.news.load(.acquire) != 4) std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
}

test "whoever waits as the browser goes hears that nobody answers, and so does he who asks after it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    two.holds.store(true, .release);
    var order: std.atomic.Value(u32) = .init(0);
    var kept: Kept = .{ .order = &order };
    var text = "x".*;
    try two.asker.ask(&kept.waiting, .{ .reversed = &text });
    two.browser.close();
    kept.wait();
    try testing.expect(kept.answer == null);
    try testing.expect((try two.asker.askAndWait(.{ .reversed = &text })) == null);
}

test "a process that asks what nobody asks is over, and what it had asked is let go" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    // Pieces of two questions in each other, and one that is taken for none.
    const Said = FromPage(TestQuestion, u32);
    try testing.expect(two.page.tell(.cache_storage, Said, .{ .piece = .{ .id = 1, .bytes = "ab", .is_last = false } }));
    var answer = (try two.asker.askAndWait(.{ .sum = &.{4} })).?;
    defer answer.deinit();
    try testing.expectEqual(4, answer.value.number);
    _ = two.page.tell(.cache_storage, Said, .{ .piece = .{ .id = 2, .bytes = "ab", .is_last = false } });
    try testing.expect((try two.asker.askAndWait(.{ .sum = &.{4} })) == null);
    try testing.expectEqual(.malformed, two.browser.ended.load(.acquire));
}

test "asking and answering leave nothing behind wherever memory runs out" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: Allocator) !void {
            var numbers = [_]u32{ 1, 2, 3 };
            const bytes = try wire.encode(allocator, FromPage(TestQuestion, u32), .{ .ask = .{ .id = 1, .question = .{ .sum = &numbers } } });
            var said = Received(FromPage(TestQuestion, u32)).of(allocator, bytes) catch |err| {
                allocator.free(bytes);
                return err;
            };
            defer said.deinit();
            try testing.expectEqualSlices(u32, &numbers, said.value.ask.question.sum);
        }
    }.run, .{});
}
