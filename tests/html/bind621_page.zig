//! A page for lane bind621's tests of the binding's direct paths (GitHub #621):
//! a small tree every node of which has its wrapper, and the adapter's Debug
//! read-path counters read in its realm.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");

const Browser = browser_mod.Browser;

const page_url = "http://bind621.test/page.html";
const page =
    \\<!doctype html><html><head><title>direct members</title></head><body>
    \\<p>before</p><div id=a class=x><span>one</span>two<b>three</b></div><p>after</p></body></html>
;

pub const Fixture = struct {
    browser: *Browser,
    page: u64,

    pub fn start() !Fixture {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(page, .{ .base_url = page_url });
        var fixture: Fixture = .{ .browser = browser, .page = browser.hostTraversableId() orelse return error.NoPage };
        // `held` keeps every node's wrapper: a member whose result has none yet
        // is the generic callback's to answer.
        try fixture.expectOk(
            \\globalThis.el = document.getElementById('a');
            \\globalThis.doc = document;
            \\globalThis.span = el.firstChild;
            \\globalThis.text = span.firstChild;
            \\globalThis.held = [document];
            \\for (const n of held) held.push(...n.childNodes);
            \\globalThis.loose = document.createDocumentFragment();
            \\loose.append(Object.assign(document.createElement('i'), { id: 'in' }));
            \\globalThis.inner = loose.firstChild;
            \\held.push(loose, inner);
            \\globalThis.get = (proto, name) => Object.getOwnPropertyDescriptor(proto, name).get;
            \\globalThis.throwsIn = (type, f) => { try { f(); return 'no throw'; } catch (e) { return e instanceof type ? '' : 'threw ' + e; } };
            \\'ok'
        );
        return fixture;
    }

    pub fn stop(self: *Fixture) void {
        self.browser.deinit();
    }

    pub fn realm(self: *Fixture) !runtime.Context {
        return self.browser.traversableRealm(self.page) orelse error.NoRealm;
    }

    pub fn expectOkIn(target: runtime.Context, source: []const u8) !void {
        const answer = try engine.evaluateClassicScriptToString(target, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = sayReport });
        defer testing.allocator.free(answer);
        testing.expectEqualStrings("ok", answer) catch |err| {
            // The answer last: a long script is all that a cut report shows.
            std.debug.print("script: {s}\nanswered: {s}\n", .{ source, answer });
            return err;
        };
    }

    /// Run `source` in the page, which must answer "ok".
    pub fn expectOk(self: *Fixture, source: []const u8) !void {
        return expectOkIn(try self.realm(), source);
    }

    /// The adapter's diagnostics counter `name`, read in the page's realm.
    pub fn counter(self: *Fixture, comptime name: []const u8) !i64 {
        const Read = struct {
            value: i64 = -1,
            fn steps(data: ?*anyopaque) void {
                const read: *@This() = @ptrCast(@alignCast(data.?));
                const counters = engine.diagnosticCounters(testing.allocator) catch return;
                defer testing.allocator.free(counters);
                for (counters) |c| if (std.mem.eql(u8, c.name, name)) {
                    read.value = c.value;
                };
            }
        };
        var read: Read = .{};
        try engine.runInRealm(try self.realm(), Read.steps, &read);
        if (read.value < 0) return error.NoSuchCounter;
        return read.value;
    }

    /// How many reads and calls the binding has answered at once: a direct member's, or the read of an object that its node
    /// keeps with no native half (GitHub #945: el.classList, el.attributes).
    pub fn answeredAtOnce(self: *Fixture) !i64 {
        return try self.counter("direct_member_calls") + try self.counter("kept_reads");
    }

    /// The agent's binding entries so far (runtime.gc.TeardownProbe, a test
    /// build's count of `enterAlgorithm`: one per bracketed binding call).
    pub fn bindingEntries(self: *Fixture) !u64 {
        const agent = self.browser.getAgent() orelse return error.NoAgent;
        const queue = engine.deferredTeardownOf(agent) orelse return error.NoQueue;
        return queue.probe.binding_entries;
    }

    pub fn collect(self: *Fixture) !void {
        const Collect = struct {
            fn steps(data: ?*anyopaque) void {
                engine.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
            }
        };
        for (0..3) |_| try engine.runInRealm(try self.realm(), Collect.steps, self.browser.getAgent() orelse return error.NoAgent);
    }

    /// `collect`, with no compile of the engine's under way: one on another thread holds what the code that it compiles names, a page's
    /// array of a thousand objects say, through as many collections as it takes. For a test that counts what is left of what its page
    /// has let go of (GitHub #1384). (A critical notice ends the agent's compiles before it collects.)
    pub fn collectAll(self: *Fixture) !void {
        const Notice = struct {
            fn steps(data: ?*anyopaque) void {
                engine.notifyMemoryPressure(@ptrCast(@alignCast(data.?)), .critical);
            }
        };
        try engine.runInRealm(try self.realm(), Notice.steps, self.browser.getAgent() orelse return error.NoAgent);
        try self.collect();
    }
};

pub fn ignoreReport(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// What a script of a test threw, for who reads why it failed.
fn sayReport(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("the script threw, at line {d}: {s}\n", .{ info.lineno, info.message });
}

/// Whether the build counts (the adapter's read-path counters are a Debug build's).
pub const counts = builtin.mode == .debug;

/// `body`, a statement that makes one member call and adds to `k` when it read
/// what it should, run 100 times; the script answers "ok" when all 100 did.
pub fn loopOf(comptime body: []const u8) []const u8 {
    return "(() => {\nlet k = 0;\nfor (let i = 0; i < 100; i++) { " ++ body ++ " }\nreturn k === 100 ? 'ok' : 'k=' + k;\n})()";
}
