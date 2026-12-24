//! Realms whose new wrappers have all that stands beside one from the moment they are made: an anchor on the C++ heap, its entry in V8's
//! pointer table, and the handle that their interface's are held by.
//!
//! A wrapper gets the three one after another, each when something needs it, and most die before (engines/v8/young_objects.zig). In a
//! Browser that has an isolated world every one has them from the start, and in a build with -Dv8-young-objects=false. A test that pins how
//! the three are made, taken back and used again asks a realm like those.
//!
//! A helper, not a test file: the suite's root takes `*_test.zig` only.

const runtime = @import("runtime");
const v8 = @import("v8");

/// Every wrapper that `realm` makes from here has them; the agent's others get them now.
pub fn from(realm: runtime.Context) void {
    const cache: *v8.WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return));
    if (cache.names == null) return;
    v8.ffi.v8_YoungObjects_SettleAll(cache.isolate.?);
    cache.names = null;
}
