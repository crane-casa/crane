//! The icons that were not there: which of the icons that a browser context's
//! pages have asked for a server answered with 404 or 410, so that no other
//! page of the same site asks for them again (GitHub #1678).
//!
//! HTML 4.6.8.9 leaves it to the user agent whether it asks for an icon. What
//! the browsers do with a site that has none, asked on December 26, 2026
//! (wpt-results/lanes/cmds1/evidence/names/favicon-{all,safari}.txt): Chrome
//! 160 and Safari 27.3 ask at its first page, and at no other while they run;
//! Firefox 162 asks at each page. Chrome has one set of URL hashes for all of
//! its contexts, incognito ones too (components/favicon/core/
//! favicon_service_impl.cc UnableToDownloadFavicon,
//! WasUnableToDownloadFavicon), which a reload past the cache empties
//! (ClearUnableToDownloadFavicons).
//!
//! Crane asks once too, but remembers it for each browser context - its
//! network context owns the record, beside the HTTP cache - and in it for each
//! site at the top (Fetch's network partition key). A site sees that a page
//! asks for no icon: with one record for all, it would learn that a visitor
//! whom a context keeps apart has been there in another one, and carry an
//! identity across with an icon for each bit of it (Solomos, Kristoff, Kanich
//! and Polakis, "Tales of Favicons and Caches: Persistent Tracking in Modern
//! Browsers", NDSS 2021). [ruling cmds1-45]
//!
//! In memory only, at most `max_entries`, the oldest forgotten first: what is
//! forgotten costs a request. Reached from every thread of the context's
//! Browsers, locked by itself.

const std = @import("std");
const Allocator = std.mem.Allocator;
const origins = @import("../internal/origins.zig");

pub const MissingIcons = struct {
    allocator: Allocator,
    mutex: std.Io.Mutex = .init,
    /// Oldest first.
    entries: std.ArrayListUnmanaged(Entry) = .empty,

    pub const max_entries = 256;
    /// An icon is not remembered whose site and address have more bytes together: a page's process says them (GitHub #691).
    pub const longest = 64 * 1024;

    const Entry = struct {
        /// The site at the top and the icon's URL without its fragment, end
        /// to end. OWNED.
        text: []u8,
        site_len: usize,

        fn is(self: Entry, site: []const u8, url: []const u8) bool {
            return std.mem.eql(u8, self.text[0..self.site_len], site) and std.mem.eql(u8, self.text[self.site_len..], url);
        }
    };

    pub fn init(allocator: Allocator) MissingIcons {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *MissingIcons) void {
        self.dropAll();
    }

    /// Whether an icon answered so is not there: 404, and 410, which says that
    /// it will not be. A server that refuses it or fails is asked again.
    pub fn notThere(status: u16) bool {
        return status == 404 or status == 410;
    }

    /// Whether the icon at `url` was not there for a page below `site`.
    pub fn has(self: *MissingIcons, site: []const u8, url: []const u8) bool {
        self.lock();
        defer self.unlock();
        return self.find(site, withoutFragment(url)) != null;
    }

    /// The icon at `url` was not there for a page below `site`. Whether that
    /// was known. Out of memory: it is not, and the next page asks.
    pub fn note(self: *MissingIcons, site: []const u8, url: []const u8) bool {
        const icon = withoutFragment(url);
        if (site.len + icon.len > longest) return false;
        self.lock();
        defer self.unlock();
        if (self.find(site, icon) != null) return true;
        if (self.entries.items.len == max_entries) self.remove(0);
        const text = std.mem.concat(self.allocator, u8, &.{ site, icon }) catch return false;
        self.entries.append(self.allocator, .{ .text = text, .site_len = site.len }) catch self.allocator.free(text);
        return false;
    }

    /// The icon at `url` is asked for once more by a page below `site`: a
    /// reload past the cache.
    pub fn forget(self: *MissingIcons, site: []const u8, url: []const u8) void {
        self.lock();
        defer self.unlock();
        if (self.find(site, withoutFragment(url))) |index| self.remove(index);
    }

    /// Every icon of the serialized `origin`: Clear Site Data's "cache" type
    /// (4.2.3, "it MUST remove all entries from those caches which match
    /// origin").
    pub fn clearOrigin(self: *MissingIcons, origin: []const u8) void {
        self.lock();
        defer self.unlock();
        var index = self.entries.items.len;
        while (index > 0) {
            index -= 1;
            const entry = self.entries.items[index];
            if (origins.serializedUrlIsOf(entry.text[entry.site_len..], origin)) self.remove(index);
        }
    }

    pub fn clear(self: *MissingIcons) void {
        self.lock();
        defer self.unlock();
        self.dropAll();
    }

    fn dropAll(self: *MissingIcons) void {
        for (self.entries.items) |entry| self.allocator.free(entry.text);
        self.entries.clearAndFree(self.allocator);
    }

    fn find(self: *const MissingIcons, site: []const u8, icon: []const u8) ?usize {
        for (self.entries.items, 0..) |entry, index| if (entry.is(site, icon)) return index;
        return null;
    }

    fn remove(self: *MissingIcons, index: usize) void {
        self.allocator.free(self.entries.orderedRemove(index).text);
    }

    /// A fragment is no part of what a server is asked for.
    fn withoutFragment(url: []const u8) []const u8 {
        return url[0 .. std.mem.indexOfScalar(u8, url, '#') orelse url.len];
    }

    fn lock(self: *MissingIcons) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *MissingIcons) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }
};

test "an icon is missing for the site whose page asked for it, whatever its fragment" {
    var icons: MissingIcons = .init(std.testing.allocator);
    defer icons.deinit();
    try std.testing.expect(!icons.has("https://a.test", "https://a.test/favicon.ico"));
    try std.testing.expect(!icons.note("https://a.test", "https://a.test/favicon.ico"));
    try std.testing.expect(icons.note("https://a.test", "https://a.test/favicon.ico"));
    try std.testing.expect(icons.has("https://a.test", "https://a.test/favicon.ico#dark"));
    // Neither another site at the top nor another icon; nor a site and a URL that are the same end to end.
    try std.testing.expect(!icons.has("https://b.test", "https://a.test/favicon.ico"));
    try std.testing.expect(!icons.has("https://a.test", "https://a.test/favicon.png"));
    try std.testing.expect(!icons.has("https://a.testhttps:", "//a.test/favicon.ico"));
    icons.forget("https://a.test", "https://a.test/favicon.ico#");
    try std.testing.expect(!icons.has("https://a.test", "https://a.test/favicon.ico"));
}

test "an origin's icons are forgotten below every site, and another's stay" {
    var icons: MissingIcons = .init(std.testing.allocator);
    defer icons.deinit();
    for ([_][2][]const u8{ .{ "https://a.test", "https://a.test/favicon.ico" }, .{ "https://b.test", "https://a.test/x.png" }, .{ "https://b.test", "https://b.test/favicon.ico" }, .{ "https://a.test", "https://a.test:8443/favicon.ico" } }) |icon| _ = icons.note(icon[0], icon[1]);
    icons.clearOrigin("https://a.test");
    try std.testing.expect(!icons.has("https://a.test", "https://a.test/favicon.ico"));
    try std.testing.expect(!icons.has("https://b.test", "https://a.test/x.png"));
    try std.testing.expect(icons.has("https://b.test", "https://b.test/favicon.ico"));
    try std.testing.expect(icons.has("https://a.test", "https://a.test:8443/favicon.ico"));
    icons.clear();
    try std.testing.expect(!icons.has("https://b.test", "https://b.test/favicon.ico"));
}

test "a long run remembers the last icons alone" {
    var icons: MissingIcons = .init(std.testing.allocator);
    defer icons.deinit();
    var buffer: [64]u8 = undefined;
    for (0..MissingIcons.max_entries + 3) |i| _ = icons.note("https://a.test", try std.fmt.bufPrint(&buffer, "https://a.test/{d}", .{i}));
    try std.testing.expectEqual(MissingIcons.max_entries, icons.entries.items.len);
    try std.testing.expect(!icons.has("https://a.test", "https://a.test/2"));
    try std.testing.expect(icons.has("https://a.test", "https://a.test/3"));
}

test "an icon whose address is longer than what is kept of one is asked for again" {
    var icons: MissingIcons = .init(std.testing.allocator);
    defer icons.deinit();
    const long = "https://a.test/" ++ &@as([MissingIcons.longest]u8, @splat('x'));
    for (0..2) |_| try std.testing.expect(!icons.note("https://a.test", long));
    try std.testing.expect(!icons.has("https://a.test", long));
    try std.testing.expectEqual(0, icons.entries.items.len);
}

test "what cannot be remembered is asked for again" {
    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = 1 });
    var icons: MissingIcons = .init(failing.allocator());
    defer icons.deinit();
    // The text is made and the list is not: the text goes.
    try std.testing.expect(!icons.note("https://a.test", "https://a.test/favicon.ico"));
    try std.testing.expect(!icons.has("https://a.test", "https://a.test/favicon.ico"));
}
