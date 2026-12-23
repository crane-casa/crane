//! Implementation for BeforeInstallPromptEvent interface
//!
//! https://wicg.github.io/manifest-incubations/#beforeinstallpromptevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const event_construction = @import("dom").event_construction;
const BeforeInstallPromptEvent = @import("interfaces").BeforeInstallPromptEvent;

pub const State = BeforeInstallPromptEvent.State;
pub const InternalState = struct {};

/// Its dictionary is EventInit itself: DOM's inner event creation steps are all of it.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.EventInit)) !void {
    try event_construction.innerEventCreationSteps(instance, @"type", event_construction.eventInitFrom(if (eventInitDict.was_passed) eventInitDict.value else dictionaries.EventInit{}));
}

/// Operation: prompt
pub fn call_prompt(instance: *runtime.Instance) anyerror!runtime.JSValue {
    _ = instance;
    return error.NotImplemented;
}
