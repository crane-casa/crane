//! Implementation for WindowControlsOverlayGeometryChangeEvent interface
//!
//! https://wicg.github.io/window-controls-overlay/#the-windowcontrolsoverlaygeometrychangeevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const WindowControlsOverlayGeometryChangeEvent = @import("interfaces").WindowControlsOverlayGeometryChangeEvent;

pub const State = WindowControlsOverlayGeometryChangeEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(WindowControlsOverlayGeometryChangeEvent, dictionaries.WindowControlsOverlayGeometryChangeEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.WindowControlsOverlayGeometryChangeEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_titlebarAreaRect(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .titlebarAreaRect);
}

pub fn get_visible(instance: *runtime.Instance) anyerror!bool {
    return InternalState.get(instance, .visible);
}
