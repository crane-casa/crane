//! Implementation for the HyperlinkElementUtils mixin: the URL
//! decomposition members of hyperlink elements - HTML's `a` and `area`,
//! SVG's `a` and MathML's `a`.
//!
//! Spec: https://html.spec.whatwg.org/multipage/links.html#api-for-a-and-area-elements
//! (4.6.3 "API for hyperlink elements")
//!
//! A hyperlink element's "url" is its href content attribute parsed relative
//! to its node document ("set the url"), which every getter's "reinitialize
//! url" re-runs (but for a blob: URL with an opaque path). The getters read
//! that url record, kept parsed on the element while the href, the document
//! base URL and the encoding are unchanged (dom.hyperlink_url, GitHub #656) -
//! no URL object: a.search cost two parses and a URL platform object per
//! read before. The setters change a component through a URL object (the URL
//! interface's setters run the same basic URL parser state overrides these
//! setters name), and end with "update href": the href content attribute
//! becomes the URL, serialized.
//!
//! Its includers inherit these members by alias; `this` is the element.
//! hreflang and type are [Reflect]: the generated mixin reflects them.
//! href and target stay in HTMLHyperlinkElementUtils (HTML's `a` and `area`).

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const interfaces = @import("interfaces");
const HyperlinkElementUtils = interfaces.HyperlinkElementUtils;

// The element's href attribute, read in place (dom.element_data, which
// Element installs).
const dom = @import("dom");
const element_data = dom.element_data;
const html = @import("html");
const api_parser = @import("api_parser");
const host_serializer = @import("host_serializer");
const path_serializer = @import("path_serializer");
const URLRecord = api_parser.URLRecord;

pub const State = HyperlinkElementUtils.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data. None: the url is kept in
/// the element's rare block (dom.hyperlink_url).
pub const InternalState = struct {};

// =============================================================================
// The element's url
// =============================================================================

/// The XLink namespace, where SVG's deprecated `xlink:href` lives.
const xlink_namespace = "http://www.w3.org/1999/xlink";
const svg_namespace = "http://www.w3.org/2000/svg";

/// The href content attribute's value, borrowed from the attribute, or null.
/// SVG's `a` falls back to its deprecated xlink:href when it has no href
/// (SVG 2 16.2, the 'href' attribute of 'a', as SVGURIReference reflects it).
fn hrefAttribute(element: *runtime.Instance) ?[]const u8 {
    const data = element_data.of(element) orelse return null;
    if (element_data.getAttributeByNamespaceAndLocalName(data, null, "href")) |entry| return entry.value;
    const namespace = data.namespaceSlice() orelse return null;
    if (!std.mem.eql(u8, namespace, svg_namespace)) return null;
    const entry = element_data.getAttributeByNamespaceAndLocalName(data, xlink_namespace, "href") orelse return null;
    return entry.value;
}

/// HTML "set the url": the href attribute encoding-parsed relative to the
/// element's node document - with the document's character encoding, which
/// a query is percent-encoded with - as a URL object the caller releases
/// with `runtime.Instance.deinit`; null when there is no href attribute or
/// it does not parse. The setters' path only: each changes a component
/// through the URL interface's own state overrides.
///
/// The URL object holds the parsed URL's serialization, parsed again: every
/// non-ASCII code point of a serialized URL is percent-encoded already, so
/// that parse (UTF-8, as the URL API's always is) gives back the same URL.
fn elementUrl(element: *runtime.Instance) ?*runtime.Instance {
    const href = hrefAttribute(element) orelse return null;
    const serialized = (html.encoding_parse.encodingParseAndSerialize(element, href) catch return null) orelse return null;
    defer element.ctx.allocator.free(serialized);
    return interfaces.URL.call_static_parse(element, serialized, webidl.Opt(runtime.USVString).notPassed()) catch null;
}

/// A getter's steps 1-2: "Reinitialize url" and "Let url be this's url" -
/// the url record "set the url" makes from the href, kept parsed on the
/// element while the href, the document base URL and the encoding are the
/// ones it came from (dom.hyperlink_url, GitHub #656), never a URL object.
/// Null: this's url is null (no href, or it does not parse).
fn currentUrl(element: *runtime.Instance) !?*const URLRecord {
    const href = hrefAttribute(element) orelse return null;
    return dom.hyperlink_url.of(element, href);
}

/// A component getter: step 3's empty answer `fallback` (copied) when this's
/// url is null, else `read` of the url.
fn component(
    element: *runtime.Instance,
    comptime read: fn (std.mem.Allocator, *const URLRecord) anyerror!runtime.USVString,
    fallback: []const u8,
) !runtime.USVString {
    const allocator = element.ctx.allocator;
    const url = (try currentUrl(element)) orelse return allocator.dupe(u8, fallback);
    return read(allocator, url);
}

/// Change a component of the element's url with `setter`, then "update
/// href". Nothing happens when the element has no url.
fn updateComponent(
    element: *runtime.Instance,
    value: runtime.USVString,
    comptime setter: fn (*runtime.Instance, runtime.USVString) anyerror!void,
) !void {
    const url = elementUrl(element) orelse return;
    defer runtime.Instance.deinit(url);
    try setter(url, value);
    // "Update href": set the href content attribute to the serialized url.
    const serialized = try interfaces.URL.get_href(url);
    defer url.ctx.allocator.free(serialized);
    try interfaces.Element.call_setAttribute(element, runtime.DOMString.initInterned("href"), .{ .domstring = runtime.DOMString.initInterned(serialized) });
}

// =============================================================================
// Getters
// =============================================================================

/// Getter for origin: 1. Reinitialize url. 2. If this's url is null, return
/// the empty string. 3. Return the serialization of this's url's origin.
/// Through a URL object as before #656 (no hot path reads it): the URL
/// interface's origin getter is the one serialization of an origin.
pub fn get_origin(instance: *runtime.Instance) anyerror!runtime.USVString {
    const url = elementUrl(instance) orelse return instance.ctx.allocator.dupe(u8, "");
    defer runtime.Instance.deinit(url);
    return interfaces.URL.get_origin(url);
}

/// Getter for protocol: 1. Reinitialize url. 2. If this's url is null,
/// return ":". 3. Return this's url's scheme, followed by ":".
pub fn get_protocol(instance: *runtime.Instance) anyerror!runtime.USVString {
    return component(instance, Read.protocol, ":");
}

/// Getter for username: 1. Reinitialize url. 2. If this's url is null,
/// return the empty string. 3. Return this's url's username.
pub fn get_username(instance: *runtime.Instance) anyerror!runtime.USVString {
    return component(instance, Read.username, "");
}

/// Getter for password: 1. Reinitialize url. 2. Let url be this's url. 3. If
/// url is null, return the empty string. 4. Return url's password.
pub fn get_password(instance: *runtime.Instance) anyerror!runtime.USVString {
    return component(instance, Read.password, "");
}

/// Getter for host: 1. Reinitialize url. 2. Let url be this's url. 3. If url
/// or url's host is null, return the empty string. 4. If url's port is null,
/// return url's host, serialized. 5. Return url's host, serialized,
/// followed by ":" and url's port, serialized.
pub fn get_host(instance: *runtime.Instance) anyerror!runtime.USVString {
    return component(instance, Read.host, "");
}

/// Getter for hostname: 1. Reinitialize url. 2. Let url be this's url. 3. If
/// url or url's host is null, return the empty string. 4. Return url's
/// host, serialized.
pub fn get_hostname(instance: *runtime.Instance) anyerror!runtime.USVString {
    return component(instance, Read.hostname, "");
}

/// Getter for port: 1. Reinitialize url. 2. Let url be this's url. 3. If url
/// or url's port is null, return the empty string. 4. Return url's port,
/// serialized.
pub fn get_port(instance: *runtime.Instance) anyerror!runtime.USVString {
    return component(instance, Read.port, "");
}

/// Getter for pathname: 1. Reinitialize url. 2. Let url be this's url. 3. If
/// url is null, return the empty string. 4. Return the result of URL path
/// serializing url.
pub fn get_pathname(instance: *runtime.Instance) anyerror!runtime.USVString {
    return component(instance, Read.pathname, "");
}

/// Getter for search: 1. Reinitialize url. 2. Let url be this's url. 3. If
/// url is null, or url's query is either null or the empty string, return
/// the empty string. 4. Return "?", followed by url's query.
pub fn get_search(instance: *runtime.Instance) anyerror!runtime.USVString {
    return component(instance, Read.search, "");
}

/// Getter for hash: 1. Reinitialize url. 2. Let url be this's url. 3. If url
/// is null, or url's fragment is either null or the empty string, return
/// the empty string. 4. Return "#", followed by url's fragment.
pub fn get_hash(instance: *runtime.Instance) anyerror!runtime.USVString {
    return component(instance, Read.hash, "");
}

/// The getters' last steps, given this's url (non-null), each a new string
/// owned by `allocator`.
const Read = struct {
    fn protocol(allocator: std.mem.Allocator, url: *const URLRecord) anyerror!runtime.USVString {
        return std.mem.concat(allocator, u8, &.{ url.scheme(), ":" });
    }

    fn username(allocator: std.mem.Allocator, url: *const URLRecord) anyerror!runtime.USVString {
        return allocator.dupe(u8, url.username());
    }

    fn password(allocator: std.mem.Allocator, url: *const URLRecord) anyerror!runtime.USVString {
        return allocator.dupe(u8, url.password());
    }

    fn host(allocator: std.mem.Allocator, url: *const URLRecord) anyerror!runtime.USVString {
        const h = url.host orelse return allocator.dupe(u8, "");
        const serialized = try host_serializer.serializeHost(allocator, h);
        const number = url.port orelse return serialized;
        defer allocator.free(serialized);
        return std.fmt.allocPrint(allocator, "{s}:{d}", .{ serialized, number });
    }

    fn hostname(allocator: std.mem.Allocator, url: *const URLRecord) anyerror!runtime.USVString {
        const h = url.host orelse return allocator.dupe(u8, "");
        return host_serializer.serializeHost(allocator, h);
    }

    fn port(allocator: std.mem.Allocator, url: *const URLRecord) anyerror!runtime.USVString {
        const p = url.port orelse return allocator.dupe(u8, "");
        return std.fmt.allocPrint(allocator, "{d}", .{p});
    }

    fn pathname(allocator: std.mem.Allocator, url: *const URLRecord) anyerror!runtime.USVString {
        return @constCast(try path_serializer.serializePath(allocator, url));
    }

    fn search(allocator: std.mem.Allocator, url: *const URLRecord) anyerror!runtime.USVString {
        const query = url.query() orelse return allocator.dupe(u8, "");
        if (query.len == 0) return allocator.dupe(u8, "");
        return std.mem.concat(allocator, u8, &.{ "?", query });
    }

    fn hash(allocator: std.mem.Allocator, url: *const URLRecord) anyerror!runtime.USVString {
        const fragment = url.fragment() orelse return allocator.dupe(u8, "");
        if (fragment.len == 0) return allocator.dupe(u8, "");
        return std.mem.concat(allocator, u8, &.{ "#", fragment });
    }
};

// =============================================================================
// Setters
// =============================================================================

/// Setter for protocol: basic URL parse the value followed by ":" with the
/// scheme start state as state override, then update href.
pub fn set_protocol(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    return updateComponent(instance, value, interfaces.URL.set_protocol);
}

/// Setter for username: nothing when the url cannot have a username.
pub fn set_username(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    return updateComponent(instance, value, interfaces.URL.set_username);
}

/// Setter for password: nothing when the url cannot have a password.
pub fn set_password(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    return updateComponent(instance, value, interfaces.URL.set_password);
}

/// Setter for host: nothing when the url has an opaque path.
pub fn set_host(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    return updateComponent(instance, value, interfaces.URL.set_host);
}

/// Setter for hostname: nothing when the url has an opaque path.
pub fn set_hostname(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    return updateComponent(instance, value, interfaces.URL.set_hostname);
}

/// Setter for port: the empty string removes the port.
pub fn set_port(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    return updateComponent(instance, value, interfaces.URL.set_port);
}

/// Setter for pathname: nothing when the url has an opaque path.
pub fn set_pathname(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    return updateComponent(instance, value, interfaces.URL.set_pathname);
}

/// Setter for search: the empty string removes the query; a leading "?" is
/// dropped.
pub fn set_search(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    return updateComponent(instance, value, interfaces.URL.set_search);
}

/// Setter for hash: the empty string removes the fragment; a leading "#" is
/// dropped.
pub fn set_hash(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
    return updateComponent(instance, value, interfaces.URL.set_hash);
}
