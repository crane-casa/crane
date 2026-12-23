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
const api_parser = @import("api_parser");
const basic_parser = @import("basic_parser");
const url_serializer = @import("url_serializer");
const origin_module = @import("origin");
const percent_encoding = @import("percent_encoding");
const EncodeSet = @import("encode_sets").EncodeSet;
const ParserState = @import("parser_state").ParserState;

pub const State = URL.State;

/// Internal state for URL implementation
pub const InternalState = struct {
    url_record: URLRecord,
    /// `url_record`, serialized, which the members that give a part of it read (`textOf`): gone when the url changes (`changing`).
    text: ?url_serializer.Text = null,
    query_params_instance: ?*runtime.Instance = null,
    allocator: std.mem.Allocator,

    fn forgetText(self: *InternalState) void {
        if (self.text) |*text| text.deinit(self.allocator);
        self.text = null;
    }

    pub fn deinit(self: *InternalState, allocator: std.mem.Allocator) void {
        self.forgetText();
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
        // storage. The interface's deinit alone left every URL's query object
        // script never read - a URL's searchParams is made with the URL - in
        // the slab until its Browser ended: testharness.js makes URLs on
        // every page (lane pageretention1: 351 a pass of 42 navigation files).
        if (self.query_params_instance) |params_instance| {
            self.query_params_instance = null;
            runtime.gc.releaseOwned(params_instance);
        }
        allocator.destroy(self);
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
    try (try changing(instance)).url_record.setQuery(serialized);
}

fn queryObjectEnds(instance: *runtime.Instance) void {
    const internal = (instance.stateAs(State) orelse return).own._internal orelse return;
    internal.query_params_instance = null;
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
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        const allocator = internal.allocator;
        internal.deinit(allocator);
        state.own._internal = null; // Mark as cleaned up to prevent double-free
    }
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Constructor implementation
/// Spec: https://url.spec.whatwg.org/#dom-url-url (lines 1794-1800)
pub fn call_constructor(instance: *runtime.Instance, url: runtime.USVString, base: webidl.Opt(runtime.USVString)) !void {
    const ctx = instance.ctx;

    // Step 1: Parse base URL if provided
    var base_record: ?URLRecord = null;
    const base_slice = if (base.was_passed) base.value else "";
    if (base.was_passed) {
        base_record = api_parser.parseURL(ctx.allocator, base_slice, null) catch {
            return error.TypeError; // Base URL parse failed
        };
    }
    defer if (base_record) |*br| br.deinit();

    // Step 1: Parse URL with optional base
    const parsed_url = api_parser.parseURL(
        ctx.allocator,
        url,
        if (base_record) |*br| br else null,
    ) catch {
        // Step 2: If parsedURL is failure, throw TypeError
        return error.TypeError;
    };
    // 3. Initialize this with parsedURL.
    try initialize(instance, parsed_url);
}

/// "Initialize a URL object url with a URL urlRecord" (URL 6.1). `record` is given over, also where this fails.
fn initialize(instance: *runtime.Instance, record: URLRecord) !void {
    const allocator = instance.ctx.allocator;
    var url_record = record;
    const internal = allocator.create(InternalState) catch |err| {
        url_record.deinit();
        return err;
    };
    // 2. Set url's URL to urlRecord. From here the instance's teardown frees it.
    internal.* = .{ .url_record = url_record, .allocator = allocator };
    instance.getState(State).own._internal = internal;
    // 3. Set url's query object to a new URLSearchParams object.
    const query = try interfaces.URLSearchParams.call_constructor(instance.ctx, .notPassed());
    // Freed whole if a later step fails (its deinit alone is a destructor).
    errdefer runtime.gc.releaseOwned(query);
    // 1. Let query be urlRecord's query, if that is non-null; otherwise the empty string.
    // 4. Initialize url's query object with query. 5. Set url's query object's URL object to url.
    try dom.url_query.initialize(query, instance, internal.url_record.query() orelse "");
    internal.query_params_instance = query;
}

// ========================================================================
// Getters
// ========================================================================

const Part = url_serializer.Part;

/// The url, serialized the first time a part of it is asked for and kept until the url changes: a url is read far more often than it is
/// changed. BORROWED: `InternalState.forgetText`.
fn textOf(internal: *InternalState) !*const url_serializer.Text {
    if (internal.text == null) internal.text = try .of(internal.allocator, &internal.url_record);
    return &internal.text.?;
}

/// `part`'s getter: the part of the url's text, OWNED by the realm's allocator, which the binding frees it with.
fn read(instance: *runtime.Instance, comptime part: Part) !runtime.USVString {
    const internal = (instance.stateAs(State) orelse return error.InvalidState).own._internal orelse return error.InvalidState;
    const allocator = instance.ctx.allocator;
    if ((try textOf(internal)).get(part)) |text| return allocator.dupe(u8, text);
    // An origin that is not in the text: a blob URL's, or beside credentials.
    const url_origin = try origin_module.getOrigin(allocator, &internal.url_record);
    defer url_origin.deinit(allocator);
    return url_origin.serialize(allocator);
}

/// `part`'s direct member (codegen direct_members.zig): BORROWED, for the binding to hand over.
fn readDirect(state: *const State, comptime part: Part) error{AskGeneric}![]const u8 {
    const text = textOf(state.own._internal orelse return error.AskGeneric) catch return error.AskGeneric;
    return text.get(part) orelse error.AskGeneric;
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
/// Spec: https://url.spec.whatwg.org/#dom-url-searchparams (line 1967)
pub fn get_searchParams(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // Return the URLSearchParams instance (cached)
    // The generated interface will handle caching via [SameObject] attribute
    if (internal.query_params_instance) |params_instance| {
        return params_instance;
    }

    return error.InvalidState;
}

// ========================================================================
// Setters
// ========================================================================

/// The state, for steps that change the url: what was kept of it goes.
fn changing(instance: *runtime.Instance) !*InternalState {
    const internal = (instance.stateAs(State) orelse return error.InvalidState).own._internal orelse return error.InvalidState;
    internal.forgetText();
    return internal;
}

/// href setter
/// Spec: https://url.spec.whatwg.org/#dom-url-href (lines 1855-1870)
pub fn set_href(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try changing(instance);

    // Parse the new URL
    const parsed = api_parser.parseURL(internal.allocator, value, null) catch {
        return error.TypeError;
    };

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
    const internal = try changing(instance);

    // Append ":" to value per spec
    const input = try std.fmt.allocPrint(internal.allocator, "{s}:", .{value});
    defer internal.allocator.free(input);

    // Parse with scheme start state override
    _ = basic_parser.parseWithStateOverride(
        internal.allocator,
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
/// Spec: https://url.spec.whatwg.org/#dom-url-username (lines 1879-1883)
pub fn set_username(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try changing(instance);

    // Step 1: If cannot have username/password/port, return
    if (internal.url_record.cannotHaveUsernamePasswordPort()) return;

    // Percent-encode the new username
    const encoded_username = try percent_encoding.utf8PercentEncode(
        internal.allocator,
        value,
        EncodeSet.userinfo,
    );
    defer internal.allocator.free(encoded_username);

    // Rebuild URL with new username using string manipulation
    const old_href = try url_serializer.serialize(internal.allocator, &internal.url_record, false);
    defer internal.allocator.free(old_href);

    // Parse URL structure: scheme://[username[:password]@]host...
    const scheme_end = std.mem.indexOf(u8, old_href, "://") orelse return;
    const after_scheme = scheme_end + 3;

    // Find where authority ends
    var authority_end = old_href.len;
    for (old_href[after_scheme..], 0..) |c, i| {
        if (c == '/' or c == '?' or c == '#') {
            authority_end = after_scheme + i;
            break;
        }
    }

    const at_pos = std.mem.indexOf(u8, old_href[after_scheme..authority_end], "@");

    const new_href = if (at_pos) |at_offset| blk: {
        const at_abs = after_scheme + at_offset;
        const colon_in_creds = std.mem.indexOf(u8, old_href[after_scheme..at_abs], ":");

        if (colon_in_creds) |colon_offset| {
            const colon_abs = after_scheme + colon_offset;
            break :blk try std.fmt.allocPrint(internal.allocator, "{s}{s}{s}", .{
                old_href[0..after_scheme],
                encoded_username,
                old_href[colon_abs..],
            });
        } else {
            break :blk try std.fmt.allocPrint(internal.allocator, "{s}{s}{s}", .{
                old_href[0..after_scheme],
                encoded_username,
                old_href[at_abs..],
            });
        }
    } else blk: {
        break :blk try std.fmt.allocPrint(internal.allocator, "{s}{s}@{s}", .{
            old_href[0..after_scheme],
            encoded_username,
            old_href[after_scheme..],
        });
    };
    defer internal.allocator.free(new_href);

    // Re-parse the modified URL
    const parsed_url = api_parser.parseURL(internal.allocator, new_href, null) catch return;

    // Replace internal URLRecord
    internal.url_record.deinit();
    internal.url_record = parsed_url;
}

/// password setter
/// Spec: https://url.spec.whatwg.org/#dom-url-password (lines 1887-1891)
pub fn set_password(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try changing(instance);

    // Step 1: If cannot have username/password/port, return
    if (internal.url_record.cannotHaveUsernamePasswordPort()) return;

    // Percent-encode the new password
    const encoded_password = try percent_encoding.utf8PercentEncode(
        internal.allocator,
        value,
        EncodeSet.userinfo,
    );
    defer internal.allocator.free(encoded_password);

    // Rebuild URL with new password
    const old_href = try url_serializer.serialize(internal.allocator, &internal.url_record, false);
    defer internal.allocator.free(old_href);

    const scheme_end = std.mem.indexOf(u8, old_href, "://") orelse return;
    const after_scheme = scheme_end + 3;

    var authority_end = old_href.len;
    for (old_href[after_scheme..], 0..) |c, i| {
        if (c == '/' or c == '?' or c == '#') {
            authority_end = after_scheme + i;
            break;
        }
    }

    const at_pos = std.mem.indexOf(u8, old_href[after_scheme..authority_end], "@");

    const new_href = if (at_pos) |at_offset| blk: {
        const at_abs = after_scheme + at_offset;
        const username_part = internal.url_record.username();

        break :blk try std.fmt.allocPrint(internal.allocator, "{s}{s}:{s}{s}", .{
            old_href[0..after_scheme],
            username_part,
            encoded_password,
            old_href[at_abs..],
        });
    } else blk: {
        break :blk try std.fmt.allocPrint(internal.allocator, "{s}:{s}@{s}", .{
            old_href[0..after_scheme],
            encoded_password,
            old_href[after_scheme..],
        });
    };
    defer internal.allocator.free(new_href);

    // Re-parse the modified URL
    const parsed_url = api_parser.parseURL(internal.allocator, new_href, null) catch return;

    // Replace internal URLRecord
    internal.url_record.deinit();
    internal.url_record = parsed_url;
}

/// host setter
/// Spec: https://url.spec.whatwg.org/#dom-url-host (lines 1903-1907)
pub fn set_host(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try changing(instance);

    // Step 1: If has opaque path, return
    if (internal.url_record.hasOpaquePath()) return;

    // Step 2: Basic URL parse with host state override
    _ = basic_parser.parseWithStateOverride(
        internal.allocator,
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
    const internal = try changing(instance);

    // Step 1: If has opaque path, return
    if (internal.url_record.hasOpaquePath()) return;

    // Step 2: Basic URL parse with hostname state override
    // NOTE: Uses .hostname which rejects port (unlike .host which accepts port)
    _ = basic_parser.parseWithStateOverride(
        internal.allocator,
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
    const internal = try changing(instance);

    // Step 1: If cannot have username/password/port, return
    if (internal.url_record.cannotHaveUsernamePasswordPort()) return;

    // Step 2: If empty string, set port to null
    if (value.len == 0) {
        internal.url_record.port = null;
        return;
    }

    // Step 3: Parse with port state override
    _ = basic_parser.parseWithStateOverride(
        internal.allocator,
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
    const internal = try changing(instance);

    // Step 1: If has opaque path, return
    if (internal.url_record.hasOpaquePath()) return;

    // Step 2: Empty this's URL's path
    switch (internal.url_record.path) {
        .segments => |*segments| {
            // Free each existing segment
            for (segments.toSlice()) |segment| {
                internal.allocator.free(segment);
            }
            segments.clear();
        },
        .opaque_path => {}, // Opaque paths handled by step 1 check above
    }

    // Step 3: Parse with path start state override
    _ = basic_parser.parseWithStateOverride(
        internal.allocator,
        value,
        null,
        ParserState.path_start,
        &internal.url_record,
    ) catch {
        return;
    };
}

/// search setter
/// Spec: https://url.spec.whatwg.org/#dom-url-search (lines 1953-1965)
pub fn set_search(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    const internal = try changing(instance);

    // Step 2: If empty, set query to null
    if (value.len == 0) {
        internal.url_record.query_len = 0;
        internal.url_record.has_query = false; // null query
        // Step 2.2: Empty this's query object's list
        try updateQueryObjectList(internal, "");
        return;
    }

    // Step 3: Remove leading "?" if any
    const input = if (std.mem.startsWith(u8, value, "?"))
        value[1..]
    else
        value;

    // Step 4: Set url's query to the empty string (per spec, before parsing)
    // This ensures has_query is true even if input is empty (e.g., value was just "?")
    internal.url_record.has_query = true;

    // Step 5: Basic URL parse input with query state override
    _ = basic_parser.parseWithStateOverride(
        internal.allocator,
        input,
        null,
        ParserState.query,
        &internal.url_record,
    ) catch {
        return;
    };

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
    const internal = try changing(instance);

    // Step 1: If empty, set fragment to null
    if (value.len == 0) {
        internal.url_record.fragment_len = 0;
        internal.url_record.has_fragment = false; // null fragment
        return;
    }

    // Step 2: Remove leading "#" if any
    const input = if (std.mem.startsWith(u8, value, "#"))
        value[1..]
    else
        value;

    // Step 3: Set url's fragment to the empty string (per spec, before parsing)
    // This ensures has_fragment is true even if input is empty (e.g., value was just "#")
    internal.url_record.has_fragment = true;

    // Step 4: Parse with fragment state override
    _ = basic_parser.parseWithStateOverride(
        internal.allocator,
        input,
        null,
        ParserState.fragment,
        &internal.url_record,
    ) catch {
        return;
    };
}

// ========================================================================
// Static Methods
// ========================================================================

/// parse static method
/// Spec: https://url.spec.whatwg.org/#dom-url-parse (lines 1835-1845)
/// Returns a URL instance on success, null on failure (does not throw)
pub fn call_static_parse(instance: *runtime.Instance, url: runtime.USVString, base: webidl.Opt(runtime.USVString)) anyerror!?*runtime.Instance {
    const ctx = instance.ctx;
    const allocator = ctx.allocator;

    // Step 1: Parse base URL if provided
    var base_record: ?URLRecord = null;
    const base_slice = if (base.was_passed) base.value else "";
    if (base.was_passed) {
        base_record = api_parser.parseURL(allocator, base_slice, null) catch {
            // Base URL parse failed - return null
            return null;
        };
    }
    defer if (base_record) |*br| br.deinit();

    // Step 2: Parse URL with optional base
    var parsed_url = api_parser.parseURL(
        allocator,
        url,
        if (base_record) |*br| br else null,
    ) catch {
        // URL parse failed - return null (not throw)
        return null;
    };
    // Step 3: Create URL instance
    const new_instance = init(allocator, State, &URL.vtable, ctx) catch |err| {
        parsed_url.deinit();
        return err;
    };
    // Until it is returned, this step is its only owner: a failed step frees
    // it whole (see call_constructor).
    errdefer runtime.gc.releaseOwned(new_instance);

    // Step 4: Initialize url with parsedURL.
    try initialize(new_instance, parsed_url);
    return new_instance;
}

/// canParse static method
/// Spec: https://url.spec.whatwg.org/#dom-url-canparse (lines 1847-1853)
pub fn call_static_canParse(instance: *runtime.Instance, url: runtime.USVString, base: webidl.Opt(runtime.USVString)) anyerror!bool {
    // The realm's allocator, as URL.parse's: the records live for this call
    // only (std.heap.page_allocator mapped a page for each of their
    // allocations: docs/lessons/architecture-std-heap-page-allocator-maps-a-
    // page-per-allocation.md).
    const allocator = instance.ctx.allocator;

    // Parse base URL if provided
    var base_record: ?URLRecord = null;
    const base_slice = if (base.was_passed) base.value else "";
    if (base.was_passed) {
        base_record = api_parser.parseURL(allocator, base_slice, null) catch return false;
    }
    defer if (base_record) |*br| br.deinit();

    // Try to parse URL
    var parsed = api_parser.parseURL(
        allocator,
        url,
        if (base_record) |*br| br else null,
    ) catch return false;

    parsed.deinit();
    return true;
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
