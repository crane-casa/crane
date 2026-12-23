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
const Part = @import("url_serializer").Part;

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

/// `part`'s getter: "Reinitialize url", "Let url be this's url", and the part of it - the url "set the url" makes from the href, kept
/// parsed and serialized on the element while the href, the document base URL and the encoding are the ones it came from
/// (dom.hyperlink_url, GitHub #656), never a URL object - or `none` for a url that is null: no href, or one that does not parse.
fn read(element: *runtime.Instance, comptime part: Part, none: []const u8) !runtime.USVString {
    const href = hrefAttribute(element) orelse return element.ctx.allocator.dupe(u8, none);
    const url = (try dom.hyperlink_url.textOf(element, href)) orelse return element.ctx.allocator.dupe(u8, none);
    return element.ctx.allocator.dupe(u8, url.get(part).?);
}

/// `part`'s direct member (codegen direct_members.zig): BORROWED, for the binding to hand over.
fn readDirect(element: *const dom.NodeBase, comptime part: Part, none: []const u8) error{AskGeneric}![]const u8 {
    const instance = element.instance();
    const href = hrefAttribute(instance) orelse return none;
    const url = (dom.hyperlink_url.textOf(instance, href) catch return error.AskGeneric) orelse return none;
    return url.get(part) orelse error.AskGeneric;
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
/// Through a URL object, for one that is not in the url's text: the URL
/// interface's origin getter is the one serialization of an origin.
pub fn get_origin(instance: *runtime.Instance) anyerror!runtime.USVString {
    const url = elementUrl(instance) orelse return instance.ctx.allocator.dupe(u8, "");
    defer runtime.Instance.deinit(url);
    return interfaces.URL.get_origin(url);
}

pub fn direct_origin(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    return readDirect(element, .origin, "");
}

// The rest are "Reinitialize url. Let url be this's url", and the part, by URL's steps for it (url_serializer.Text); of no url the
// empty string, but for the protocol: ":".

pub fn get_protocol(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .protocol, ":");
}

pub fn direct_protocol(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    return readDirect(element, .protocol, ":");
}

pub fn get_username(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .username, "");
}

pub fn direct_username(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    return readDirect(element, .username, "");
}

pub fn get_password(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .password, "");
}

pub fn direct_password(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    return readDirect(element, .password, "");
}

pub fn get_host(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .host, "");
}

pub fn direct_host(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    return readDirect(element, .host, "");
}

pub fn get_hostname(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .hostname, "");
}

pub fn direct_hostname(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    return readDirect(element, .hostname, "");
}

pub fn get_port(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .port, "");
}

pub fn direct_port(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    return readDirect(element, .port, "");
}

pub fn get_pathname(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .pathname, "");
}

pub fn direct_pathname(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    return readDirect(element, .pathname, "");
}

pub fn get_search(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .search, "");
}

pub fn direct_search(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    return readDirect(element, .search, "");
}

pub fn get_hash(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .hash, "");
}

pub fn direct_hash(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    return readDirect(element, .hash, "");
}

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
