//! The downloads of a Browser's pages as its host sees them: that one begins, how much of
//! it has come, and how it ended (HTML "handle as a download", 4.6.6; html.downloads makes
//! them). The Browser's one hook slot (`Navigables.downloads`), set to its own dispatcher,
//! which fans out to the host's listeners: CDP's Browser.downloadWillBegin and
//! downloadProgress, which Playwright's `page.on('download')` waits for (GitHub #707).
const browsing_context = @import("../window/browsing_context.zig");

const Navigables = browsing_context.Navigables;

/// A download at one moment. Every slice BORROWED for the call.
pub const Change = struct {
    /// Its id, a UUID: no other download has it.
    guid: []const u8,
    /// The navigable that was to show it, or whose document has the hyperlink, and its tab.
    navigable: u64,
    tab: u64,
    /// The response's URL.
    url: []const u8,
    /// HTML "get the suggested filename".
    suggested_filename: []const u8,
    state: State,
    /// How many of its bytes are in the file.
    received: u64 = 0,
    /// How many it says that it has, 0 when it says nothing.
    total: u64 = 0,
    /// Completed: the file.
    path: ?[]const u8 = null,
    /// Canceled because the browser's own folder has as many downloads, or as many bytes, as
    /// it may have (html.downloads.Store.Own).
    refused: ?Limit = null,

    pub const Limit = enum { files, bytes };

    /// Each download `begins`, and is `completed` or `canceled` once - by a client, by the
    /// user agent, or by an error - and nothing is told of it after that.
    ///
    /// A hyperlink's is `asked` for before that, as its request goes out, or `given_up` if no download
    /// comes of it. That is the host's to know, which keeps what it is on its way in (GitHub #2196), and
    /// no user's: there is no name yet, and no response.
    pub const State = enum { asked, given_up, begins, in_progress, completed, canceled };
};

/// The Browser's hook (`Navigables.downloads`).
pub const Hook = struct {
    context: *anyopaque,
    changed: *const fn (context: *anyopaque, change: *const Change) void,
};

/// Tell `navigables`' hook. It must not run script.
pub fn tell(navigables: ?*const Navigables, change: *const Change) void {
    const list = navigables orelse return;
    const hook = list.downloads orelse return;
    hook.changed(hook.context, change);
}
