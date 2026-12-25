//! Implementation for GroupEffect interface
//!
//! https://drafts.csswg.org/web-animations-2/#the-groupeffect-interface

const groups = @import("dom").animations.groups;
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const typedefs = @import("typedefs");
const webidl = @import("webidl");
const GroupEffect = interfaces.GroupEffect;

pub const State = GroupEffect.State;

pub const InternalState = groups.Group;
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, children: ?[]const *runtime.Instance, timing: webidl.Opt(typedefs.UnrestrictedDoubleOrEffectTiming)) !void {
    return groups.construct(instance, children, timing);
}

pub fn get_children(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return groups.listOf(instance);
}

pub fn get_firstChild(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return groups.firstChildOf(instance);
}

pub fn get_lastChild(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return groups.lastChildOf(instance);
}

pub fn call_clone(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return groups.clone(instance, GroupEffect);
}

pub fn call_append(instance: *runtime.Instance, effects: []const *runtime.Instance) anyerror!void {
    return groups.append(instance, effects);
}

pub fn call_prepend(instance: *runtime.Instance, effects: []const *runtime.Instance) anyerror!void {
    return groups.prepend(instance, effects);
}
