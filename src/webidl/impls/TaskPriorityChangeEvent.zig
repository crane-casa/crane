//! Implementation for TaskPriorityChangeEvent interface
//!
//! https://wicg.github.io/scheduling-apis/#taskprioritychangeevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const dictionary_event = @import("dom").dictionary_event;
const TaskPriorityChangeEvent = @import("interfaces").TaskPriorityChangeEvent;

pub const State = TaskPriorityChangeEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(TaskPriorityChangeEvent, dictionaries.TaskPriorityChangeEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, priorityChangeEventInitDict: dictionaries.TaskPriorityChangeEventInit) !void {
    try InternalState.construct(instance, @"type", priorityChangeEventInitDict);
}

pub fn get_previousPriority(instance: *runtime.Instance) anyerror!enums.TaskPriority {
    return InternalState.get(instance, .previousPriority);
}
