//! A large classic script's text, parsed by a thread of the engine's from the moment it is there until the script runs (GitHub #1369).
//!
//! HTML has "fetch a classic script" end with "create a classic script", whose ParseScript is the largest part of what most scripts cost before they do
//! anything. Nothing sees when it happens: a parse error is told when the script runs. So the page's thread hands the text over as soon as the response's body
//! is there, goes on with its other work, and finishes the script in no time when its turn comes (engine.ScriptSource.parsed). 42 scripts of 5.9 MB, those of a
//! recorded page: 653 M instructions of the page's thread when it parses them itself, 5 M when another thread does.
//!
//! The browsers: Blink has V8 parse a script while its bytes come in, whatever its size, and tells nobody that the script is loaded before the parse is over
//! (bindings/core/v8/script_streamer.cc, ResourceScriptStreamer::StreamingComplete). Gecko has a helper thread parse a script of 5,000 characters or more once
//! it is there, and has it ready when that is done; a script that is shorter it parses when it runs (dom/script/ScriptLoader.cpp,
//! AttemptOffThreadScriptCompile and ProcessOffThreadRequest). WebKit parses on the page's thread. Crane does as Gecko does: the whole text goes over at once,
//! since most responses are there within a few milliseconds of their first byte, and the element is marked as ready when the parse has stopped.
//!
//! A script that a parser waits for is not handed over: it is needed at once, and the parse and two turns of the loop would stand between
//! (script_execution.zig `isAwaitedByParser`). But most of those the speculative parser has fetched while the parser waited for one before them, and then their
//! parse begins when their bytes are there (`Ahead`).
//!
//! What it costs: V8 keeps a copy of the text for as long as it parses, and the text is needed after that, where V8 has found an error or where the script is
//! made: twice the text while a parse runs, once until the script has run, nothing then (`script_element.State.takeSource`).
const std = @import("std");
const engine = @import("engine");
const fetch = @import("fetch");
const runtime = @import("runtime");
const Encoding = @import("html_core").parser.encoding_sniffing.Encoding;
const Entry = fetch.internal.document_resources.Entry;

/// A shorter text is parsed where it runs: a thread made for it, and the turn of the loop that its end takes, are not worth 2 M instructions.
pub const shortest: usize = 30 * 1024;

pub const Parse = struct {
    agent: *engine.Agent,
    stream: *engine.ScriptStream,

    /// Another thread's parse of `text`, all of it, for a script that will run in a realm of `realm`'s agent; `ended` hears of its end. Null: the script is
    /// parsed where it runs, as it is short, the engine has no such parse, or four of them run in the process already.
    pub fn begin(realm: runtime.Context, text: []const u8, ended: engine.ScriptStreamEnded) ?Parse {
        if (text.len < shortest) return null;
        const agent = realm.agent orelse return null;
        const stream = engine.scriptStreamBegin(agent, ended) catch return null;
        const parse: Parse = .{ .agent = agent, .stream = stream };
        engine.scriptStreamPush(stream, text) catch {
            parse.release();
            return null;
        };
        engine.scriptStreamEnd(stream);
        return parse;
    }

    /// Its script has run, or will not: a parse that still runs is ended.
    pub fn release(self: Parse) void {
        engine.scriptStreamRelease(self.agent, self.stream);
    }
};

/// The parse of a script that the speculative parser fetched: when the parser comes to its element, the page's thread only finishes it. (Blink begins to parse a
/// script of its scanner's as the bytes come, script_streamer.cc; Gecko once they are there, dom/script/ScriptLoader.cpp PrepareLoadedRequest.) The text is
/// that of the response that the document keeps for the element's fetch (dom.document_resources), and is not kept here. One of the objects of the document's
/// realm until that fetch has it, or until nobody will: the document has been parsed, or goes.
pub const Ahead = struct {
    allocator: std.mem.Allocator,
    realm: runtime.Context,
    /// The document that keeps the response: compared, never read.
    document: *runtime.Instance,
    /// The response, a reference.
    entry: *Entry,
    /// What it was decoded with.
    encoding: Encoding,
    parse: Parse,
    /// The parse has ended.
    ended: bool = false,
    /// The element's fetch that waits for that.
    taker: ?Taker = null,

    pub const Taker = struct {
        /// Where it has this: null again once this has gone.
        place: *?*Ahead,
        context: *anyopaque,
        /// The parse has ended: it takes it (`take`).
        steps: *const fn (context: *anyopaque) void,
    };

    /// Another thread parses `text`, which is the response of `entry` decoded with `encoding`, for a script of `document`. Nothing where the text is short, or no
    /// parse can be had now.
    pub fn begin(document: *runtime.Instance, entry: *Entry, encoding: Encoding, text: []const u8) void {
        if (text.len < shortest) return;
        const realm = document.ctx;
        const allocator = realm.allocator;
        const self = allocator.create(Ahead) catch return;
        self.* = .{
            .allocator = allocator,
            .realm = realm,
            .document = document,
            .entry = entry,
            .encoding = encoding,
            .parse = Parse.begin(realm, text, .{ .context = self, .steps = parseEnded }) orelse return allocator.destroy(self),
        };
        _ = entry.retain();
        realm.addObject(.scripts_parsed_ahead, self) catch self.drop();
    }

    fn parseEnded(context: *anyopaque) void {
        const self: *Ahead = @ptrCast(@alignCast(context));
        self.ended = true;
        if (self.taker) |taker| taker.steps(taker.context);
    }

    fn in(realm: runtime.Context) []const *Ahead {
        return @ptrCast(realm.objects(.scripts_parsed_ahead).items);
    }

    fn bytes(self: *const Ahead) []const u8 {
        const response = self.entry.response orelse return "";
        return if (response.body) |body| body.getBytes() else "";
    }

    /// The parse of a script of `document` whose response is `response`, decoded with `encoding`, if there is one that no fetch has: that of the same bytes, whoever
    /// fetched them, is one of the same text.
    pub fn of(document: *runtime.Instance, response: []const u8, encoding: Encoding) ?*Ahead {
        for (in(document.ctx)) |self| {
            if (self.document != document or self.taker != null or self.encoding != encoding) continue;
            if (std.mem.eql(u8, self.bytes(), response)) return self;
        }
        return null;
    }

    /// `taker` waits for the parse, which has not ended.
    pub fn give(self: *Ahead, taker: Taker) void {
        self.taker = taker;
        taker.place.* = self;
    }

    /// The parse is the caller's from here, and this is gone.
    pub fn take(self: *Ahead) Parse {
        const parse = self.parse;
        if (self.taker) |taker| taker.place.* = null;
        self.realm.forgetObject(.scripts_parsed_ahead, self);
        self.entry.release();
        self.allocator.destroy(self);
        return parse;
    }

    /// Nobody will have it. A parse that still runs is ended.
    pub fn drop(self: *Ahead) void {
        self.take().release();
    }

    /// `document` has been parsed, or its parser is gone: no element comes for those that no fetch has.
    pub fn dropLeft(document: *runtime.Instance) void {
        var index: usize = 0;
        while (index < in(document.ctx).len) {
            const self = in(document.ctx)[index];
            // (Another one comes to its place: the list has no order.)
            if (self.document == document and self.taker == null) self.drop() else index += 1;
        }
    }

    /// `realm` ends.
    pub fn dropAll(realm: runtime.Context) void {
        while (in(realm).len != 0) in(realm)[0].drop();
    }
};
