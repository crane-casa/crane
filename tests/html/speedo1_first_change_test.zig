//! What the user agent's style sheets ask of a document that changes (dom/style/invalidation.zig, `UserAgent`) is the process's: two Browsers on two threads
//! make the first change of their pages at once, one of them makes it, and each page's own sheets stay that page's. The page that is done first goes, and the
//! other's changes are read as before.
//!
//! Each Browser allocates from a DebugAllocator of its own, which fails the test on a leak (std.testing.allocator's lock would make the two take turns).
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const give_up = @import("give_up");
const ua_sheet = dom.style.ua_sheet;

const page_url = "https://speedo1.test/page.html";
const rounds = 4;

const Shared = struct {
    arrived: std.atomic.Value(u32) = .init(0),

    fn meet(self: *Shared, point: u32) !void {
        _ = self.arrived.fetchAdd(1, .acq_rel);
        const waiting: give_up.Deadline = .default();
        while (self.arrived.load(.acquire) < 2 * point) {
            if (!waiting.on("the other Browser")) return error.TheOtherBrowserNeverArrived;
            std.atomic.spinLoopHint();
        }
    }
};

const Side = struct {
    shared: *Shared,
    /// The page's sheet, and what the two changes of the page make of `#to`: a class behind which the page's own rule is, and an attribute that the user
    /// agent's sheet has one for (`dialog:not([open])`).
    html: []const u8,
    want: []const u8,
    /// This Browser goes when the first round is over.
    first_to_go: bool,
    failure: ?anyerror = null,
    debug_allocator: @import("root").poisoning.DebugAllocator(.{ .stack_trace_frames = 0 }) = .init,

    const change =
        \\(() => {
        \\  const at = document.getElementById('at'), to = document.getElementById('to'), dialog = document.querySelector('dialog');
        \\  const said = () => getComputedStyle(to).color + ' ' + getComputedStyle(dialog).display;
        \\  const all = [said()];
        \\  at.className = 'one'; dialog.setAttribute('open', ''); all.push(said());
        \\  at.className = 'two'; dialog.removeAttribute('open'); all.push(said());
        \\  return all.join(', ');
        \\})()
    ;

    fn run(self: *Side) void {
        self.steps() catch |err| {
            self.failure = err;
            _ = self.shared.arrived.fetchAdd(1000, .acq_rel);
        };
        if (self.debug_allocator.deinit() == .leak and self.failure == null) self.failure = error.Leaked;
    }

    fn steps(self: *Side) !void {
        const allocator = self.debug_allocator.allocator();
        const browser = try browser_mod.Browser.init(allocator, .{ .snapshot_path = "" });
        defer browser.deinit();
        for (0..rounds) |round| {
            try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
            const context = browser.current_context orelse return error.NoPage;
            try context.loadHTML(self.html, .{ .base_url = page_url });
            // Both have a page whose styles nobody has read, and then they do at once.
            if (round == 0) try self.shared.meet(1);
            const said = try context.evaluateScriptToString(change, allocator);
            defer allocator.free(said);
            if (!std.mem.eql(u8, self.want, said)) {
                std.log.err("wanted {s}, got {s}", .{ self.want, said });
                return error.AnotherStyle;
            }
            if (self.first_to_go) return;
        }
    }
};

fn page(comptime one: []const u8, comptime two: []const u8) []const u8 {
    return "<!doctype html><style>p { color: rgb(1, 1, 1) } .one ~ p { color: " ++ one ++ " } .two ~ p { color: " ++ two ++ " }</style><div id=at></div><p id=to>text</p><dialog>words</dialog>";
}

test "two Browsers whose pages change for the first time at once each have the styles of their own sheets and the user agent's" {
    // As in a process that has started and none of whose Browsers has asked yet.
    ua_sheet.release();
    ua_sheet.expect();
    var shared: Shared = .{};
    var sides = [_]Side{
        .{ .shared = &shared, .html = comptime page("rgb(2, 0, 0)", "rgb(3, 0, 0)"), .want = "rgb(1, 1, 1) none, rgb(2, 0, 0) block, rgb(3, 0, 0) none", .first_to_go = true },
        .{ .shared = &shared, .html = comptime page("rgb(0, 5, 0)", "rgb(0, 6, 0)"), .want = "rgb(1, 1, 1) none, rgb(0, 5, 0) block, rgb(0, 6, 0) none", .first_to_go = false },
    };
    var threads: [2]std.Thread = undefined;
    for (&threads, &sides) |*thread, *side| thread.* = try std.Thread.spawn(.{}, Side.run, .{side});
    for (threads) |thread| thread.join();
    for (sides) |side| if (side.failure) |err| return err;
}

test "threads that ask at once for what the user agent's sheets ask of a document have the same, made once" {
    const Asking = struct {
        go: std.atomic.Value(bool) = .init(false),
        answers: [8]?*const dom.style.invalidation.UserAgent = @splat(null),
        failed: std.atomic.Value(bool) = .init(false),

        fn ask(self: *@This(), i: usize) void {
            while (!self.go.load(.acquire)) std.atomic.spinLoopHint();
            self.answers[i] = ua_sheet.features() catch null;
            var own: @import("root").poisoning.DebugAllocator(.{ .stack_trace_frames = 0 }) = .init;
            const asked = self.answers[i] orelse return self.failed.store(true, .release);
            var begun = dom.style.invalidation.Features.begin(own.allocator(), asked) catch return self.failed.store(true, .release);
            begun.deinit();
            if (own.deinit() == .leak) self.failed.store(true, .release);
        }
    };
    ua_sheet.release();
    ua_sheet.expect();
    var asking: Asking = .{};
    var threads: [asking.answers.len]std.Thread = undefined;
    for (&threads, 0..) |*thread, i| thread.* = try std.Thread.spawn(.{}, Asking.ask, .{ &asking, i });
    asking.go.store(true, .release);
    for (threads) |thread| thread.join();
    try testing.expect(!asking.failed.load(.acquire));
    for (asking.answers) |answer| try testing.expectEqual((try ua_sheet.features()).?, answer.?);
}
