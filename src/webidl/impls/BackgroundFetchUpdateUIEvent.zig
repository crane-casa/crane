//! Implementation for BackgroundFetchUpdateUIEvent interface
//!
//! https://wicg.github.io/background-fetch/#background-fetch-update-ui-event

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const BackgroundFetchEvent = @import("interfaces").BackgroundFetchEvent;
const dictionary_event = @import("dom").dictionary_event;
const BackgroundFetchUpdateUIEvent = @import("interfaces").BackgroundFetchUpdateUIEvent;

pub const State = BackgroundFetchUpdateUIEvent.State;
pub const InternalState = struct {};

/// Its dictionary is BackgroundFetchEvent's own, and so are the steps: registration is that interface's attribute.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, init_data: dictionaries.BackgroundFetchEventInit) !void {
    try dictionary_event.DictionaryEvent(BackgroundFetchEvent, dictionaries.BackgroundFetchEventInit).construct(instance, @"type", init_data);
}

/// Operation: updateUI
pub fn call_updateUI(instance: *runtime.Instance, options: webidl.Opt(dictionaries.BackgroundFetchUIOptions)) anyerror!runtime.JSValue {
    _ = instance;
    _ = options;
    return error.NotImplemented;
}
