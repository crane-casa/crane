//! Implementation for SequenceEffect interface
//!
//! https://drafts.csswg.org/web-animations-2/#the-sequenceeffect-interface
//!
//! What it holds is a GroupEffect's; that its children run one after the other is dom.animations.groups `startTimeOf`.

const groups = @import("dom").animations.groups;
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const typedefs = @import("typedefs");
const webidl = @import("webidl");
const SequenceEffect = interfaces.SequenceEffect;

pub const State = SequenceEffect.State;

pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

pub fn call_constructor(instance: *runtime.Instance, children: ?[]const *runtime.Instance, timing: webidl.Opt(typedefs.UnrestrictedDoubleOrEffectTiming)) !void {
    return groups.construct(instance, children, timing);
}

pub fn call_clone(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return groups.clone(instance, SequenceEffect);
}
