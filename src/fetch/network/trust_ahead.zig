//! The platform's trust store, read before a server's certificate needs it.
//!
//! macOS takes 70 to 130 ms to tell which roots it trusts, once for the process (platform.readTrustAnchorsAhead), and a TLS handshake that finds them unread
//! holds up its connection and the whole network thread for as long. So the process has a thread read them as soon as it is certain that one will be needed: the
//! program was started for an https page, or a transfer to an https server begins, whose name is looked up and whose connection is made meanwhile. A process of
//! which neither is true never reads them: the 2 to 4 MB that they and Security.framework take, and the work, are for the ones that speak TLS. A client that has
//! come to drive the browser is no reason: it may have pages of this machine alone, and each of them would hold those megabytes.
//!
//! The browsers do it when they start, for whatever pages they will open. Chrome has a worker thread read the user's and the administrator's certificates of the
//! Keychain (net/cert/internal/system_trust_store.cc InitializeTrustStoreMacCache, from chrome_browser_main_mac.mm PostCreateMainMessageLoop); Firefox imports
//! them on a background task (security/manager/ssl/nsNSSComponent.cpp BackgroundImportEnterpriseCertsTask); Safari has a process of the system's, trustd, judge
//! its certificates, and that one runs from the system's start.

const std = @import("std");
const platform = @import("platform");

/// The thread, until `settle`.
const Reader = struct {
    mutex: std.Io.Mutex = .init,
    thread: ?platform.Thread = null,
};

// process-wide: the thread that reads the platform's trust store ahead is one for the process, as what it reads is; joined when the process lets go of its network
var reader: Reader = .{};

/// This process will need the platform's trust anchors, or most likely will. Any thread, any number of times: the first has them read, and returns at once.
pub fn begin() void {
    const thread = platform.readTrustAnchorsAhead() orelse return;
    std.Io.Threaded.mutexLockUncancelable(&reader.mutex);
    defer std.Io.Threaded.mutexUnlock(&reader.mutex);
    if (reader.thread) |earlier| platform.joinThread(earlier);
    reader.thread = thread;
}

/// The thread, if there is one, has ended. Before the process ends (`globalCleanup`).
pub fn settle() void {
    std.Io.Threaded.mutexLockUncancelable(&reader.mutex);
    defer std.Io.Threaded.mutexUnlock(&reader.mutex);
    if (reader.thread) |thread| platform.joinThread(thread);
    reader.thread = null;
}
