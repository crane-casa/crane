//! Implementation for URL interface
//!
//! WHATWG URL Standard implementation
//! Spec: https://url.spec.whatwg.org/

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const URL = interfaces.URL;

// The engine protocol, for the platform object createObjectURL is handed.
const engine = @import("engine");
const dom = @import("dom");

// Import file module for Blob URL store
const file_mod = @import("file");
const BlobURLStore = file_mod.BlobURLStore;
// Scheme fetch "blob"'s resolver over the store (a helper module, not an impl).
const fetch_body = @import("fetch_body");

// Import URL infrastructure from src/url/
const URLRecord = @import("url_record").URLRecord;
const Part = @import("url_record").Part;
const api_parser = @import("api_parser");
const basic_parser = @import("basic_parser");
const origin_module = @import("origin");
const percent_encoding = @import("percent_encoding");
const EncodeSet = @import("encode_sets").EncodeSet;
const ParserState = @import("parser_state").ParserState;

pub const State = URL.State;
const Own = runtime.OwnState(State, InternalState);

/// The longest text that a url has in its own State. A block of the heap for each was 700 of the 4,900 instructions that `new URL()` was with
/// the end of what it made, and two lines of memory that nothing else of the url is in. With 96 bytes a url is 256 bytes of State, which was
/// 224 and a block of 64 to 144; most that pages write are no longer: 'https://api.example.com/v1/users/123?include=posts' is 50. WebKit and
/// Blink keep a url's text as a String, a block of its own beside the object (WTF::URL m_string, KURL string_), and Gecko in one it shares
/// (nsStandardURL mSpec).
const text_room = 96;

/// Internal state for URL implementation
pub const InternalState = struct {
    /// In the url's own State (runtime.OwnState): a page's code makes and drops many, and a block of its own for this was 550 instructions
    /// of each.
    pub const embedded_in_state = true;
    /// Its wrapper's place for its query object's (codegen same_object_children.zig, `in_fields`).
    pub const traced_fields: u8 = 1;

    /// Its text is in `room`, if it is no longer.
    url_record: URLRecord,
    /// "A query object (a URLSearchParams object)", once script asked for it (`get_searchParams`).
    query_params_instance: ?*runtime.Instance = null,
    room: [text_room]u8,

    pub fn deinit(self: *InternalState) void {
        self.url_record.deinit();
        // Clean up the URLSearchParams instance we own.
        //
        // BIDIRECTIONAL CLEANUP COORDINATION:
        // - If wrapper_cache cleaned up URLSearchParams first, it will have:
        //   1. Set self.query_params_instance = null (dom.url_query.queryObjectEnds, from its deinit)
        //   2. Freed the URLSearchParams Instance via SlabAllocator
        // - So we only clean up if query_params_instance is still set.
        //
        // - If we're cleaned up first, URLSearchParams.deinit is safe to call
        //   because it checks its own internal state before doing anything.
        //
        // Freed WHOLE (runtime.gc.releaseOwned): its destructor - the one
        // that cuts the back-reference - and its storage, back now when no
        // wrapper can reach it (after the realm teardown under way, if one
        // is), else at its wrapper's end, which then returns only the
        // storage. The interface's deinit alone left every query object in
        // the slab until its Browser ended (lane pageretention1: 351 a pass
        // of 42 navigation files).
        if (self.query_params_instance) |params_instance| {
            self.query_params_instance = null;
            runtime.gc.releaseOwned(params_instance);
        }
    }

    /// runtime.VTable.ends_plainly: it has no query object, and no blob URL
    /// entry to let go of; the block of a longer text is `letGo`'s.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{ "cached_searchParams", "cached_searchParams_generation" });
            runtime.endKnowsFields(InternalState, &.{ "url_record", "query_params_instance", "room" });
            runtime.endKnowsFields(URLRecord, &.{ "text", "at", "host", "port", "has_opaque_path", "has_query", "has_fragment", "owns_text", "blob_url_entry", "allocator" });
        }
        const internal = Own.ofState(state) orelse return false;
        return internal.query_params_instance == null and state.own.cached_searchParams == null and internal.url_record.blob_url_entry == null;
    }

    pub fn letGo(state: anytype) void {
        state._embedded.url_record.letGoOfText();
    }

    /// The text was read last when the page used the url; the heap writes over a block as it goes back.
    pub fn askAhead(state: anytype) void {
        const record = &state._embedded.url_record;
        if (record.owns_text) @prefetch(record.text.ptr, .{ .rw = .write });
    }
};

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    dom.extract_origin.install(.url, .{ .owns = &ownsOriginExtraction, .extract = &extractOrigin });
    // The File API's unloading document cleanup step (`removeBlobURLEntries`).
    dom.unloading_cleanup.install(&removeBlobURLEntries);
    // Every fetch of a blob URL - a module script's, a worker's import(), an
    // <img> - obtains its blob through scheme fetch "blob", which reaches the
    // store through this resolver. Installed lazily by fetch() and send(), a
    // module fetch of a blob URL was a network error in a process that had
    // run neither yet (blob-url.any.js: 4 of 24 alone, 20 after other files).
    fetch_body.installBlobURLResolver();
    dom.url_query.installUrl(.{ .set_query = &setQuery, .query_object_ends = &queryObjectEnds });
}

/// `dom.url_query`: the url's query, set by its query object's "update" steps.
fn setQuery(instance: *runtime.Instance, serialized: ?[]const u8) anyerror!void {
    try (try internalOf(instance)).url_record.setQuery(serialized);
}

fn queryObjectEnds(instance: *runtime.Instance) void {
    (Own.get(instance) orelse return).query_params_instance = null;
}

fn ownsOriginExtraction(instance: *runtime.Instance) bool {
    return instance.stateAs(State) != null;
}

/// URL's extract-an-origin steps: return this's URL's origin. The shared
/// URL helper owns the result; a later href mutation cannot change it.
fn extractOrigin(instance: *runtime.Instance) !?*dom.origin_record.OriginRecord {
    const href = try get_href(instance);
    defer instance.ctx.allocator.free(href);
    return dom.extract_origin.ownedRecordForUrl(instance.ctx.allocator, href);
}

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    internal.deinit();
    Own.remove(instance);
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Constructor implementation
/// Spec: https://url.spec.whatwg.org/#dom-url-url (lines 1794-1800)
pub fn call_constructor(instance: *runtime.Instance, url: runtime.USVString, base: webidl.Opt(runtime.USVString)) !void {
    // Step 2: "If parsedURL is failure, then throw a TypeError."
    initialize(instance, url, given(base)) catch return notAURL(instance.ctx.allocator, url, given(base));
}

/// The constructor's steps 1 and 3, which `URL.parse()` has too.
inline fn initialize(instance: *runtime.Instance, url: []const u8, base: ?[]const u8) !void {
    // Step 1: "Let parsedURL be the result of running the API URL parser on url with base, if given." Step 3: "Initialize this with
    // parsedURL": the parser writes the record where it stays, for it is large and each function that handed it on copied it.
    //
    // "Initialize a URL object url with a URL urlRecord": 1. "Let query be urlRecord's query, if that is non-null; otherwise the empty
    // string." 3. "Set url's query object to a new URLSearchParams object." 4. "Initialize url's query object with query." 5. "Set url's query
    // object's URL object to url." No script can tell when that object is made, and few pages ask a url for it: it is made when one does, of
    // the query the url has then (`get_searchParams`), which each step that changes that query would have put there. Blink makes it so too
    // (core/url/dom_url.cc, DOMURL::searchParams).
    const internal = Own.createFor(State, instance);
    errdefer Own.remove(instance);
    internal.query_params_instance = null;
    try basic_parser.parseAgainst(&internal.url_record, .{ .allocator = instance.ctx.allocator, .room = &internal.room }, url, base);
}

/// The TypeError says which of the two is no URL: with a base that is none, nothing is one.
fn notAURL(allocator: std.mem.Allocator, url: []const u8, base: ?[]const u8) error{TypeError} {
    const bad = if (base) |text| blk: {
        var parsed = api_parser.parseURL(allocator, text, null) catch break :blk text;
        parsed.deinit();
        break :blk url;
    } else url;
    return runtime.exception_text.invalidURL(error.TypeError, bad);
}

/// A base URL that script gave, or null.
inline fn given(base: webidl.Opt(runtime.USVString)) ?[]const u8 {
    return if (base.was_passed) base.value else null;
}

// ========================================================================
// Getters
// ========================================================================

/// `part`'s getter: the part of the url's text, OWNED by the realm's allocator, which the binding frees it with.
fn read(instance: *runtime.Instance, comptime part: Part) !runtime.USVString {
    const internal = try internalOf(instance);
    const allocator = instance.ctx.allocator;
    if (internal.url_record.get(part)) |text| return allocator.dupe(u8, text);
    // An origin that is not in the text: a blob URL's, or beside credentials.
    const url_origin = try origin_module.getOrigin(allocator, &internal.url_record);
    defer url_origin.deinit(allocator);
    return url_origin.serialize(allocator);
}

/// `part`'s direct member (codegen direct_members.zig): BORROWED, for the binding to hand over.
fn readDirect(state: *const State, comptime part: Part) error{AskGeneric}![]const u8 {
    const internal = Own.ofState(state) orelse return error.AskGeneric;
    return internal.url_record.get(part) orelse error.AskGeneric;
}

pub fn get_href(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .href);
}

pub fn direct_href(url: *const State) error{AskGeneric}![]const u8 {
    return readDirect(url, .href);
}

pub fn get_origin(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .origin);
}

pub fn direct_origin(url: *const State) error{AskGeneric}![]const u8 {
    return readDirect(url, .origin);
}

pub fn get_protocol(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .protocol);
}

pub fn direct_protocol(url: *const State) error{AskGeneric}![]const u8 {
    return readDirect(url, .protocol);
}

pub fn get_username(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .username);
}

pub fn direct_username(url: *const State) error{AskGeneric}![]const u8 {
    return readDirect(url, .username);
}

pub fn get_password(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .password);
}

pub fn direct_password(url: *const State) error{AskGeneric}![]const u8 {
    return readDirect(url, .password);
}

pub fn get_host(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .host);
}

pub fn direct_host(url: *const State) error{AskGeneric}![]const u8 {
    return readDirect(url, .host);
}

pub fn get_hostname(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .hostname);
}

pub fn direct_hostname(url: *const State) error{AskGeneric}![]const u8 {
    return readDirect(url, .hostname);
}

pub fn get_port(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .port);
}

pub fn direct_port(url: *const State) error{AskGeneric}![]const u8 {
    return readDirect(url, .port);
}

pub fn get_pathname(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .pathname);
}

pub fn direct_pathname(url: *const State) error{AskGeneric}![]const u8 {
    return readDirect(url, .pathname);
}

pub fn get_search(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .search);
}

pub fn direct_search(url: *const State) error{AskGeneric}![]const u8 {
    return readDirect(url, .search);
}

pub fn get_hash(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .hash);
}

pub fn direct_hash(url: *const State) error{AskGeneric}![]const u8 {
    return readDirect(url, .hash);
}

/// searchParams getter
/// Spec: https://url.spec.whatwg.org/#dom-url-searchparams
/// "Return this's query object", which is made here the first time (`call_constructor`).
pub fn get_searchParams(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = try internalOf(instance);
    if (internal.query_params_instance) |params_instance| return params_instance;
    const query = try interfaces.URLSearchParams.call_constructor(instance.ctx, .notPassed());
    // Freed whole if a later step fails (its deinit alone is a destructor).
    errdefer runtime.gc.releaseOwned(query);
    try dom.url_query.initialize(query, instance, internal.url_record.query() orelse "");
    internal.query_params_instance = query;
    return query;
}

// ========================================================================
// Setters
// ========================================================================

fn internalOf(instance: *runtime.Instance) !*InternalState {
    return Own.get(instance) orelse error.InvalidState;
}

/// href setter
/// Spec: https://url.spec.whatwg.org/#dom-url-href (lines 1855-1870)
pub fn set_href(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try internalOf(instance);

    // Parse the new URL
    const parsed = api_parser.parseURL(internal.url_record.allocator, value, null) catch return runtime.exception_text.invalidURL(error.TypeError, value);

    // Replace current URL record
    internal.url_record.deinit();
    internal.url_record = parsed;

    // Update query object with new URL's query
    const query_str = parsed.query() orelse "";
    try updateQueryObjectList(internal, query_str);
}

/// protocol setter
/// Spec: https://url.spec.whatwg.org/#dom-url-protocol (line 1875)
pub fn set_protocol(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try internalOf(instance);

    // Append ":" to value per spec
    const input = try std.fmt.allocPrint(internal.url_record.allocator, "{s}:", .{value});
    defer internal.url_record.allocator.free(input);

    // Parse with scheme start state override
    _ = basic_parser.parseWithStateOverride(
        internal.url_record.allocator,
        input,
        null,
        ParserState.scheme_start,
        &internal.url_record,
    ) catch {
        // Parsing failure is silently ignored per spec behavior
        return;
    };
}

/// username setter
/// Spec: https://url.spec.whatwg.org/#dom-url-username
pub fn set_username(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    return setCredential(instance, value, .username);
}

/// password setter
/// Spec: https://url.spec.whatwg.org/#dom-url-password
pub fn set_password(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    return setCredential(instance, value, .password);
}

/// 1. "If this's URL cannot have a username/password/port, then return." 2. "Set the username given this's URL and the given value": "Set
/// url's username to the result of running UTF-8 percent-encode on username using the userinfo percent-encode set." The password the same.
fn setCredential(instance: *runtime.Instance, value: runtime.USVString, comptime which: enum { username, password }) !void {
    const internal = try internalOf(instance);
    if (internal.url_record.cannotHaveUsernamePasswordPort()) return;
    const encoded = try percent_encoding.utf8PercentEncode(internal.url_record.allocator, value, EncodeSet.userinfo);
    defer internal.url_record.allocator.free(encoded);
    return switch (which) {
        .username => internal.url_record.setUsername(encoded),
        .password => internal.url_record.setPassword(encoded),
    };
}

/// host setter
/// Spec: https://url.spec.whatwg.org/#dom-url-host (lines 1903-1907)
pub fn set_host(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try internalOf(instance);

    // Step 1: If has opaque path, return
    if (internal.url_record.hasOpaquePath()) return;

    // Step 2: Basic URL parse with host state override
    _ = basic_parser.parseWithStateOverride(
        internal.url_record.allocator,
        value,
        null,
        ParserState.host,
        &internal.url_record,
    ) catch {
        return;
    };
}

/// hostname setter
/// Spec: https://url.spec.whatwg.org/#dom-url-hostname (lines 1917-1921)
pub fn set_hostname(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try internalOf(instance);

    // Step 1: If has opaque path, return
    if (internal.url_record.hasOpaquePath()) return;

    // Step 2: Basic URL parse with hostname state override
    // NOTE: Uses .hostname which rejects port (unlike .host which accepts port)
    _ = basic_parser.parseWithStateOverride(
        internal.url_record.allocator,
        value,
        null,
        ParserState.hostname,
        &internal.url_record,
    ) catch {
        return;
    };
}

/// port setter
/// Spec: https://url.spec.whatwg.org/#dom-url-port (lines 1929-1935)
pub fn set_port(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try internalOf(instance);

    // Step 1: If cannot have username/password/port, return
    if (internal.url_record.cannotHaveUsernamePasswordPort()) return;

    // Step 2: If empty string, set port to null
    if (value.len == 0) {
        return internal.url_record.setPort(null);
    }

    // Step 3: Parse with port state override
    _ = basic_parser.parseWithStateOverride(
        internal.url_record.allocator,
        value,
        null,
        ParserState.port,
        &internal.url_record,
    ) catch {
        return;
    };
}

/// pathname setter
/// Spec: https://url.spec.whatwg.org/#dom-url-pathname (lines 1939-1945)
pub fn set_pathname(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try internalOf(instance);

    // Step 1: If has opaque path, return
    if (internal.url_record.hasOpaquePath()) return;

    // Steps 2-3: Empty this's URL's path, and parse with path start state override
    basic_parser.setPart(&internal.url_record, .path, value) catch return;
}

/// search setter
/// Spec: https://url.spec.whatwg.org/#dom-url-search (lines 1953-1965)
pub fn set_search(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try internalOf(instance);

    // Step 2: If empty, set query to null
    if (value.len == 0) {
        try internal.url_record.setQuery(null);
        // Step 2.2: Empty this's query object's list
        try updateQueryObjectList(internal, "");
        return;
    }

    // Step 3: Remove leading "?" if any
    const input = if (std.mem.startsWith(u8, value, "?"))
        value[1..]
    else
        value;

    // Steps 4-5: "Set url's query to the empty string", and basic URL parse input with query state override, which begins at one.
    basic_parser.setPart(&internal.url_record, .query, input) catch return;

    // Step 6: "Set this's query object's list to the result of parsing url's
    // query" - the query the parser left, whose ASCII tabs and newlines it
    // removed - not `input`. Golden rule 2, the newer spec: whatwg/url
    // changed step 6 from "parsing input" to "parsing url's query", and
    // Firefox and Safari ship it (wpt.fyi 2358bd4835,
    // url/url-setters-stripping.any.html "updates previously obtained
    // searchParams": Firefox and Safari PASS, Chrome FAIL).
    try updateQueryObjectList(internal, internal.url_record.query() orelse "");
}

/// "Set this's query object's list to the result of parsing" `query` (the search setter's steps 2 and 6, the href setter's 5-6).
fn updateQueryObjectList(internal: *InternalState, query: []const u8) !void {
    try dom.url_query.setList(internal.query_params_instance orelse return, query);
}

/// hash setter
/// Spec: https://url.spec.whatwg.org/#dom-url-hash (lines 1975-1983)
pub fn set_hash(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try internalOf(instance);

    // Step 1: If empty, set fragment to null
    if (value.len == 0) {
        return internal.url_record.setFragment(null);
    }

    // Step 2: Remove leading "#" if any
    const input = if (std.mem.startsWith(u8, value, "#"))
        value[1..]
    else
        value;

    // Steps 3-4: "Set url's fragment to the empty string", and basic URL parse input with fragment state override, which begins at one.
    basic_parser.setPart(&internal.url_record, .fragment, input) catch return;
}

// ========================================================================
// Static Methods
// ========================================================================

/// parse static method
/// Spec: https://url.spec.whatwg.org/#dom-url-parse (lines 1835-1845)
/// Returns a URL instance on success, null on failure (does not throw)
pub fn call_static_parse(instance: *runtime.Instance, url: runtime.USVString, base: webidl.Opt(runtime.USVString)) anyerror!?*runtime.Instance {
    // 1. "Let parsedURL be the result of running the API URL parser on url with base, if given." 2. "If parsedURL is failure, then return
    // null." 3. "Let url be a new URL object." 4. "Initialize url with parsedURL." 5. "Return url." They are the constructor's steps, but for
    // what a failure is, and no script can tell that the object was made before it: its record is written where it stays.
    const made = try URL.init(instance.ctx.allocator, instance.ctx);
    initialize(made, url, given(base)) catch {
        runtime.gc.releaseFailedConstruction(made);
        return null;
    };
    return made;
}

/// canParse static method
/// Spec: https://url.spec.whatwg.org/#dom-url-canparse (lines 1847-1853)
pub fn call_static_canParse(instance: *runtime.Instance, url: runtime.USVString, base: webidl.Opt(runtime.USVString)) anyerror!bool {
    // The realm's allocator, as URL.parse's: what is made lives for this call
    // only (std.heap.page_allocator mapped a page for each of its
    // allocations: docs/lessons/architecture-std-heap-page-allocator-maps-a-
    // page-per-allocation.md).
    return basic_parser.canParse(instance.ctx.allocator, url, given(base)) catch false;
}

/// toJSON method
/// Spec: https://url.spec.whatwg.org/#dom-url-tojson (line 1855)
pub fn call_toJSON(instance: *runtime.Instance) anyerror!runtime.USVString {
    return get_href(instance);
}

/// createObjectURL static method (Blob URLs)
/// Spec: https://www.w3.org/TR/FileAPI/#dfn-createObjectURL
///
/// Creates a blob URL for the given Blob object.
/// The URL can be used to reference the Blob in contexts like img.src, a.href, etc.
pub fn call_static_createObjectURL(instance: *runtime.Instance, obj: typedefs.BlobOrMediaSource) anyerror!runtime.DOMString {
    // The current settings object (FileAPI "generate a new blob URL" step 1,
    // "add an entry to the blob URL store" step 4): its realm.
    const realm = engine.currentRealm() orelse instance.ctx;

    // "The user agent's blob URL store": the Browser's the current settings
    // object belongs to - a supplement of its scope, so a blob URL one
    // Browser made resolves in no other - or, when the Browser shares a
    // Profile, the Profile's, which each of its Browsers reads (lane conc1
    // B5a). A realm no Browser made has none.
    const store = blobURLStoreOf(realm) orelse return error.InvalidStateError;

    // `obj` is (Blob or MediaSource), converted by the binding (WebIDL
    // 3.2.25: a platform object implementing Blob - a File included - is the
    // Blob; one implementing MediaSource the MediaSource; anything else a
    // TypeError).
    const blob_instance = switch (obj) {
        .blob => |blob| blob,
        // TODO(media-source): a MediaSource's blob URL entry (Media Source
        // Extensions createObjectURL) - Crane's blob URL store holds Blob
        // data only.
        .media_source => return error.NotSupportedError,
    };

    // The Blob's data, which the entry shares (Blob's step, dom.blob_bytes)
    const blob_data = @import("dom").blob_bytes.dataOf(blob_instance) orelse {
        return error.TypeError;
    };

    // FileAPI "generate a new blob URL", steps 3-6: settings is the current
    // settings object, and the URL carries the ASCII serialization of its
    // origin - "null" only when it is opaque, or its global has no settings
    // to ask. The entry keeps the settings object's storage key for
    // non-storage purposes - origin, top-level site, has-cross-site-ancestor
    // - which "check for same-partition blob URL usage" compares (File API
    // 8.3.2): the store is shared by threads, so the key, not the
    // environment, is what it holds.
    const storage_key = try currentSettingsStorageKey(realm);
    defer if (storage_key.owned) |o| storage_key.allocator.free(o);

    // Create the blob URL. Its entry's environment is the current settings
    // object - its realm - whose end removes it (`removeBlobURLEntries`). The
    // string is made with the allocator the binding frees the result with
    // (`instance`'s realm's), not the store's: the store is the Profile's
    // when the Browser shares one (lane conc1 B5a), and outlives it.
    const blob_url = try store.createObjectURLIn(instance.ctx.allocator, blob_data, storage_key.value, storage_key.origin_nonce, @ptrCast(realm));

    // Return as DOMString (take ownership of the allocated URL string)
    return runtime.DOMString.initOwned(blob_url);
}

/// The File API's unloading document cleanup step, and its counterpart for a
/// worker's end: remove from the blob URL store every entry whose environment
/// is `environment`. Installed with the first entry (no entry can need it
/// before); dom.unloading_cleanup runs it as a document is unloaded or
/// destroyed, or a worker ends. Each entry holds its blob's data, so without
/// it every URL a page made and never revoked kept its data for the life of
/// the process.
fn removeBlobURLEntries(environment: runtime.Context) void {
    // The environment's Browser's store - if it ever made one.
    const store = @import("dom").browser_state.existingBlobURLStoreOf(environment) orelse return;
    store.removeEntriesFor(@ptrCast(environment));
}

/// The user agent's blob URL store, as `realm` reaches it: its Browser's
/// (dom.browser_state), made on first use; null for a realm no Browser made.
fn blobURLStoreOf(realm: runtime.Context) ?*BlobURLStore {
    return @import("dom").browser_state.blobURLStoreOf(realm);
}

/// The current settings object's storage key for non-storage purposes,
/// serialized (storage.StorageKey.serialize): `realm`'s global object's
/// (dom.global_settings, BORROWED from the global), or - for a global whose
/// kind keeps none - its origin alone, "null" when it has no settings to ask:
/// a key no environment with a storage key ever has, so its URLs resolve
/// only for itself. `owned` is what to free, with `allocator`.
const SettingsKey = struct { value: []const u8, owned: ?[]const u8 = null, allocator: std.mem.Allocator, origin_nonce: ?u128 = null };

fn currentSettingsStorageKey(realm: runtime.Context) error{OutOfMemory}!SettingsKey {
    const none: SettingsKey = .{ .value = "null", .allocator = realm.allocator };
    const record = realm.getRealm() orelse return none;
    const raw = record.global_object orelse return none;
    const global: *runtime.Instance = @ptrCast(@alignCast(raw));
    const nonce = if (try @import("dom").global_settings.shareableOriginOf(global)) |origin| try origin.opaqueNonce(global.ctx.browserScope()) else null;
    if (try @import("dom").global_settings.serializedStorageKeyOf(global)) |key| return .{ .value = key, .allocator = global.ctx.allocator, .origin_nonce = nonce };
    const settings = @import("dom").global_settings.of(global) orelse return none;
    const origin = settings.origin(global) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return none,
    };
    if (origin.len == 0) {
        global.ctx.allocator.free(origin);
        return none;
    }
    return .{ .value = origin, .owned = origin, .allocator = global.ctx.allocator, .origin_nonce = nonce };
}

/// revokeObjectURL static method (Blob URLs)
/// Spec: https://www.w3.org/TR/FileAPI/#dfn-revokeObjectURL
///
/// Revokes a previously created blob URL, making it no longer usable.
pub fn call_static_revokeObjectURL(instance: *runtime.Instance, url: runtime.DOMString) anyerror!void {
    // The user agent's blob URL store: the current settings object's
    // Browser's. One whose Browser made no store yet has no URL to revoke.
    const realm = engine.currentRealm() orelse instance.ctx;
    const store = @import("dom").browser_state.existingBlobURLStoreOf(realm) orelse return;

    // Steps 3-7: the entry is removed only when the current settings
    // object's storage key equals its creator's ("check for same-partition
    // blob URL usage"); another partition's or another origin's revoke
    // silently does nothing (cross-global-revoke.sub.html, all three
    // browsers 3/3).
    const storage_key = try currentSettingsStorageKey(realm);
    defer if (storage_key.owned) |o| storage_key.allocator.free(o);
    store.revokeObjectURL(url.asSlice(), storage_key.value);
}
