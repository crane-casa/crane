//! A large script's text, a classic one's or a module's, parsed by a thread of the engine's from the moment it is there until the script runs (GitHub #1369).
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
const dom = @import("dom");
const engine = @import("engine");
const fetch = @import("fetch");
const runtime = @import("runtime");
const encoding_sniffing = @import("html_core").parser.encoding_sniffing;
const Encoding = encoding_sniffing.Encoding;
const Entry = fetch.internal.document_resources.Entry;

/// A shorter text is parsed where it runs: a thread made for it, and the turn of the loop that its end takes, are not worth 2 M instructions.
pub const shortest: usize = 30 * 1024;

pub const Parse = struct {
    agent: *engine.Agent,
    stream: *engine.ScriptStream,

    /// Another thread's parse of `text`, all of it, for a script or a module that will run in a realm of `realm`'s agent; `ended` hears of its end. Null: it is
    /// parsed where it runs, as it is short, the engine has no such parse, or as many run in the process already as it has threads for.
    pub fn begin(realm: runtime.Context, kind: engine.ScriptStreamKind, text: []const u8, ended: engine.ScriptStreamEnded) ?Parse {
        if (text.len < shortest) return null;
        const agent = realm.agent orelse return null;
        const stream = engine.scriptStreamBegin(agent, kind, ended) catch return null;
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

/// The parse of a script that the speculative parser fetched, or a link preloaded: when the parser comes to its element, the page's thread only finishes it. (Blink begins to parse a
/// script of its scanner's as the bytes come, script_streamer.cc; Gecko once they are there, dom/script/ScriptLoader.cpp PrepareLoadedRequest.) The text is
/// that of the response that the document keeps for the element's fetch (dom.document_resources): it is kept here only where it had to be decoded, for that fetch,
/// which would decode it once more (`decoded`). One of the objects of the document's realm until that fetch has it, or until nobody will: the document has been
/// parsed, or goes.
///
/// The text is decoded once, for the parse and for the element. (Blink's streaming thread decodes the bytes as they come and hands the page's thread the text that
/// V8 has parsed: script_streamer.cc, DecodeAndReturnFlexibleBuffer and TakeDecodedData. Gecko decodes them as they come on the page's thread, once too, and its
/// helper thread parses that text: dom/script/ScriptLoadHandler.cpp, ScriptDecoder::DecodeRawData.)
///
/// The scripts of a page come in a burst, more of them than may be parsed at a time: each of the others begins when one has ended (`startNext`), in their order.
pub const Ahead = struct {
    allocator: std.mem.Allocator,
    realm: runtime.Context,
    /// The document that keeps the response: compared, never read.
    document: *runtime.Instance,
    document_generation: u64,
    /// The response, a reference.
    entry: *Entry,
    /// What it is decoded with.
    encoding: Encoding,
    /// The text, OWNED, where it is not the response's bytes as they are: in another encoding than UTF-8, with more than ASCII in it.
    decoded: ?[]const u8,
    /// Which of the realm's it is, from the first on.
    number: usize,
    /// Null until there was room for it.
    parse: ?Parse = null,
    /// The parse has ended.
    ended: bool = false,
    /// The element's fetch, once it has begun.
    taker: ?Taker = null,

    pub const Taker = struct {
        /// Where it has this: null again once this has gone.
        place: *?*Ahead,
        context: *anyopaque,
        /// The parse has ended.
        steps: *const fn (context: *anyopaque) void,
    };

    /// Another thread parses the response of `entry`, which is `text` when it is decoded with `encoding`, for a script of `document`: now, or when there is room for
    /// one more. Nothing where the text is short. `text` is this one's from here, in memory of `document`'s realm if it has its own.
    pub fn begin(document: *runtime.Instance, entry: *Entry, encoding: Encoding, text: encoding_sniffing.Text) void {
        const realm = document.ctx;
        const allocator = realm.allocator;
        if (text.chars.len < shortest) return text.deinit(allocator);
        const self = allocator.create(Ahead) catch return text.deinit(allocator);
        var number: usize = 0;
        for (in(realm)) |other| number = @max(number, other.number + 1);
        self.* = .{ .allocator = allocator, .realm = realm, .document = document, .document_generation = runtime.SlabAllocator.generationOf(document), .entry = entry.retain(), .encoding = encoding, .decoded = if (text.owned) text.chars else null, .number = number };
        realm.addObject(.scripts_parsed_ahead, self) catch return self.drop();
        self.parse = Parse.begin(realm, .script, text.chars, .{ .context = self, .steps = parseEnded });
    }

    fn parseEnded(context: *anyopaque) void {
        const self: *Ahead = @ptrCast(@alignCast(context));
        self.ended = true;
        startNext(self.realm);
        // They end this, and may end more.
        if (self.taker) |taker| taker.steps(taker.context);
    }

    /// A parse of `realm`'s has ended: there is room for the first of those that wait.
    pub fn startNext(realm: runtime.Context) void {
        const self = firstWaiting(realm) orelse return;
        // The parse has its own copy of it.
        self.parse = Parse.begin(realm, .script, self.decoded orelse self.asItIs() orelse return, .{ .context = self, .steps = parseEnded });
    }

    /// The text where it is the response's bytes, BORROWED from it.
    fn asItIs(self: *const Ahead) ?[]const u8 {
        const response = self.entry.response orelse return null;
        const body = response.body orelse return null;
        return encoding_sniffing.asItIs(body.getBytes(), self.encoding);
    }

    fn firstWaiting(realm: runtime.Context) ?*Ahead {
        var first: ?*Ahead = null;
        for (in(realm)) |self| if (self.parse == null and (first == null or self.number < first.?.number)) {
            first = self;
        };
        return first;
    }

    fn in(realm: runtime.Context) []const *Ahead {
        return @ptrCast(realm.objects(.scripts_parsed_ahead).items);
    }

    /// One of `document` that no element's fetch has.
    fn isFree(self: *const Ahead, document: *runtime.Instance) bool {
        return self.taker == null and self.document == document and self.document_generation == runtime.SlabAllocator.generationOf(document);
    }

    /// Whether what is parsed is `response`, decoded with `encoding`: a script is never made from the parse of another one's text.
    pub fn isOf(self: *const Ahead, response: []const u8, encoding: Encoding) bool {
        const kept = self.entry.response orelse return false;
        const body = kept.body orelse return false;
        return self.encoding == encoding and std.mem.eql(u8, body.getBytes(), response);
    }

    /// The fetch of a script element of `document` has begun: `taker` has the parse of the response that it took from the document's preloaded resources, if there
    /// is one, whether it has ended or not. (It asks `isOf` when it has its response.)
    pub fn giveTo(document: *runtime.Instance, taker: Taker) void {
        for (in(document.ctx)) |self| if (self.isFree(document) and !isPreloaded(document, self.entry)) {
            // Its text is with the fetch in a moment.
            if (self.parse == null) return self.drop();
            self.taker = taker;
            taker.place.* = self;
            return;
        };
    }

    /// The text of the response that this is of (`isOf`), decoded already: the caller's from here. Null where that is no work: it is the bytes themselves.
    pub fn takeText(self: *Ahead) ?[]u8 {
        const text = self.decoded orelse return null;
        self.decoded = null;
        return @constCast(text);
    }

    /// The parse, which has begun, is the caller's from here, and this is gone.
    pub fn take(self: *Ahead) Parse {
        const parse = self.parse.?;
        self.parse = null;
        self.drop();
        return parse;
    }

    /// Nobody will have it. A parse that still runs is ended.
    pub fn drop(self: *Ahead) void {
        if (self.taker) |taker| taker.place.* = null;
        self.realm.forgetObject(.scripts_parsed_ahead, self);
        self.entry.release();
        if (self.decoded) |text| self.allocator.free(text);
        if (self.parse) |parse| parse.release();
        self.allocator.destroy(self);
    }

    /// `document` has been parsed, or its parser is gone: no element comes for those that no fetch has.
    pub fn dropLeft(document: *runtime.Instance) void {
        var index: usize = 0;
        while (index < in(document.ctx).len) {
            const self = in(document.ctx)[index];
            // (Another one comes to its place: the list has no order.)
            if (self.isFree(document)) self.drop() else index += 1;
        }
    }

    /// `realm` ends.
    pub fn dropAll(realm: runtime.Context) void {
        while (in(realm).len != 0) in(realm)[0].drop();
    }
};

/// Whether `entry` is one of `document`'s preloaded resources: no element has come for it, and one may.
pub fn isPreloaded(document: *runtime.Instance, entry: *const Entry) bool {
    const resources = dom.document_resources.of(document) orelse return false;
    for (resources.preloads.items) |item| if (item.entry == entry) return true;
    return false;
}
