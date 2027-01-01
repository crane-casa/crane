//! HTML 7.4.6.4 "Scrolling to a fragment": the indicated part of a document
//! and the target element it sets; and where a page begins, at its fragment or,
//! made again, where it was (7.4.6.5 "Persisted history entry state").
//!
//! Spec: https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-the-fragment-identifier
//!
//! Ancestor revealing runs through the DOM hook (src/html/details.zig).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const target_element = @import("target_element.zig");
const same_object = @import("same_object.zig");
const text_directives = @import("text_directives.zig");
const document_rare_data = @import("document_rare_data.zig");
const window_globals = @import("window_globals.zig");
const Behavior = @import("smooth_scrolls.zig").Behavior;

/// "The indicated part of the document": an element, the top of the
/// document, null, or the first text that the URL's directive names (URL Fragment Text Directives 3.4.1).
pub const IndicatedPart = union(enum) {
    none,
    top_of_the_document,
    element: *runtime.Instance,
    text: text_directives.Mark,
};

/// "Scroll to the fragment" given `document`: set its target element from its
/// indicated part.
pub fn scrollToTheFragment(document: *runtime.Instance) void {
    indicate(document, .scroll);
}

/// "Scroll to the fragment", or its steps that scroll nothing: what `:target` is,
/// and that nothing closed hides it.
fn indicate(document: *runtime.Instance, does: enum { scroll, stay }) void {
    switch (indicatedPart(document)) {
        // Step 1: "If document's indicated part is null, then set document's
        // target element to null."
        .none => target_element.set(document, null),
        // Step 2: the top of the document - "Set document's target element
        // to null. Scroll to the beginning of the document for document."
        .top_of_the_document => {
            target_element.set(document, null);
            if (does == .scroll) scrollToTheBeginningOfTheDocument(document);
        },
        // Step 3: "Let target be document's indicated part. Set document's
        // target element to target."
        .element => |target| {
            target_element.set(document, target);
            // Step 3.4: "Run the ancestor revealing algorithm on target."
            const live = same_object.Link.to(target);
            @import("ancestor_revealing.zig").reveal(target);
            // (A listener of its beforematch may have taken the target out.)
            if (does == .stay or !live.isLive() or !(interfaces.Node.get_isConnected(target) catch false)) return;
            // Step 3.5: "Scroll target into view, with behavior set to "auto",
            // block set to "start", and inline set to "nearest"."
            const html = @import("html");
            html.scrolling.intoView(target, .start, .nearest, false, .nobody, wayOf(document));
            keepInView(document, .{ .element = live });
            // Step 3.6: "Run the focusing steps for target, with the Document's
            // viewport as the fallback target."
            html.focus.focusingSteps(target, document, .other);
            // Step 3.7: "Move the sequential focus navigation starting point to
            // target."
            if (live.isLive()) @import("focused_area.zig").moveStartPoint(document, target);
            // An animation element of SVG begins, or its timeline goes to where
            // it does (SMIL Animation 3.6.5).
            if (live.isLive()) @import("smil/document_animations.zig").followLink(target);
        },
        .text => |mark| {
            const scrolls = text_directives.takeScroll(document) and does == .scroll;
            goToText(document, mark, scrolls, wayOf(document));
        },
    }
}

/// "Scroll to the fragment" step 3 for an indicated part that is a range, as URL Fragment Text Directives 3.4.1 has it.
fn goToText(document: *runtime.Instance, mark: text_directives.Mark, scrolls: bool, way: Behavior) void {
    // 4-5. "The first common ancestor of target's start node and end node", or the next one around it that is an element.
    const element = elementOf(&mark) orelse return target_element.set(document, null);
    const live = same_object.Link.to(element);
    // 6.
    target_element.set(document, element);
    // 7-8. Of the two ends, and not of the element, which "could be an ancestor or even the root": what hides the text is opened, and nothing else (find-range-from-text-directive-no-reveal.html).
    const reveal = @import("ancestor_revealing.zig").reveal;
    reveal(mark.start.text.instance);
    if (mark.end.text.instance != mark.start.text.instance and mark.end.text.isLive()) reveal(mark.end.text.instance);
    if (!scrolls or !mark.isThere() or !live.isLive()) return;
    // 9-11.
    @import("html").scrolling.textIntoView(element, mark.start.text.instance, mark.start.offset, mark.end.text.instance, mark.end.offset, way);
    keepInView(document, .{ .element = live, .text = mark });
    // 12: no focus. ("Blink doesn't currently set focus for text fragments": the text may be in a link, and Enter is not to follow it. Nor do Chrome 160, Firefox 162 and Safari 27.3:
    // sequential-focus.html.)
    // 13.
    if (live.isLive()) @import("focused_area.zig").moveStartPoint(document, element);
}

fn elementOf(mark: *const text_directives.Mark) ?*runtime.Instance {
    if (!mark.isThere()) return null;
    const bridge = @import("instance_bridge.zig");
    const start = bridge.getNodeBase(mark.start.text.instance) orelse return null;
    const end = bridge.getNodeBase(mark.end.text.instance) orelse return null;
    var at = @import("range_contents.zig").commonAncestor(start, end);
    while (at) |node| : (at = node.parent_node orelse @import("tree_helpers.zig").hostOfShadowRoot(node)) {
        if (node.node_type == @import("node_base.zig").NodeBase.ELEMENT_NODE) return node.instance();
    }
    return null;
}

/// HTML 7.4.6.2 "update document for history step application" steps 6.5.2 and
/// 7.1 for `document`, whose parser has stopped: "restore persisted state" and
/// "try to scroll to the fragment". One that a traversal or a reload made again
/// goes where it was, as far as it is long enough already, and its fragment
/// scrolls nothing: "the user is no longer interested" in it (Blink
/// FrameLoader::ProcessFragment, will_restore_scroll_from_history).
///
/// "The user agent may continue to attempt to do so periodically": it goes there
/// again before its load event (`loaded`), and after it (`settled`). What a script
/// does until then does not count, as in the text and in Chrome: many a page says
/// scrollTo(0, 0) as it starts, and a reload would take its reader to the top.
/// (Firefox leaves a page where its script scrolled it: docs/deviations.md.)
///
/// A page that is still too short then, a list that comes from the network, goes
/// on as it grows (`grown`; so does Firefox, while Chrome leaves it), until it is
/// there, or is somewhere else.
pub fn begin(document: *runtime.Instance) void {
    const page = if (runtime.BrowserScope.ofInstance(document).existing(Loading)) |loading| loading.take(document) else null;
    // URL Fragment Text Directives 3.5.5: "if scrollingBlockedInNewDocument is false, try to scroll to the fragment for document", and 3.8: its target it has all the same, and
    // where it was "the user agent should not restore".
    if (document_rare_data.loadsAtTop(document)) return indicate(document, .stay);
    // (Another aim is one from before a document.open().)
    if (page == null or page.?.aim != .beginning) return scrollToTheFragment(document);
    indicate(document, .stay);
    goBack(document, page.?);
}

/// `document` was made again, and begins at `beginning`. Before its parser runs.
pub fn beginAt(document: *runtime.Instance, beginning: Beginning) void {
    const loading = runtime.BrowserScope.ofInstance(document).of(Loading) catch return;
    _ = loading.take(document);
    const window = interfaces.Document.get_defaultView(document) catch null;
    const scrolls: window_globals.Scrolls = if (window) |its| window_globals.scrolls(its) else .{};
    loading.pages.append(loading.allocator, .{ .document = .to(document), .aim = .{ .beginning = .{ .at = beginning, .scrolls = scrolls } } }) catch {};
}

pub const Beginning = @import("html_core").navigation.joint_history.JointHistory.Beginning;

/// "Restore scroll position data" for `page`, which has not loaded yet: not when it
/// "has been scrolled by the user" since it was made.
fn goBack(document: *runtime.Instance, page: Loading.Page) void {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
    const beginning = page.aim.beginning;
    if (window_globals.scrolls(window).user != beginning.scrolls.user) return;
    switch (beginning.at) {
        .position => |position| _ = goTo(window, position),
        .of_its_own => return,
    }
    const loading = runtime.BrowserScope.ofInstance(document).of(Loading) catch return;
    loading.pages.append(loading.allocator, page) catch {};
}

/// Scrolls the page of `window` to `position`, or as near as it is long enough for:
/// where it is then. (That lays the page out, unless it is there already.)
fn goTo(window: *runtime.Instance, position: [2]f64) [2]f64 {
    const now = window_globals.scrollPosition(window);
    if (now[0] == position[0] and now[1] == position[1]) return now;
    window_globals.performScroll(window, position[0], position[1], .nobody, .instant);
    return window_globals.scrollPosition(window);
}

/// The id of the history entry that the page of `window` shows.
fn entryOf(window: *runtime.Instance) u64 {
    const bc = @import("browser_state.zig").browsingContextOf(window) orelse return 0;
    const history = bc.getTop().joint_history orelse return 0;
    return (history.displayedEntry(bc.id) orelse return 0).id;
}

/// Goes on with `document`, which has loaded, to `position`, unless it is there: once
/// it has grown.
fn goOn(document: *runtime.Instance, window: *runtime.Instance, position: [2]f64) void {
    const there = goTo(window, position);
    if (there[0] == position[0] and there[1] == position[1]) return;
    const loading = runtime.BrowserScope.ofInstance(document).of(Loading) catch return;
    loading.pages.append(loading.allocator, .{ .document = .to(document), .aim = .{ .short = .{ .position = position, .there = there, .entry = entryOf(window) } } }) catch return;
    // From its next update on a change of the page is noted (update_the_rendering.zig).
    @import("update_the_rendering.zig").requestFrame(document);
}

/// Whether `document` is to go on once it has grown.
pub fn isShort(document: *runtime.Instance) bool {
    const loading = runtime.BrowserScope.ofInstance(document).existing(Loading) orelse return false;
    for (loading.pages.items) |page| if (page.aim == .short and page.document.instance == document and page.document.isLive()) return true;
    return false;
}

/// An update of the rendering has come to the layout of `document`: where that is to
/// be made again and the page `isShort`, it goes on - if it is where it was put, and
/// shows the same entry of its history.
pub fn grown(document: *runtime.Instance) void {
    if (!isShort(document) or @import("html").layout_reads.isCurrent(document)) return;
    const loading = runtime.BrowserScope.ofInstance(document).existing(Loading) orelse return;
    const page = loading.take(document) orelse return;
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
    const short = page.aim.short;
    const now = window_globals.scrollPosition(window);
    if (now[0] != short.there[0] or now[1] != short.there[1] or entryOf(window) != short.entry) return;
    goOn(document, window, short.position);
}

/// The pages that a fragment scrolled while they still load, one Browser's: a
/// style sheet or an image that comes later moves the target, and the page goes
/// with it once it has loaded, where nothing else scrolled it meanwhile. Blink
/// keeps the target in view so until the load event (core/page/scrolling/
/// element_fragment_anchor.cc, ElementFragmentAnchor::Invoke and DidScroll),
/// WebKit scrolls to it again in FrameLoader::checkCompleted; HTML leaves the
/// moment to the user agent ("try to scroll to the fragment" step 1). And the
/// pages that were made again, until they are where they were (`beginAt`).
const Loading = struct {
    allocator: std.mem.Allocator,
    pages: std.ArrayList(Page) = .empty,

    const Page = struct {
        document: same_object.Link,
        aim: union(enum) {
            /// Its fragment's element, or the text in it that is named, and where the page was scrolled to for it.
            target: struct { what: Target, x: f64, y: f64 },
            /// And how often the page had been scrolled when it was made.
            beginning: struct { at: Beginning, scrolls: window_globals.Scrolls },
            /// It has loaded, and was too short: where it was put, and the entry that it showed.
            short: struct { position: [2]f64, there: [2]f64, entry: u64 },
        },
    };

    const Target = struct { element: same_object.Link, text: ?text_directives.Mark = null };

    pub fn init(allocator: std.mem.Allocator) Loading {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Loading) void {
        self.pages.deinit(self.allocator);
    }

    fn take(self: *Loading, document: *runtime.Instance) ?Page {
        var found: ?Page = null;
        var i = self.pages.items.len;
        while (i > 0) {
            i -= 1;
            const page = self.pages.items[i];
            const own = page.document.isLive() and page.document.instance == document;
            if (page.document.isLive() and !own) continue;
            _ = self.pages.swapRemove(i);
            if (own) found = page;
        }
        return found;
    }
};

fn keepInView(document: *runtime.Instance, target: Loading.Target) void {
    if (@import("document_lifecycle.zig").isCompletelyLoaded(document)) return;
    const at = @import("html").layout_reads.viewportScrollPosition(document) orelse return;
    const loading = runtime.BrowserScope.ofInstance(document).of(Loading) catch return;
    _ = loading.take(document);
    loading.pages.append(loading.allocator, .{ .document = .to(document), .aim = .{ .target = .{ .what = target, .x = at.x, .y = at.y } } }) catch {};
}

/// `document` has loaded, and its load event is to be fired: its fragment's target
/// is scrolled into view again, unless it was scrolled by something else, or the
/// page goes where it was (`Loading`).
///
/// What its URL's text directive names may have come since its parser ended: it is looked for once more, and no longer ("if the document has no parser, or its parser has stopped parsing, [...] set
/// pending text directives to null").
pub fn loaded(document: *runtime.Instance) void {
    defer text_directives.done(document);
    if (text_directives.isPending(document)) if (text_directives.first(document)) |mark| {
        const goes_back = if (runtime.BrowserScope.ofInstance(document).existing(Loading)) |loading| blk: {
            for (loading.pages.items) |page| if (page.aim == .beginning and page.document.instance == document and page.document.isLive()) break :blk true;
            _ = loading.take(document);
            break :blk false;
        } else false;
        // ("The user agent has reason to believe the user is no longer interested in scrolling to the fragment.")
        const by_user = if (interfaces.Document.get_defaultView(document) catch null) |window| window_globals.scrolls(window).user != 0 else true;
        const may_scroll = text_directives.takeScroll(document);
        goToText(document, mark, may_scroll and !goes_back and !by_user and !document_rare_data.loadsAtTop(document), .instant);
    };
    const loading = runtime.BrowserScope.ofInstance(document).existing(Loading) orelse return;
    const page = loading.take(document) orelse return;
    const target = switch (page.aim) {
        .target => |target| target,
        .beginning => return goBack(document, page),
        .short => return,
    };
    const html = @import("html");
    const now = html.layout_reads.viewportScrollPosition(document) orelse return;
    if (!target.what.element.isLive() or now.x != target.x or now.y != target.y) return;
    const element = target.what.element.instance;
    if (target.what.text) |mark| {
        if (mark.isThere()) html.scrolling.textIntoView(element, mark.start.text.instance, mark.start.offset, mark.end.text.instance, mark.end.offset, .instant);
        return;
    }
    html.scrolling.intoView(element, .start, .nearest, false, .nobody, .instant);
}

/// The load event of `document` has been fired.
pub fn settled(document: *runtime.Instance) void {
    const loading = runtime.BrowserScope.ofInstance(document).existing(Loading) orelse return;
    const page = loading.take(document) orelse return;
    if (page.aim != .beginning or page.aim.beginning.at != .position) return;
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
    if (window_globals.scrolls(window).user != page.aim.beginning.scrolls.user) return;
    goOn(document, window, page.aim.beginning.at.position);
}

/// CSSOM View "scroll to the beginning of the document" for `document`:
/// "Let viewport be the viewport associated with document" - its Window's -
/// and "the scroll position viewport would have by aligning the beginning
/// edge of the viewport with the beginning edge of document" is (0, 0)
/// whatever the layout; "perform a scroll of viewport to position"
/// (dom.window_globals.performScroll, the Window's). A document with no
/// browsing context (no Window) has no viewport.
pub fn scrollToTheBeginningOfTheDocument(document: *runtime.Instance) void {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
    window_globals.performScroll(window, 0, 0, .nobody, wayOf(document));
}

/// How `document` goes to its fragment: with the "auto" of the steps, so smoothly where the style of its root element says so, as in Chrome 160, Firefox 162 and Safari 27.3. But a
/// page that still loads begins there (Firefox too; Chrome and Safari show its way from the top).
fn wayOf(document: *runtime.Instance) Behavior {
    return if (@import("document_lifecycle.zig").isCompletelyLoaded(document)) .auto else .instant;
}

/// "For an HTML document document, its indicated part is the result of
/// selecting the indicated part given document and document's URL."
pub fn indicatedPart(document: *runtime.Instance) IndicatedPart {
    // URL Fragment Text Directives 3.4.1, steps 1 and 2.
    if (text_directives.first(document)) |mark| return .{ .text = mark };
    const allocator = document.ctx.allocator;
    const url = interfaces.Document.get_URL(document) catch return .none;
    defer allocator.free(url);
    // "Select the indicated part" step 1 compares document's URL with url,
    // fragments excluded: the same URL here.
    // Step 2: "Let fragment be url's fragment." A URL without one has a null
    // fragment and so indicates nothing.
    const fragment = fragmentOf(url) orelse return .none;
    return selectTheIndicatedPart(document, fragment);
}

/// "Select the indicated part" steps 3-11, given the URL's (non-null)
/// fragment. Public for the expect link type's "process internal resource
/// link" step 4 (HTMLLinkElement), whose caller runs step 1.
pub fn selectTheIndicatedPart(document: *runtime.Instance, fragment: []const u8) IndicatedPart {
    // Step 3: "If fragment is the empty string, then return the special value
    // top of the document."
    if (fragment.len == 0) return .top_of_the_document;

    // Steps 4-5: a potential indicated element for fragment itself.
    if (findPotentialIndicatedElement(document, fragment)) |element| return .{ .element = element };

    // Steps 6-7: "Let fragmentBytes be the result of percent-decoding
    // fragment. Let decodedFragment be the result of running UTF-8 decode
    // without BOM on fragmentBytes."
    const allocator = document.ctx.allocator;
    const bytes = percentDecode(allocator, fragment) catch return .none;
    defer allocator.free(bytes);
    const decoded = utf8DecodeWithoutBom(allocator, bytes) catch return .none;
    defer allocator.free(decoded);

    // Steps 8-9: and for decodedFragment.
    if (findPotentialIndicatedElement(document, decoded)) |element| return .{ .element = element };

    // Step 10: "If decodedFragment is an ASCII case-insensitive match for the
    // string top, then return the top of the document."
    if (std.ascii.eqlIgnoreCase(decoded, "top")) return .top_of_the_document;

    // Step 11: "Return null."
    return .none;
}

/// "Find a potential indicated element" given `document` and `fragment`.
fn findPotentialIndicatedElement(document: *runtime.Instance, fragment: []const u8) ?*runtime.Instance {
    // Step 1: "If there is an element in the document tree whose root is
    // document and that has an ID equal to fragment, then return the first
    // such element in tree order" - getElementById on the document.
    if (interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(fragment)) catch null) |element| {
        return element;
    }

    // Step 2: "If there is an a element in the document tree whose root is
    // document that has a name attribute whose value is equal to fragment,
    // then return the first such element in tree order."
    var node: ?*runtime.Instance = interfaces.Node.get_firstChild(document) catch null;
    while (node) |n| {
        if (isAnchorNamed(n, fragment)) return n;
        node = following(n, document);
    }

    // Step 3: "Return null."
    return null;
}

/// Is `node` an HTML `a` element whose name attribute's value is `name`?
fn isAnchorNamed(node: *runtime.Instance, name: []const u8) bool {
    if ((interfaces.Node.get_nodeType(node) catch 0) != interfaces.Node.get_ELEMENT_NODE()) return false;
    const allocator = node.ctx.allocator;
    var local_name = interfaces.Element.get_localName(node) catch return false;
    defer local_name.deinit(allocator);
    if (!std.mem.eql(u8, local_name.asSlice(), "a")) return false;
    var namespace = (interfaces.Element.get_namespaceURI(node) catch return false) orelse return false;
    defer namespace.deinit(allocator);
    if (!std.mem.eql(u8, namespace.asSlice(), "http://www.w3.org/1999/xhtml")) return false;
    var value = (interfaces.Element.call_getAttribute(node, runtime.DOMString.initInterned("name")) catch return false) orelse return false;
    defer value.deinit(allocator);
    return std.mem.eql(u8, value.asSlice(), name);
}

/// The node after `node` in tree order below `root`, children first.
fn following(node: *runtime.Instance, root: *runtime.Instance) ?*runtime.Instance {
    if (interfaces.Node.get_firstChild(node) catch null) |child| return child;
    var current = node;
    while (current != root) {
        if (interfaces.Node.get_nextSibling(current) catch null) |next| return next;
        current = (interfaces.Node.get_parentNode(current) catch null) orelse return null;
    }
    return null;
}

/// A URL's fragment: what follows its first "#", or null when it has none.
/// The URL is serialized, so its fragment is already percent-encoded.
fn fragmentOf(url: []const u8) ?[]const u8 {
    const hash = std.mem.indexOfScalar(u8, url, '#') orelse return null;
    return url[hash + 1 ..];
}

/// URL "percent-decode" a string (as its UTF-8 bytes): each "%" followed by
/// two ASCII hex digits is the byte they spell; every other byte is itself.
/// OWNED.
pub fn percentDecode(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var output = try std.ArrayList(u8).initCapacity(allocator, input.len);
    errdefer output.deinit(allocator);
    var i: usize = 0;
    while (i < input.len) : (i += 1) {
        const byte = input[i];
        if (byte == '%' and i + 2 < input.len) {
            const high = std.fmt.charToDigit(input[i + 1], 16) catch {
                output.appendAssumeCapacity(byte);
                continue;
            };
            const low = std.fmt.charToDigit(input[i + 2], 16) catch {
                output.appendAssumeCapacity(byte);
                continue;
            };
            output.appendAssumeCapacity(high * 16 + low);
            i += 2;
            continue;
        }
        output.appendAssumeCapacity(byte);
    }
    return output.toOwnedSlice(allocator);
}

/// Encoding "UTF-8 decode without BOM": the bytes as UTF-8, invalid input
/// replaced by U+FFFD. OWNED. The Encoding Standard's decoder emits one
/// U+FFFD per maximal invalid subpart; this emits one per byte of it. The
/// two differ only for a truncated multi-byte sequence, and only an ID that
/// itself contains U+FFFD could tell them apart. (The dom module has no
/// encoding import to call the decoder itself.)
fn utf8DecodeWithoutBom(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    var output = try std.ArrayList(u8).initCapacity(allocator, bytes.len);
    errdefer output.deinit(allocator);
    var i: usize = 0;
    while (i < bytes.len) {
        const length = std.unicode.utf8ByteSequenceLength(bytes[i]) catch {
            try output.appendSlice(allocator, "\u{FFFD}");
            i += 1;
            continue;
        };
        if (i + length <= bytes.len) {
            if (std.unicode.utf8Decode(bytes[i .. i + length])) |_| {
                try output.appendSlice(allocator, bytes[i .. i + length]);
                i += length;
                continue;
            } else |_| {}
        }
        try output.appendSlice(allocator, "\u{FFFD}");
        i += 1;
    }
    return output.toOwnedSlice(allocator);
}

test "a URL's fragment is what follows its first #, and none without one" {
    try std.testing.expectEqualStrings("target", fragmentOf("https://a.test/p.html#target").?);
    try std.testing.expectEqualStrings("", fragmentOf("https://a.test/#").?);
    try std.testing.expectEqualStrings("a#b", fragmentOf("https://a.test/#a#b").?);
    try std.testing.expect(fragmentOf("https://a.test/") == null);
}

test "percent-decode takes %XY pairs and leaves every other byte" {
    const allocator = std.testing.allocator;
    const decoded = try percentDecode(allocator, "caf%C3%A9%2x%");
    defer allocator.free(decoded);
    try std.testing.expectEqualStrings("caf\u{e9}%2x%", decoded);
}

test "UTF-8 decode without BOM replaces each invalid byte" {
    const allocator = std.testing.allocator;
    const decoded = try utf8DecodeWithoutBom(allocator, "a\xffb\xc3\xa9");
    defer allocator.free(decoded);
    try std.testing.expectEqualStrings("a\u{FFFD}b\u{e9}", decoded);
}
