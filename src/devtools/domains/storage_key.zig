//! Storage.getStorageKey and getStorageKeyForFrame on page sessions (GitHub #1737): the key of what
//! a frame's document stores, which other commands name a site by. What the devtools thread answers
//! of the domain: storage.zig.

const dom = @import("dom");
const PageSession = @import("../page_session.zig").PageSession;
const frames = @import("../frames.zig");
const storage_keys = @import("../storage_keys.zig");
const S = @import("../protocol/root.zig").Storage;

pub const State = struct {};

/// "If no frame ID is provided, the storage key of the target executing this command is returned":
/// a page's is its main frame's. (Chrome 160 refuses that of a page, as "not a supported worker type".)
pub fn getStorageKey(session: *PageSession, params: S.getStorageKey.Params) !S.getStorageKey.Result {
    return .{ .storageKey = try of(session, params.frameId) };
}

pub fn getStorageKeyForFrame(session: *PageSession, params: S.getStorageKeyForFrame.Params) !S.getStorageKeyForFrame.Result {
    return .{ .storageKey = try of(session, params.frameId) };
}

fn of(session: *PageSession, frame_id: ?[]const u8) ![]const u8 {
    const window = if (frames.frameNamed(session, frame_id)) |frame| frames.windowOf(frame) else null;
    const key = (try dom.global_settings.storageKeyOf(window orelse return session.failWithCode(.invalid_params, "Frame tree node for given frame not found"))) orelse
        return session.fail("Frame corresponds to an opaque origin and its storage key cannot be serialized");
    return storage_keys.write(session.arena.?, key);
}
