//! Implementation for AnimationNodeList interface
//!
//! https://drafts.csswg.org/web-animations-2/#the-animationnodelist-interface

const groups = @import("dom").animations.groups;
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const AnimationNodeList = interfaces.AnimationNodeList;

pub const State = AnimationNodeList.State;

pub const InternalState = groups.List;
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn get_length(instance: *runtime.Instance) anyerror!u32 {
    return groups.lengthOf(instance);
}

pub fn call_item(instance: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
    return groups.itemOf(instance, index);
}
