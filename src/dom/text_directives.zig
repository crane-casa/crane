//! URL Fragment Text Directives (specs/w3c/scroll-to-text-fragment.md): a document's pending text directives and its text directive user activation, and the texts that they have marked in it. What a
//! directive names is found by html.text_fragments; dom.fragment_scroll goes there.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dropping = @import("dropping");
const document_internals = @import("document_internals.zig");
const same_object = @import("same_object.zig");

const Instance = runtime.Instance;

/// 3.1 "the fragment directive delimiter".
const delimiter = ":~:";

/// A URL without its directive, which every script sees, and the directive.
pub const Split = struct {
    /// The beginning of the URL that was given.
    url: []const u8,
    /// Null: the URL has none.
    directive: ?[]const u8 = null,

    /// 3.3.1 "remove the fragment directive" from `url`, serialized.
    pub fn of(url: []const u8) Split {
        const hash = std.mem.indexOfScalar(u8, url, '#') orelse return .{ .url = url };
        const at = std.mem.indexOfPos(u8, url, hash + 1, delimiter) orelse return .{ .url = url };
        const behind = url[at + delimiter.len ..];
        return .{ .url = url[0..at], .directive = if (behind.len == 0) null else behind };
    }
};

/// What a history entry has of it: 3.3 "directive state".
pub const DirectiveState = @import("html_core").navigation.joint_history.DirectiveState;

/// A document's: in its rare data.
pub const State = struct {
    /// "Each document has an associated pending text directives", as the URL had them. Owned.
    pending: ?[]u8 = null,
    /// `pending` may take the page to where its text is, and not only mark it.
    may_scroll: bool = false,
    /// The directive state that `marks` are of, or will be.
    of: u64 = 0,
    marks: std.ArrayList(Mark) = .empty,
    /// The first of them has been found, and the page has not gone there yet.
    is_new: bool = false,

    pub fn deinit(self: *State, allocator: std.mem.Allocator) void {
        if (self.pending) |directive| allocator.free(directive);
        self.marks.deinit(allocator);
    }
};

/// A text that a directive names. It keeps nothing alive, and is seen for as long as the two texts that it begins and ends in are in the page and as long as they were: a page that writes one of them
/// anew has another text there. (Chrome 160 and Firefox 162 move the mark with what is written before it.)
pub const Mark = struct {
    start: End,
    end: End,

    const End = struct {
        text: same_object.Link,
        offset: u32,
        length: u32,

        fn isThere(self: *const End) bool {
            if (!self.text.isLive() or !(interfaces.Node.get_isConnected(self.text.instance) catch false)) return false;
            return lengthOf(self.text.instance) == self.length;
        }
    };

    pub fn isThere(self: *const Mark) bool {
        return self.start.isThere() and self.end.isThere();
    }
};

fn lengthOf(text: *Instance) u32 {
    return interfaces.CharacterData.get_length(text) catch 0;
}

fn stateOf(document: *Instance) ?*State {
    const rare = (document_internals.getInternal(document) orelse return null).rareData() orelse return null;
    return &rare.text_directives;
}

/// How a navigation came to a document: 3.5.4's "user involvement" and "initiator origin".
pub const Asked = struct {
    /// "`activation`" or "`browser UI`", or its request's text directive user activation.
    by_user: bool,
    by_browser: bool,
    /// The initiator's origin is the document's; of a navigation that no page asked for too.
    same_origin: bool,
    /// The document is the only one of its group that is at the top, and has no parent.
    alone: bool,
    /// No other page's: it has no parent.
    top_level: bool,
    /// In the document that is shown, and no new one.
    same_document: bool = false,
};

/// 3.5.4 "check if a text directive can be scrolled", steps 4 to 10 and, in the same document, what every browser has in their place.
fn mayScroll(document: *Instance, asked: Asked) bool {
    // 4.
    if (!allows(document_internals.getContentType(document) orelse return false)) return false;
    // 5.
    if (asked.by_browser) return true;
    // Stated deviation (docs/deviations.md): "the no-same-document-navigation restriction" of 3.5.3 is none of a page against itself. A script of the page's own origin can read all of its text, and
    // learns nothing from where it goes: Chrome 160, Firefox 162 and Safari 27.3 go there without a user, and the first two in a frame too (same-document-tests.html, iframes.sub.html).
    if (asked.same_document and asked.same_origin) return true;
    // 6-7.
    if (!asked.by_user or !asked.top_level) return false;
    // 8-10.
    return asked.same_origin or asked.alone;
}

/// 3.5.4 "a text directive allowing MIME type".
fn allows(content_type: []const u8) bool {
    const essence = std.mem.trim(u8, content_type[0 .. std.mem.indexOfScalar(u8, content_type, ';') orelse content_type.len], " \t");
    return std.ascii.eqlIgnoreCase(essence, "text/html") or std.ascii.eqlIgnoreCase(essence, "text/plain");
}

/// Whether a directive that a navigation brings, which was `asked` for so, is for `document`: where it may not scroll the page to its text it is as if the URL had none. No text is marked, nothing that
/// hides one is opened, no element is `:target`, and the history does not keep it: a page that another one sent there, and that one too, would learn from each of these what the text says.
///
/// It uses up what the document has of its user's activation (3.5.4 step 3).
pub fn isLetIn(document: *Instance, asked: Asked) bool {
    const internal = document_internals.getInternal(document) orelse return false;
    var its = asked;
    its.by_user = asked.by_user or internal.text_directive_user_activation;
    internal.text_directive_user_activation = false;
    return mayScroll(document, its);
}

/// "Set document's pending text directives" to those of `state`, that is let in. `scrolls`: not for a traversal and a reload, which mark it and no more, for where the page is "history scroll state should
/// take precedence".
pub fn give(document: *Instance, state: DirectiveState, scrolls: bool) void {
    const internal = document_internals.getInternal(document) orelse return;
    const directive = state.value orelse return;
    if (!allows(document_internals.getContentType(document) orelse return)) return;
    const rare = internal.ensureRareData(document) catch return;
    unmark(document);
    const own = &rare.text_directives;
    const copy = internal.allocator.dupe(u8, directive) catch return;
    if (own.pending) |old| internal.allocator.free(old);
    own.pending = copy;
    own.may_scroll = scrolls;
    own.of = state.id;
    own.is_new = false;
}

/// What a navigation has for the document that it makes.
pub const Brought = struct {
    state: DirectiveState = .{},
    /// The entry of the history that has it.
    entry: u64 = 0,
    /// Null for a traversal and a reload, whose directive was let in when it came.
    asked: ?Asked = null,
    /// A user asked for it: "set document's text directive user activation to true" (3.5.4, "create and initialize a Document object").
    activated: bool = false,

    /// False: it is not let in, and the entry is to lose it.
    pub fn giveTo(self: *const Brought, document: *Instance) bool {
        if (self.activated) if (document_internals.getInternal(document)) |internal| {
            internal.text_directive_user_activation = true;
        };
        if (self.state.value == null) return true;
        if (self.asked) |asked| if (!isLetIn(document, asked)) return false;
        give(document, self.state, self.asked != null);
        return true;
    }
};

/// The history shows `state` in `document`, which is the same one: its texts are marked, and those of another one no more.
pub fn traversed(document: *Instance, state: DirectiveState) void {
    const now = if (stateOf(document)) |own| own.of else 0;
    if (now == state.id) return;
    unmark(document);
    if (stateOf(document)) |own| own.of = state.id;
    give(document, state, false);
    _ = first(document);
    done(document);
}

/// What `document`'s pending directives name first, where that is in the page and the page has not gone there yet: 3.4.1, "determine its indicated part" steps 1 and 2. All of them are marked.
pub fn first(document: *Instance) ?Mark {
    const own = stateOf(document) orelse return null;
    if (own.is_new) return own.marks.items[0];
    const directive = own.pending orelse return null;
    const internal = document_internals.getInternal(document) orelse return null;
    var arena_state = std.heap.ArenaAllocator.init(internal.allocator);
    defer arena_state.deinit();
    const found = @import("html").text_fragments.find(arena_state.allocator(), document, directive) catch return null;
    if (found.len == 0) return null;
    dropping.all(&own.marks);
    own.marks.ensureTotalCapacity(internal.allocator, found.len) catch return null;
    for (found) |*one| own.marks.appendAssumeCapacity(.{
        .start = .{ .text = .to(one.start), .offset = one.start_offset, .length = lengthOf(one.start) },
        .end = .{ .text = .to(one.end), .offset = one.end_offset, .length = lengthOf(one.end) },
    });
    own.is_new = true;
    @import("update_the_rendering.zig").changed(document);
    return own.marks.items[0];
}

/// Whether the page is to go to its `first`, which is done with that: asked once.
pub fn takeScroll(document: *Instance) bool {
    const own = stateOf(document) orelse return false;
    own.is_new = false;
    if (own.pending) |directive| document_internals.getInternal(document).?.allocator.free(directive);
    own.pending = null;
    return own.may_scroll;
}

/// Whether `document` looks for a text yet.
pub fn isPending(document: *Instance) bool {
    return (stateOf(document) orelse return false).pending != null;
}

/// "Set document's pending text directives to null."
pub fn done(document: *Instance) void {
    if (isPending(document)) _ = takeScroll(document);
}

fn unmark(document: *Instance) void {
    const own = stateOf(document) orelse return;
    if (own.marks.items.len == 0) return;
    dropping.all(&own.marks);
    own.is_new = false;
    @import("update_the_rendering.zig").changed(document);
}

/// The texts that are marked in `document`. Borrowed.
pub fn marksOf(document: *Instance) []const Mark {
    return (stateOf(document) orelse return &.{}).marks.items;
}

/// A navigation leaves `document` (3.5.4, "create navigation params by fetching"): the activation that no directive has used goes with it.
pub fn takeActivation(document: *Instance) bool {
    const internal = document_internals.getInternal(document) orelse return false;
    defer internal.text_directive_user_activation = false;
    return internal.text_directive_user_activation;
}

test "a URL has its directive behind the first delimiter of its fragment (Refs #2060)" {
    const rows = [_]struct { []const u8, []const u8, ?[]const u8 }{
        .{ "https://a.test/#test:~:text=foo", "https://a.test/#test", "text=foo" },
        .{ "https://a.test/#:~:text=foo:~:b", "https://a.test/#", "text=foo:~:b" },
        .{ "https://a.test/#a:~:", "https://a.test/#a", null },
        .{ "https://a.test/#a", "https://a.test/#a", null },
        .{ "https://a.test/:~:b", "https://a.test/:~:b", null },
        .{ "https://a.test/:~:b#c", "https://a.test/:~:b#c", null },
    };
    for (rows) |row| {
        const split: Split = .of(row[0]);
        try std.testing.expectEqualStrings(row[1], split.url);
        if (row[2]) |directive| try std.testing.expectEqualStrings(directive, split.directive.?) else try std.testing.expectEqual(null, split.directive);
    }
}

test "text directives are for text/html and text/plain" {
    for ([_][]const u8{ "text/html", "TEXT/HTML; charset=utf-8", "text/plain" }) |type_name| try std.testing.expect(allows(type_name));
    for ([_][]const u8{ "text/css", "application/xml", "application/xhtml+xml", "" }) |type_name| try std.testing.expect(!allows(type_name));
}
