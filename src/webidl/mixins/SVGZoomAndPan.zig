//! Auto-generated mixin: SVGZoomAndPan
//! Its members' delegates to the mixin's impl, which every interface that
//! includes it inherits by alias.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const SVGZoomAndPanImpl = @import("impls").SVGZoomAndPan;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");

const impl = @import("impls").SVGZoomAndPan;

/// The impl's process-wide hooks, installed once at process start
/// (crane.Process, through the root's process_hooks).
pub fn installHooks() void {
    const impls = @import("impls");
    if (comptime @hasDecl(impls, "SVGZoomAndPan")) {
        if (comptime @hasDecl(impls.SVGZoomAndPan, "installHooks")) impls.SVGZoomAndPan.installHooks();
    }
}

pub fn get_zoomAndPan(instance: *runtime.Instance) anyerror!u16 {
    if (comptime !implemented.get_zoomAndPan) @compileError("SVGZoomAndPanImpl declares no get_zoomAndPan: SVGZoomAndPan.zoomAndPan is not implemented");
    return try SVGZoomAndPanImpl.get_zoomAndPan(instance);
}

pub fn set_zoomAndPan(instance: *runtime.Instance, value: u16) anyerror!void {
    if (comptime !implemented.set_zoomAndPan) @compileError("SVGZoomAndPanImpl declares no set_zoomAndPan: SVGZoomAndPan.zoomAndPan is not implemented");
    try SVGZoomAndPanImpl.set_zoomAndPan(instance, value);
}

/// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
/// each member function has steps - the impl's function, or steps this file
/// writes itself. A member is exposed if and only if it does: the Meta
/// tables keep only these rows (webidl.exposure).
pub const implemented = .{
    .get_zoomAndPan = @hasDecl(SVGZoomAndPanImpl, "get_zoomAndPan"),
    .set_zoomAndPan = @hasDecl(SVGZoomAndPanImpl, "set_zoomAndPan"),
};
