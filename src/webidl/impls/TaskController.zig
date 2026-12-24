//! Implementation for TaskController interface
//!
//! Spec: https://wicg.github.io/scheduling-apis/#sec-task-controller
//!
//! An AbortController whose signal is a TaskSignal: it aborts the tasks that a page gave its scheduler with the signal, or changes their
//! priority. The signal is AbortController's state (dom.controller_signals), the priority the signal's (dom.task_signals).

const runtime = @import("runtime");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dom = @import("dom");
const TaskController = @import("interfaces").TaskController;

pub const State = TaskController.State;

/// None of its own.
pub const InternalState = struct {};

/// "The new TaskController(init) constructor steps are":
pub fn call_constructor(instance: *runtime.Instance, init_data: webidl.Opt(dictionaries.TaskControllerInit)) !void {
    // Steps 1 and 2: "Let signal be a new TaskSignal object. Set signal's priority to init["priority"]."
    const priority: enums.TaskPriority = (if (init_data.was_passed) init_data.value.priority else null) orelse ._user_visible_;
    const signal = try dom.task_signals.make(instance.ctx, priority);
    errdefer runtime.gc.releaseOwned(signal);
    // Step 3: "Set this's signal to signal."
    try dom.controller_signals.give(instance, signal);
}

/// "The setPriority(priority) method steps are to signal priority change on this's signal given priority."
pub fn call_setPriority(instance: *runtime.Instance, priority: enums.TaskPriority) anyerror!void {
    try dom.task_signals.change(dom.controller_signals.of(instance) orelse return, priority);
}
