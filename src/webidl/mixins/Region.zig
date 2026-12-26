//! Auto-generated mixin: Region
//! Its members' delegates to the mixin's impl, which every interface that
//! includes it inherits by alias.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const RegionImpl = @import("impls").Region;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const CSSOMString = @import("typedefs").CSSOMString;
const Range = @import("interfaces").Range;

const impl = @import("impls").Region;

/// The impl's process-wide hooks, installed once at process start
/// (crane.Process, through the root's process_hooks).
pub fn installHooks() void {
    const impls = @import("impls");
    if (comptime @hasDecl(impls, "Region")) {
        if (comptime @hasDecl(impls.Region, "installHooks")) impls.Region.installHooks();
    }
}

pub fn get_regionOverset(instance: *runtime.Instance) anyerror!CSSOMString {
    return try RegionImpl.get_regionOverset(instance);
}

pub fn call_getRegionFlowRanges(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    if (comptime @hasDecl(RegionImpl, "call_getRegionFlowRanges")) {
        return try RegionImpl.call_getRegionFlowRanges(instance);
    } else {
        return error.NotImplemented;
    }
}

/// Operations whose result is an array or an object that the browser makes
/// (by itself or in a promise): an isolated world gets one of its own.
pub const made_results = .{
    .{ "call_getRegionFlowRanges", .sequence },
};

/// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
/// each member function has steps - the impl's function, or steps this file
/// writes itself. A member is exposed if and only if it does: the Meta
/// tables keep only these rows (webidl.exposure).
pub const implemented = .{
    .get_regionOverset = false, // off the objects (GitHub #145): given_up
    .call_getRegionFlowRanges = false, // off the objects (GitHub #145): given_up
};
