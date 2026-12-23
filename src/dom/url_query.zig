//! A URL object and its query object (URL 6.1, 6.2): a step of each changes the other, and no IDL member names it.
//! `url.searchParams.append(...)` sets the url's query, `url.search = ...` makes the query object's list anew. Each interface's impl
//! installs its own steps here and calls the other's: neither reads the other's state.
//!
//! lint-impls: hook for URL, URLSearchParams
const Hook = @import("hook.zig").Hook;
const runtime = @import("runtime");

/// URL's steps.
pub const OfUrl = struct {
    /// "Update" step 4 of `url`'s query object (6.2): "Set query's URL object's URL's query to serializedQuery." Null is no query.
    set_query: *const fn (url: *runtime.Instance, serialized: ?[]const u8) anyerror!void,
    /// `url`'s query object ends, and `url` has none.
    query_object_ends: *const fn (url: *runtime.Instance) void,
};

/// URLSearchParams's steps.
pub const OfQuery = struct {
    /// "Initialize a URL object" steps 4-5 (6.1), of `url` and `query`, the new object that is its query object: "Initialize url's query
    /// object with query", which is `text`, and "Set url's query object's URL object to url."
    initialize: *const fn (query: *runtime.Instance, url: *runtime.Instance, text: []const u8) anyerror!void,
    /// "Set this's query object's list to the result of parsing" `text`: an empty one for "".
    set_list: *const fn (query: *runtime.Instance, text: []const u8) anyerror!void,
};

// process-wide: function pointers URL and URLSearchParams install once at process start (crane.Process), the same for every Browser and thread
var of_url: Hook(?OfUrl) = .init(null);
// process-wide: as `of_url`
var of_query: Hook(?OfQuery) = .init(null);

pub fn installUrl(steps: OfUrl) void {
    of_url.install(steps);
}

pub fn installQuery(steps: OfQuery) void {
    of_query.install(steps);
}

pub fn setQuery(url: *runtime.Instance, serialized: ?[]const u8) anyerror!void {
    return (of_url.get() orelse return error.InvalidStateError).set_query(url, serialized);
}

pub fn queryObjectEnds(url: *runtime.Instance) void {
    if (of_url.get()) |steps| steps.query_object_ends(url);
}

pub fn initialize(query: *runtime.Instance, url: *runtime.Instance, text: []const u8) anyerror!void {
    return (of_query.get() orelse return error.InvalidStateError).initialize(query, url, text);
}

pub fn setList(query: *runtime.Instance, text: []const u8) anyerror!void {
    return (of_query.get() orelse return error.InvalidStateError).set_list(query, text);
}
