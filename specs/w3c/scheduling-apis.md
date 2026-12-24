## 1. Introduction

::: non-normative
*This section is non-normative.*

Scheduling can be an important developer tool for improving website
performance. Broadly speaking, there are two areas where scheduling can
be impactful: user-percieved latency and responsiveness. Scheduling can
improve user-perceived latency to the degree that lower priority work
can be pushed off in favor of higher priority work that directly impacts
quality of experience. For example, pushing off execution of certain 3P
library scripts during page load can benefit the user by getting pixels
to the screen faster. The same applies to prioritizing work associated
with content within the viewport. For script running on the main thread,
long tasks can negatively affect both input and visual responsiveness by
blocking input and UI updates from running. Breaking up these tasks into
smaller pieces and scheduling the *chunks* or task *continuations* is a
proven approach that applications and framework developers use to
improve responsiveness.

Userspace schedulers typically work by providing methods to schedule
tasks and controlling when those tasks execute. Tasks usually have an
associated priority, which in large part determines when the task will
run, in relation to other tasks the scheduler controls. The scheduler
typically operates by executing tasks for some amount of time (a
scheduler quantum) before yielding control back to the browser. The
scheduler resumes by scheduling a continuation task, e.g. a call to
[`setTimeout()`](https://html.spec.whatwg.org/multipage/timers-and-user-prompts.html#dom-settimeout) or
[`postMessage()`](https://html.spec.whatwg.org/multipage/web-messaging.html#dom-window-postmessage-options).

While userspace schedulers have been successful, the situation could be
improved with a centralized browser scheduler and better scheduling
primitives. The priority system of a scheduler extends only as far as
the scheduler's reach. A consequence of this for userspace schedulers is
that the UA generally has no knowledge of userspace task priorities. The
one exception is if the scheduler uses
[`requestIdleCallback()`](https://www.w3.org/TR/requestidlecallback/#dom-window-requestidlecallback) for some of its work, but this is limited to the lowest
priority work. The same holds if there are *multiple* schedulers on the
page, which is increasingly common. For example, an app might be built
with a framework that has a schedueler (e.g. React), do some scheduling
on its own, and even embed a feature that has a scheduler (e.g. an
embedded map). The browser is the ideal coordination point since the
browser has global information, and the event loop is responsible for
running tasks.

Prioritization aside, the current primitives that userspace schedulers
rely on are not ideal for modern use cases.
[`setTimeout(0)`](https://html.spec.whatwg.org/multipage/timers-and-user-prompts.html#dom-settimeout) is the canonical way to schedule a non-delayed task,
but there are often minimum delay values (e.g. for nested tasks) which
can lead to poor performance due to increased latency. A [well-known
workaround](https://dbaron.org/log/20100309-faster-timeouts) is to use
[`postMessage()`](https://html.spec.whatwg.org/multipage/web-messaging.html#dom-window-postmessage-options) or a
[`MessageChannel`](https://html.spec.whatwg.org/multipage/web-messaging.html#messagechannel), but these APIs were not designed for scheduling, e.g.
you cannot queue callbacks.
[`requestIdleCallback()`](https://www.w3.org/TR/requestidlecallback/#dom-window-requestidlecallback) can be effective for some use cases, but this only
applies to idle tasks and does not account for tasks whose priority can
change, e.g. re-prioritizing off-screen content in response to user
input, like scrolling.

This specification introduces a new interface for developers to schedule
and control prioritized tasks and continuations. A task in this context
is a JavaScript callback that runs asynchronously in its own [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop)
[task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task). A continuation is the resumption of JavaScript code in
a new [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop)
[task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) after yielding control to the browser. The
[`Scheduler`](#scheduler)
interface exposes a
[`postTask()`](#dom-scheduler-posttask) method to schedule tasks and a
[`yield()`](#dom-scheduler-yield) method to schedule continuations. The specification
defines a number of
[`TaskPriorities`](#enumdef-taskpriority) to control task and continuation execution order.
Additionally, a
[`TaskController`](#taskcontroller) and its associated
[`TaskSignal`](#tasksignal)
can be used to abort scheduled tasks and control their priorities.

## 2. Scheduling Tasks and Continuations

### 2.1. Task and Continuation Priorities

This spec formalizes three priorities to support scheduling tasks:

```
enum TaskPriority {
 "user-blocking",
 "user-visible",
 "background"
};
```

[`user-blocking`] is the highest priority, and it is
meant for tasks that should run as soon as possible, such that running
them at a lower priority would degrade user experience. This could be
(chunked) work that is directly in response to user input, or updating
the in-viewport UI state, for example.\
\
Note that tasks scheduled with this priority will typically have a
higher event loop priority compared to other tasks, but they are not
necessarily render-blocking. Work that needs to happen immediately
without interruption should typically be done synchronously --- but this
can lead to poor responsiveness if the work takes too long.
\"[`user-blocking`](#dom-taskpriority-user-blocking)\" tasks, on the other hand, can be used to break up
work and remain responsive to input and rendering, while increasing the
liklihood that the work finishes as soon as possible.

[`user-visible`] is the second highest priority, and
it is meant for tasks that will have useful side effects that are
observable to the user, but either which are not immediately observable
or which are not essential to user experience. Tasks with this prioriy
are less important or less urgent than
\"[`user-blocking`](#dom-taskpriority-user-blocking)\" tasks. This is the default priority.

[`background`] is the lowest priority, and it is meant
to be used for tasks that are not time-critical, such as background log
or metrics processing or initializing certain third party libraries.

 Tasks scheduled through a given
[`Scheduler`](#scheduler) run
in *strict priority order*, meaning the scheduler will always run
\"[`user-blocking`](#dom-taskpriority-user-blocking)\" tasks before
\"[`user-visible`](#dom-taskpriority-user-visible)\" tasks, which in turn always run before
\"[`background`](#dom-taskpriority-background)\" tasks. Continuations have a higher [effective
priority](#scheduler-task-queue-effective-priority) than tasks with the same
[`TaskPriority`](#enumdef-taskpriority).

### 2.2. The `Scheduler` Interface

```
dictionary SchedulerPostTaskOptions {
 AbortSignal signal;
 TaskPriority priority;
 [EnforceRange] unsigned long long delay = 0;
};

callback SchedulerPostTaskCallback = any ();

[Exposed=(Window, Worker)]
interface Scheduler {
 Promise<any> postTask(SchedulerPostTaskCallback callback,
 optional SchedulerPostTaskOptions options = );
 Promise<undefined> yield();
};
```

 The
[`signal`](#dom-schedulerposttaskoptions-signal) option can be either an
[`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal) or a
[`TaskSignal`](#tasksignal),
but is defined as an
[`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal) since it is a superclass of
[`TaskSignal`](#tasksignal).
For cases where the priority might change, a
[`TaskSignal`](#tasksignal)
is needed. But for cases where only cancellation is needed, an
[`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal) would suffice, potentially making it easier to
integrate the API into existing code that uses
[`AbortSignals`](https://dom.spec.whatwg.org/#abortsignal).

`result = scheduler . `[`postTask`](#dom-scheduler-posttask)`( ``callback``, ``options`` )`

: Returns a promise that is fulfilled with the return value of
 `callback` or rejected with the
 [`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal)'s [abort
 reason](https://dom.spec.whatwg.org/#abortsignal-abort-reason), if the task is aborted. If `callback`
 throws an error during execution, the promise returned by
 [`postTask()`](#dom-scheduler-posttask) will be rejected with that error.

 The task's
 [`priority`](#enumdef-taskpriority) is determined by the combination of
 `option`'s
 [`priority`](#dom-schedulerposttaskoptions-priority) and
 [`signal`](#dom-schedulerposttaskoptions-signal):

 - If `option`'s
 [`priority`](#dom-schedulerposttaskoptions-priority) is specified, then that
 [`TaskPriority`](#enumdef-taskpriority) will be used to schedule the task, and the task's
 priority is immutable.

 - Otherwise, if `option`'s
 [`signal`](#dom-schedulerposttaskoptions-signal) is specified and is a
 [`TaskSignal`](#tasksignal) object, then the task's priority is determined by
 `option`'s
 [`signal`](#dom-schedulerposttaskoptions-signal)'s
 [priority](#tasksignal-priority). In this case the task's priority is *dynamic*,
 and can be changed by calling
 [`controller.setPriority()`](#dom-taskcontroller-setpriority) for the associated
 [`TaskController`](#taskcontroller).

 - Otherwise, the task's priority defaults to
 \"[`user-visible`](#dom-taskpriority-user-visible)\".

 If `option`'s
 [`signal`](#dom-schedulerposttaskoptions-signal) is specified, then the
 [`signal`](#dom-schedulerposttaskoptions-signal) is used by the
 [`Scheduler`](#scheduler)
 to determine if the task is aborted.

 If `option`'s
 [`delay`](#dom-schedulerposttaskoptions-delay) is specified and greater than 0, then the execution
 of the task will be delayed for at least
 [`delay`](#dom-schedulerposttaskoptions-delay) milliseconds.

`result = scheduler . `[`yield`](#dom-scheduler-yield)`()`

: Returns a promise that is fulfilled with `undefined` or rejected
 with the
 [`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal)'s [abort
 reason](https://dom.spec.whatwg.org/#abortsignal-abort-reason), if the continuation is aborted.

 The priority of the continuation and the signal used to abort it are
 inherited from the originating task. If the originating task was
 scheduled with via
 [`postTask()`](#dom-scheduler-posttask) with an
 [`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal), then that signal is used to determine if the
 continuation is aborted. The originating task's priority (a
 [`TaskSignal`](#tasksignal) or fixed priority) is also used to determine the
 continuation's priority. If the originating task did not have a
 priority, then
 \"[`user-visible`](#dom-taskpriority-user-visible)\" is used.

A [`Scheduler`](#scheduler)
object has an associated [static priority task queue
map], which is a
[map](https://infra.spec.whatwg.org/#ordered-map) from
([`TaskPriority`](#enumdef-taskpriority), boolean) to [scheduler task
queue](#scheduler-task-queue). This map is initialized to a new empty
[map](https://infra.spec.whatwg.org/#ordered-map).

A [`Scheduler`](#scheduler)
object has an associated [dynamic priority task queue
map], which is a
[map](https://infra.spec.whatwg.org/#ordered-map) from
([`TaskSignal`](#tasksignal), boolean) to [scheduler task
queue](#scheduler-task-queue). This map is initialized to a new empty
[map](https://infra.spec.whatwg.org/#ordered-map).

 We implement *dynamic prioritization* by enqueuing
tasks associated with a specific
[`TaskSignal`](#tasksignal)
into the same [scheduler task
queue](#scheduler-task-queue), and changing that queue's priority in response to
`prioritychange` events. The [dynamic priority task queue
map](#scheduler-dynamic-priority-task-queue-map) holds the [scheduler task
queues](#scheduler-task-queue) whose priorities can change, and the map key is the
[`TaskSignal`](#tasksignal)
which all tasks in the queue are associated with.\
\
The values of the [static priority task queue
map](#scheduler-static-priority-task-queue-map) are [scheduler task
queues](#scheduler-task-queue) whose priorities do not change. Tasks with *static
priorities* --- those that were scheduled with an explicit
[`priority`](#dom-schedulerposttaskoptions-priority) option or a
[`signal`](#dom-schedulerposttaskoptions-signal) option that is null or is an
[`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal) --- are placed in these queues, based on
[`TaskPriority`](#enumdef-taskpriority), which is the key for the map.\
\
An alternative, and logicially equivalent implementation, would be to
maintain a single
per-[`TaskPriority`](#enumdef-taskpriority) [scheduler task
queue](#scheduler-task-queue), and move tasks between [scheduler task
queues](#scheduler-task-queue) in response to a
[`TaskSignal`](#tasksignal)'s
[priority](#tasksignal-priority) changing, inserting based on [enqueue
order](#scheduler-task-enqueue-order). This approach would simplify [selecting the next
scheduler task queue from all
schedulers](#select-the-next-scheduler-task-queue-from-all-schedulers), but make priority changes more complex.

The
[`postTask(``callback``, ``options``)`] method steps are to return the
result of [scheduling a postTask
task](#schedule-a-posttask-task) for
[this](https://webidl.spec.whatwg.org/#this) given `callback` and `options`.

The [`yield()`] method
steps are to return the result of [scheduling a yield
continuation](#schedule-a-yield-continuation) for
[this](https://webidl.spec.whatwg.org/#this).

### 2.3. Definitions

A [scheduler task] is a
[task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) with an additional numeric [enqueue
order]
[item](https://infra.spec.whatwg.org/#struct-item), initially set to 0.

The following [task
sources](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) are defined as [scheduler task
sources], and must only be used for [scheduler
tasks](#scheduler-task).

The [posted task task source]

: This [task
 source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) is used for tasks scheduled through
 [`postTask()`](#dom-scheduler-posttask) or
 [`yield()`](#dom-scheduler-yield).

\

A [scheduler task queue] is a
[struct](https://infra.spec.whatwg.org/#struct) with the following
[items](https://infra.spec.whatwg.org/#struct-item):

[priority]

: A
 [`TaskPriority`](#enumdef-taskpriority).

[is continuation]

: A boolean.

[tasks]

: A
 [set](https://infra.spec.whatwg.org/#ordered-set) of [scheduler
 tasks](#scheduler-task).

[removal steps]

: An algorithm.

\

A [scheduling state] is a
[struct](https://infra.spec.whatwg.org/#struct) with the following
[items](https://infra.spec.whatwg.org/#struct-item):

[abort source]

: An
 [`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal) object or null, initially null.

[priority source]

: A [`TaskSignal`](#tasksignal) object or null, initially null.

\

A [continuation state] is a
[struct](https://infra.spec.whatwg.org/#struct) with the following
[items](https://infra.spec.whatwg.org/#struct-item):

[state map]

: An initially empty
 [map](https://infra.spec.whatwg.org/#ordered-map).

 The [state
map](#continuation-state-state-map) can be implemented as weak map if its keys are
implemented as garbage collected objects.

\

A [task handle] is a
[struct](https://infra.spec.whatwg.org/#struct) with the following
[items](https://infra.spec.whatwg.org/#struct-item):

[task]

: A [scheduler task](#scheduler-task) or null.

[queue]

: A [scheduler task
 queue](#scheduler-task-queue) or null.

[abort steps]

: An algorithm.

[task complete steps]

: An algorithm.

### 2.4. Processing Model

A [scheduler task](#scheduler-task) `t1` is [older
than] [scheduler
task](#scheduler-task)
`t2` if `t1`'s [enqueue
order](#scheduler-task-enqueue-order) less than `t2`'s [enqueue
order](#scheduler-task-enqueue-order).

To [create a scheduler task queue] with
[`TaskPriority`](#enumdef-taskpriority) `priority`, a boolean
`isContinuation`, and an algorithm `removalSteps`:

1. Let `queue` be a new [scheduler task
 queue](#scheduler-task-queue).

2. Set `queue`'s
 [priority](#scheduler-task-queue-priority) to `priority`.

3. Set `queue`'s [is
 continuation](#scheduler-task-queue-is-continuation) to `isContinuation`.

4. Set `queue`'s
 [tasks](#scheduler-task-queue-tasks) to a new empty
 [set](https://infra.spec.whatwg.org/#ordered-set).

5. Set `queue`'s [removal
 steps](#scheduler-task-queue-removal-steps) to `removalSteps`.

6. Return `queue`.

To [create a task handle] given a promise `result` and an
[`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal) or null `signal`:

1. Let `handle` be a new [task
 handle](#task-handle).

2. Set `handle`'s
 [task](#task-handle-task)
 to null.

3. Set `handle`'s
 [queue](#task-handle-queue) to null.

4. Set `handle`'s [abort
 steps](#task-handle-abort-steps) to the following steps:

 1. [Reject](https://webidl.spec.whatwg.org/#reject) `result` with `signal`'s
 [abort
 reason](https://dom.spec.whatwg.org/#abortsignal-abort-reason).

 2. If `task` is not null, then

 1. [Remove](#scheduler-task-queue-remove) `task` from `queue`.

 2. If `queue` is
 [empty](#scheduler-task-queue-empty), then run `queue`'s [removal
 steps](#scheduler-task-queue-removal-steps).

5. Set `handle`'s [task complete
 steps](#task-handle-task-complete-steps) to the following steps:

 1. If `signal` is not null, then
 [remove](https://dom.spec.whatwg.org/#abortsignal-remove) `handle`'s [abort
 steps](#task-handle-abort-steps) from `signal`.

 2. If `queue` is
 [empty](#scheduler-task-queue-empty), then run `queue`'s [removal
 steps](#scheduler-task-queue-removal-steps).

6. Return `handle`.

A [scheduler task
queue](#scheduler-task-queue) `queue`'s [first runnable
task] is the first
[scheduler task](#scheduler-task) in `queue`'s
[tasks](#scheduler-task-queue-tasks) that is
[runnable](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task-runnable).

A [scheduler task
queue](#scheduler-task-queue) `queue`'s [effective
priority] is computed
as the third column of the row matching the `queue`'s
[priority](#scheduler-task-queue-priority) and [is
continuation](#scheduler-task-queue-is-continuation):

Priority

Is Continuation

Effective Priority

\"[`background`](#dom-taskpriority-background)\"

`false`

0

\"[`background`](#dom-taskpriority-background)\"

`true`

1

\"[`user-visible`](#dom-taskpriority-user-visible)\"

`false`

2

\"[`user-visible`](#dom-taskpriority-user-visible)\"

`true`

3

\"[`user-blocking`](#dom-taskpriority-user-blocking)\"

`false`

4

\"[`user-blocking`](#dom-taskpriority-user-blocking)\"

`true`

5

#### 2.4.1. Queueing and Removing Scheduler Tasks

To [queue a scheduler task] on a [scheduler task
queue](#scheduler-task-queue) `queue`, which performs a series of steps
`steps`, given a numeric `enqueue order`, a [task
source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) `source`, and a
[document](https://dom.spec.whatwg.org/#concept-document) `document`:

1. Let `task` be a new [scheduler
 task](#scheduler-task).

2. Set `task`'s [enqueue
 order](#scheduler-task-enqueue-order) to `enqueue order`.

3. Set `task`'s
 [steps](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task-steps) to `steps`.

4. Set `task`'s
 [source](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task-source) to `source`.

5. Set `task`'s
 [document](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task-document) to `document`.

6. Set `task`'s [script evaluation environment settings
 object
 set](https://html.spec.whatwg.org/multipage/webappapis.html#script-evaluation-environment-settings-object-set) to a new empty
 [set](https://infra.spec.whatwg.org/#ordered-set).

7. [Append](https://infra.spec.whatwg.org/#set-append) `task` to `queue`'s
 [tasks](#scheduler-task-queue-tasks).

8. Return `task`.

We should consider refactoring the HTML
spec to add a constructor for
[task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task). One problem is we need the new task to be a [scheduler
task](#scheduler-task) rather
than a
[task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task).

To [remove] a [scheduler
task](#scheduler-task)
`task` from [scheduler task
queue](#scheduler-task-queue) `queue`,
[remove](https://infra.spec.whatwg.org/#list-remove) `task` from `queue`'s
[tasks](#scheduler-task-queue-tasks).

A [scheduler task
queue](#scheduler-task-queue) `queue` is
[empty] if
`queue`'s
[tasks](#scheduler-task-queue-tasks) is
[empty](https://infra.spec.whatwg.org/#list-empty).

#### 2.4.2. Scheduling Tasks and Continuations

To [set the current scheduling state] for `scheduler`
(a [`Scheduler`](#scheduler))
to `state` (a [scheduling
state](#scheduling-state)):

1. Let `eventLoop` be `scheduler`'s [relevant
 agent](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-agent)'s [event
 loop](https://html.spec.whatwg.org/multipage/webappapis.html#concept-agent-event-loop).

2. [Set the continuation state
 value](#set-the-continuation-state-value) for `scheduler` to `state`
 given `eventLoop`.

 Any key can be used for the [state
map](#continuation-state-state-map) as long as it is unique to the
[`Scheduler`](#scheduler).

To [get the current scheduling state] for `scheduler`
(a [`Scheduler`](#scheduler)):

1. Let `eventLoop` be `scheduler`'s [relevant
 agent](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-agent)'s [event
 loop](https://html.spec.whatwg.org/multipage/webappapis.html#concept-agent-event-loop).

2. Return the result of [getting the continuation state
 value](#get-the-continuation-state-value) for `scheduler` given
 `eventLoop`.

To [schedule a postTask task] for
[`Scheduler`](#scheduler)
`scheduler` given a
[`SchedulerPostTaskCallback`](#callbackdef-schedulerposttaskcallback) `callback` and
[`SchedulerPostTaskOptions`](#dictdef-schedulerposttaskoptions) `options`:

1. Let `result` be [a new
 promise](https://webidl.spec.whatwg.org/#a-new-promise).

2. Let `signal` be
 `options`\[\"[`signal`](#dom-schedulerposttaskoptions-signal)\"\] if it
 [exists](https://infra.spec.whatwg.org/#map-exists), or otherwise null.

3. If `signal` is not null and it is
 [aborted](https://dom.spec.whatwg.org/#abortsignal-aborted), then
 [reject](https://webidl.spec.whatwg.org/#reject) `result` with `signal`'s
 [abort
 reason](https://dom.spec.whatwg.org/#abortsignal-abort-reason) and return `result`.

4. Let `state` be a new [scheduling
 state](#scheduling-state).

5. Set `state`'s [abort
 source](#scheduling-state-abort-source) to `signal`.

6. If
 `options`\[\"[`priority`](#dom-schedulerposttaskoptions-priority)\"\]
 [exists](https://infra.spec.whatwg.org/#map-exists), then set `state`'s [priority
 source](#scheduling-state-priority-source) to the result of [creating a fixed priority
 unabortable task
 signal](#create-a-fixed-priority-unabortable-task-signal) given
 `options`\[\"[`priority`](#dom-schedulerposttaskoptions-priority)\"\].

7. Otherwise if `signal` is not null and
 [implements](https://webidl.spec.whatwg.org/#implements) the
 [`TaskSignal`](#tasksignal) interface, then set `state`'s [priority
 source](#scheduling-state-priority-source) to `signal`.

8. If `state`'s [priority
 source](#scheduling-state-priority-source) is null, then set `state`'s [priority
 source](#scheduling-state-priority-source) to the result of [creating a fixed priority
 unabortable task
 signal](#create-a-fixed-priority-unabortable-task-signal) given
 \"[`user-visible`](#dom-taskpriority-user-visible)\".

9. Let `handle` be the result of [creating a task
 handle](#create-a-task-handle) given `result` and `signal`.

10. If `signal` is not null, then
 [add](https://dom.spec.whatwg.org/#abortsignal-add) `handle`'s [abort
 steps](#task-handle-abort-steps) to `signal`.

11. Let `enqueueSteps` be the following steps:

 1. Set `handle`'s
 [queue](#task-handle-queue) to the result of [selecting the scheduler task
 queue](#select-the-scheduler-task-queue) for `scheduler` given
 `state`'s [priority
 source](#scheduling-state-priority-source) and false.

 2. [Schedule a task to invoke an
 algorithm](#schedule-a-task-to-invoke-an-algorithm) for `scheduler` given
 `handle` and the following steps:

 1. Let `eventLoop` be the `scheduler`'s
 [relevant
 agent](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-agent)'s [event
 loop](https://html.spec.whatwg.org/multipage/webappapis.html#concept-agent-event-loop).

 2. [Set the current scheduling
 state](#set-the-current-scheduling-state) for `scheduler` to
 `state`.

 3. Let `callbackResult` be the result of
 [invoking](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `callback` with « » and
 \"`rethrow`\". If that threw an exception, then
 [reject](https://webidl.spec.whatwg.org/#reject) `result` with that. Otherwise,
 [resolve](https://webidl.spec.whatwg.org/#resolve) `result` with
 `callbackResult`.

 4. Set `eventLoop`'s [current continuation
 state](#event-loop-current-continuation-state) to null.

12. Let `delay` be
 `options`\[\"[`delay`](#dom-schedulerposttaskoptions-delay)\"\].

13. If `delay` is greater than 0, then [run steps after a
 timeout](https://html.spec.whatwg.org/multipage/timers-and-user-prompts.html#run-steps-after-a-timeout) given `scheduler`'s [relevant global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global), \"`scheduler-postTask`\", `delay`, and
 the following steps:

 1. If `signal` is null or `signal` is not
 [aborted](https://dom.spec.whatwg.org/#abortsignal-aborted), then run `enqueueSteps`.

14. Otherwise, run `enqueueSteps`.

15. Return `result`.

 The fixed priority unabortable signals created here can
be cached and reused to avoid extra memory allocations.

[Run steps after a
timeout](https://html.spec.whatwg.org/multipage/timers-and-user-prompts.html#run-steps-after-a-timeout) doesn't necessarily account for suspension; see
[whatwg/html#5925](https://github.com/whatwg/html/issues/5925).

To [schedule a yield continuation] for
[`Scheduler`](#scheduler)
`scheduler`:

1. Let `result` be [a new
 promise](https://webidl.spec.whatwg.org/#a-new-promise).

2. Let `inheritedState` be the result of [getting the
 current scheduling
 state](#get-the-current-scheduling-state) for `scheduler`.

3. Let `abortSource` be `inheritedState`'s [abort
 source](#scheduling-state-abort-source) if `inheritedState` is not null, or
 otherwise null.

4. If `abortSource` is not null and `abortSource`
 is
 [aborted](https://dom.spec.whatwg.org/#abortsignal-aborted), then
 [reject](https://webidl.spec.whatwg.org/#reject) `result` with `abortSource`'s
 [abort
 reason](https://dom.spec.whatwg.org/#abortsignal-abort-reason) and return `result`.

5. Let `prioritySource` be `inheritedState`'s
 [priority
 source](#scheduling-state-priority-source) if `inheritedState` is not null, or
 otherwise null.

6. If `prioritySource` is null, then set
 `prioritySource` to the result of [creating a fixed
 priority unabortable task
 signal](#create-a-fixed-priority-unabortable-task-signal) given
 \"[`user-visible`](#dom-taskpriority-user-visible)\".

7. Let `handle` be the result of [creating a task
 handle](#create-a-task-handle) given `result` and
 `abortSource`.

8. If `abortSource` is not null, then
 [add](https://dom.spec.whatwg.org/#abortsignal-add) `handle`'s [abort
 steps](#task-handle-abort-steps) to `abortSource`.

9. Set `handle`'s
 [queue](#task-handle-queue) to the result of [selecting the scheduler task
 queue](#select-the-scheduler-task-queue) for `scheduler` given
 `prioritySource` and true.

10. [Schedule a task to invoke an
 algorithm](#schedule-a-task-to-invoke-an-algorithm) for `scheduler` given
 `handle` and the following steps:

 1. Resolve `result`.

11. Return `result`.

 The fixed priority unabortable signal created here can
be cached and reused to avoid extra memory allocations.

To [select the scheduler task queue] for a
[`Scheduler`](#scheduler)
`scheduler` given a
[`TaskSignal`](#tasksignal)
object `signal` and a boolean `isContinuation`:

1. If `signal` does not [have fixed
 priority](#tasksignal-has-fixed-priority), then

 1. If `scheduler`'s [dynamic priority task queue
 map](#scheduler-dynamic-priority-task-queue-map) does not
 [contain](https://infra.spec.whatwg.org/#map-exists) (`signal`,
 `isContinuation`), then

 1. Let `queue` be the result of [creating a
 scheduler task
 queue](#create-a-scheduler-task-queue) given `signal`'s
 [priority](#tasksignal-priority), `isContinuation`, and the
 following steps:

 1. [Remove](https://infra.spec.whatwg.org/#map-remove) [dynamic priority task queue
 map](#scheduler-dynamic-priority-task-queue-map)\[(`signal`,
 `isContinuation`)\].

 2. Set [dynamic priority task queue
 map](#scheduler-dynamic-priority-task-queue-map)\[(`signal`,
 `isContinuation`)\] to `queue`.

 3. [Add a priority change
 algorithm](#tasksignal-add-a-priority-change-algorithm) to `signal` that runs the
 following steps:

 1. Set `queue`'s
 [priority](#scheduler-task-queue-priority) to `signal`'s
 [`priority`](#dom-tasksignal-priority).

 2. Return [dynamic priority task queue
 map](#scheduler-dynamic-priority-task-queue-map)\[(`signal`,
 `isContinuation`)\].

2. Otherwise

 1. Let `priority` be `signal`'s
 [priority](#tasksignal-priority).

 2. If `scheduler`'s [static priority task queue
 map](#scheduler-static-priority-task-queue-map) does not
 [contain](https://infra.spec.whatwg.org/#map-exists) (`priority`,
 `isContinuation`) , then

 1. Let `queue` be the result of [creating a
 scheduler task
 queue](#create-a-scheduler-task-queue) given `priority`,
 `isContinuation`, and the following steps:

 1. [Remove](https://infra.spec.whatwg.org/#map-remove) [static priority task queue
 map](#scheduler-static-priority-task-queue-map)\[(`priority`,
 `isContinuation`)\].

 2. Set [static priority task queue
 map](#scheduler-static-priority-task-queue-map)\[(`priority`,
 `isContinuation`)\] to `queue`.

 3. Return [static priority task queue
 map](#scheduler-static-priority-task-queue-map)\[(`priority`,
 `isContinuation`)\].

To [schedule a task to invoke an
algorithm] for
[`Scheduler`](#scheduler)
`scheduler` given a [task
handle](#task-handle)
`handle` and an algorithm `steps`:

1. Let `global` be the [relevant global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global) for `scheduler`.

2. Let `document` be `global`'s [associated
 `Document`](https://html.spec.whatwg.org/multipage/window-object.html#concept-document-window) if `global` is a
 [`Window`](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window) object; otherwise null.

3. Let `event loop` be the `scheduler`'s
 [relevant
 agent](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-agent)'s [event
 loop](https://html.spec.whatwg.org/multipage/webappapis.html#concept-agent-event-loop).

4. Let `enqueue order` be `event loop`'s [next
 enqueue
 order](#event-loop-next-enqueue-order).

5. Increment `event loop`'s [next enqueue
 order](#event-loop-next-enqueue-order) by 1.

6. Set `handle`'s
 [task](#task-handle-task) to the result of [queuing a scheduler
 task](#queue-a-scheduler-task) on `handle`'s
 [queue](#task-handle-queue) given `enqueue order`, the [posted task
 task
 source](#posted-task-task-source), and `document`, and that performs the
 following steps:

 1. Run `steps`.

 2. Run `handle`'s [task complete
 steps](#task-handle-task-complete-steps).

Because this algorithm can be called
from [in
parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel) steps, parts of this and other algorithms are racy.
Specifically, the [next enqueue
order](#event-loop-next-enqueue-order) should be updated atomically, and accessing the
[scheduler task
queues](#scheduler-task-queue) should occur atomically. The latter also affects the
event loop task queues (see [this
issue](https://github.com/whatwg/html/issues/6475)).

#### 2.4.3. Selecting the Next Task to Run

A [`Scheduler`](#scheduler)
`scheduler` [has a runnable task] if the result
of [getting the runnable task
queues](#get-the-runnable-task-queues) for `scheduler` is
non-[empty](https://infra.spec.whatwg.org/#list-empty).

To [get the runnable task queues] for a
[`Scheduler`](#scheduler)
`scheduler`:

1. Let `queues` be the result of [getting the
 values](https://infra.spec.whatwg.org/#map-getting-the-values) of `scheduler`'s [static priority task
 queue
 map](#scheduler-static-priority-task-queue-map).

2. [Extend](https://infra.spec.whatwg.org/#list-extend) `queues` with the result of [getting the
 values](https://infra.spec.whatwg.org/#map-getting-the-values) of `scheduler`'s [dynamic priority task
 queue
 map](#scheduler-dynamic-priority-task-queue-map).

3. [Remove](https://infra.spec.whatwg.org/#list-remove) from `queues` any `queue`
 such that `queue`'s
 [tasks](#scheduler-task-queue-tasks) do not contain a
 [runnable](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task-runnable) [scheduler
 task](#scheduler-task).

4. Return `queues`.

To [select the next scheduler task queue from all
schedulers] given an [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop) `event loop`, perform the following steps.
They return a [scheduler task
queue](#scheduler-task-queue) or null if no
[`Scheduler`](#scheduler)
associated with the `event loop` [has a runnable
task](#has-a-runnable-task).

1. Let `queues` be an empty
 [set](https://infra.spec.whatwg.org/#ordered-set).

2. Let `schedulers` be the
 [set](https://infra.spec.whatwg.org/#ordered-set) of all
 [`Scheduler`](#scheduler) objects whose [relevant
 agent's](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-agent) [event
 loop](https://html.spec.whatwg.org/multipage/webappapis.html#concept-agent-event-loop) is `event loop` and that [have a
 runnable task](#has-a-runnable-task).

3. For each `scheduler` in `schedulers`,
 [extend](https://infra.spec.whatwg.org/#list-extend) `queues` with the result of [getting the
 runnable task
 queues](#get-the-runnable-task-queues) for `scheduler`.

4. If `queues` is
 [empty](https://infra.spec.whatwg.org/#list-empty) return null.

5. [Remove](https://infra.spec.whatwg.org/#list-remove) from `queues` any `queue`
 such that `queue`'s [effective
 priority](#scheduler-task-queue-effective-priority) is less than any other
 [item](https://infra.spec.whatwg.org/#list-item) of `queues`.

6. Let `queue` be the [scheduler task
 queue](#scheduler-task-queue) in `queues` whose [first runnable
 task](#scheduler-task-queue-first-runnable-task) is the
 [oldest](#scheduler-task-older-than).\
 [Two tasks cannot have the same age since [enqueue
 order](#scheduler-task-enqueue-order) is unique.]

7. Return `queue`.

 The next task to run is the oldest, highest priority
[runnable](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task-runnable) [scheduler
task](#scheduler-task) from
all [`Scheduler`](#scheduler)s associated with the [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop).

### 2.5. Examples

**TODO**(shaseley): Add examples.

## 3. Controlling Tasks

Tasks scheduled through the
[`Scheduler`](#scheduler)
interface can be controlled with a
[`TaskController`](#taskcontroller) by passing the
[`TaskSignal`](#tasksignal)
provided by
[`controller.signal`](https://dom.spec.whatwg.org/#dom-abortcontroller-signal) as the
[`option`](#dom-schedulerposttaskoptions-signal) when calling
[`postTask()`](#dom-scheduler-posttask). The
[`TaskController`](#taskcontroller) interface supports aborting and changing the priority
of a task or group of tasks.

### 3.1. The `TaskPriorityChangeEvent` Interface

```
[Exposed=(Window, Worker)]
interface TaskPriorityChangeEvent : Event {
 constructor(DOMString type, TaskPriorityChangeEventInit priorityChangeEventInitDict);

 readonly attribute TaskPriority previousPriority;
};

dictionary TaskPriorityChangeEventInit : EventInit {
 required TaskPriority previousPriority;
};
```

`event . `[`previousPriority`](#dom-taskprioritychangeevent-previouspriority)

: Returns the
 [`TaskPriority`](#enumdef-taskpriority) of the corresponding
 [`TaskSignal`](#tasksignal) prior to this `prioritychange` event.

 The new
 [`TaskPriority`](#enumdef-taskpriority) can be read with `event.target.priority`.

The [`previousPriority`] getter steps are to return the value
that the corresponding attribute was initialized to.

### 3.2. The `TaskController` Interface

```
dictionary TaskControllerInit {
 TaskPriority priority = "user-visible";
};

[Exposed=(Window,Worker)]
interface TaskController : AbortController {
 constructor(optional TaskControllerInit init = );

 undefined setPriority(TaskPriority priority);
};
```

[`TaskController`](#taskcontroller)'s
[`signal`](https://dom.spec.whatwg.org/#dom-abortcontroller-signal) getter, which is inherited from
[`AbortController`](https://dom.spec.whatwg.org/#abortcontroller), returns a
[`TaskSignal`](#tasksignal)
object.

`controller = new `[`TaskController`](#dom-taskcontroller-taskcontroller)`( ``init`` )`

: Returns a new
 [`TaskController`](#taskcontroller) whose
 [`signal`](https://dom.spec.whatwg.org/#dom-abortcontroller-signal) is set to a newly created
 [`TaskSignal`](#tasksignal) with its
 [`priority`](#dom-tasksignal-priority) initialized to `init`'s
 [`priority`](#dom-taskcontrollerinit-priority).

`controller . `[`setPriority`](#dom-taskcontroller-setpriority)`( ``priority`` )`

: Invoking this method will change the associated
 [`TaskSignal`](#tasksignal)'s
 [priority](#tasksignal-priority), signal the priority change to any observers, and
 cause `prioritychange` events to be dispatched.

[`new TaskController(``init``)`]
constructor steps are:

1. Let `signal` be a new
 [`TaskSignal`](#tasksignal) object.

2. Set `signal`'s
 [priority](#tasksignal-priority) to
 `init`\[\"[`priority`](#dom-taskcontrollerinit-priority)\"\].

3. Set [this's](https://webidl.spec.whatwg.org/#this)
 [signal](https://dom.spec.whatwg.org/#abortcontroller-signal) to `signal`.

[`setPriority(``priority``)`] method steps are to [signal priority
change](#tasksignal-signal-priority-change) on
[this](https://webidl.spec.whatwg.org/#this)'s
[signal](https://dom.spec.whatwg.org/#abortcontroller-signal) given `priority`.

### 3.3. The `TaskSignal` Interface

```
dictionary TaskSignalAnyInit {
 (TaskPriority or TaskSignal) priority = "user-visible";
};

[Exposed=(Window, Worker)]
interface TaskSignal : AbortSignal {
 [NewObject] static TaskSignal _any(sequence<AbortSignal> signals, optional TaskSignalAnyInit init = );

 readonly attribute TaskPriority priority;

 attribute EventHandler onprioritychange;
};
```

 [`TaskSignal`](#tasksignal) inherits from
[`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal) and can be used in APIs that accept an
[`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal). Additionally,
[`postTask()`](#dom-scheduler-posttask) accepts an
[`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal), which can be useful if dynamic prioritization is not
needed.

`TaskSignal . `[`any`](#dom-tasksignal-any)`(``signals``, ``init``)`
: Returns a [`TaskSignal`](#tasksignal) instance which will be aborted if any of
 `signals` is aborted. Its [abort
 reason](https://dom.spec.whatwg.org/#abortsignal-abort-reason) will be set to whichever one of
 `signals` caused it to be aborted. The signal's
 [priority](#tasksignal-priority) will be determined by `init`'s
 [`priority`](#dom-tasksignalanyinit-priority), which can either be a fixed
 [`TaskPriority`](#enumdef-taskpriority) or a
 [`TaskSignal`](#tasksignal), in which case the new signal's
 [priority](#tasksignal-priority) will change along with this signal.

`signal . `[`priority`](#dom-tasksignal-priority)

: Returns the
 [`TaskPriority`](#enumdef-taskpriority) of the signal.

A [`TaskSignal`](#tasksignal) object has an associated
[priority] (a
[`TaskPriority`](#enumdef-taskpriority)).

A [`TaskSignal`](#tasksignal) object has an associated [priority
changing] (a
[boolean](https://infra.spec.whatwg.org/#boolean)), which is intially set to false.

A [`TaskSignal`](#tasksignal) object has associated [priority change
algorithms], (a
[set](https://infra.spec.whatwg.org/#ordered-set) of algorithms that are to be executed when its
[priority
changing](#tasksignal-priority-changing) value is true), which is initially empty.

A [`TaskSignal`](#tasksignal) object has an associated [source
signal] (a weak refernece to a
[`TaskSignal`](#tasksignal)
that the object is dependent on for its
[priority](#tasksignal-priority)), which is initially null.

A [`TaskSignal`](#tasksignal) object has associated [dependent
signals] (a weak
[set](https://infra.spec.whatwg.org/#ordered-set) of
[`TaskSignal`](#tasksignal)
objects that are dependent on the object for their
[priority](#tasksignal-priority)), which is initially empty.

A [`TaskSignal`](#tasksignal) object has an associated
[dependent] (a boolean), which is initially false.

------------------------------------------------------------------------

The [`priority`] getter steps are to
return [this](https://webidl.spec.whatwg.org/#this)'s
[priority](#tasksignal-priority).

The [`onprioritychange`] attribute is an [event handler IDL
attribute](https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-idl-attributes) for the `onprioritychange` [event
handler](https://html.spec.whatwg.org/multipage/webappapis.html#event-handlers), whose [event handler event
type](https://html.spec.whatwg.org/multipage/webappapis.html#event-handler-event-type) is
[`prioritychange`].

The static
[`any(``signals``, ``init``)`] method steps are to
return the result of [creating a dependent task
signal](#create-a-dependent-task-signal) from `signals`, `init`, and the
[current
realm](https://tc39.es/ecma262/#current-realm).

------------------------------------------------------------------------

A [`TaskSignal`](#tasksignal) [has fixed priority] if it is a
[dependent](#tasksignal-dependent) signal with a null [source
signal](#tasksignal-source-signal).

To [add a priority change
algorithm] `algorithm`
to a [`TaskSignal`](#tasksignal) object `signal`,
[append](https://infra.spec.whatwg.org/#set-append) `algorithm` to `signal`'s
[priority change
algorithms](#tasksignal-priority-change-algorithms).

To [create a dependent task signal] from a
[list](https://infra.spec.whatwg.org/#list) of
[`AbortSignal`](https://dom.spec.whatwg.org/#abortsignal) objects `signals`, a
[`TaskSignalAnyInit`](#dictdef-tasksignalanyinit) `init`, and a `realm`:

1. Let `resultSignal` be the result of [creating a dependent
 signal](https://dom.spec.whatwg.org/#create-a-dependent-abort-signal) from `signals` using the
 [`TaskSignal`](#tasksignal) interface and `realm`.

2. Set `resultSignal`'s
 [dependent](#tasksignal-dependent) to true.

3. If
 `init`\[\"[`priority`](#dom-tasksignalanyinit-priority)\"\] is a
 [`TaskPriority`](#enumdef-taskpriority), then:

 1. Set `resultSignal`'s
 [priority](#tasksignal-priority) to
 `init`\[\"[`priority`](#dom-tasksignalanyinit-priority)\"\].

4. Otherwise:

 1. Let `sourceSignal` be
 `init`\[\"[`priority`](#dom-tasksignalanyinit-priority)\"\].

 2. Set `resultSignal`'s
 [priority](#tasksignal-priority) to `sourceSignal`'s
 [priority](#tasksignal-priority).

 3. If `sourceSignal` does not [have fixed
 priority](#tasksignal-has-fixed-priority), then:

 1. If `sourceSignal`'s
 [dependent](#tasksignal-dependent) is true, then set `sourceSignal`
 to `sourceSignal`'s [source
 signal](#tasksignal-source-signal).

 2. Assert: `sourceSignal` is not
 [dependent](#tasksignal-dependent).

 3. Set `resultSignal`'s [source
 signal](#tasksignal-source-signal) to a weak reference to
 `sourceSignal`.

 4. [Append](https://infra.spec.whatwg.org/#set-append) `resultSignal` to
 `sourceSignal`'s [dependent
 signals](#tasksignal-dependent-signals).

5. Return `resultSignal`.

To [signal priority change] on a
[`TaskSignal`](#tasksignal)
object `signal`, given a
[`TaskPriority`](#enumdef-taskpriority) `priority`:

1. If `signal`'s [priority
 changing](#tasksignal-priority-changing) is true, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw) a
 \"[`NotAllowedError`](https://webidl.spec.whatwg.org/#notallowederror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

2. If `signal`'s
 [priority](#tasksignal-priority) equals `priority` then return.

3. Set `signal`'s [priority
 changing](#tasksignal-priority-changing) to true.

4. Let `previousPriority` be `signal`'s
 [priority](#tasksignal-priority).

5. Set `signal`'s
 [priority](#tasksignal-priority) to `priority`.

6. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `algorithm` of `signal`'s
 [priority change
 algorithms](#tasksignal-priority-change-algorithms), run `algorithm`.

7. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [`prioritychange`](#eventdef-tasksignal-prioritychange) at `signal` using
 [`TaskPriorityChangeEvent`](#taskprioritychangeevent), with its
 [`previousPriority`](#dom-taskprioritychangeevent-previouspriority) attribute initialized to
 `previousPriority`.

8. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `dependentSignal` of
 `signal`'s [dependent
 signals](#tasksignal-dependent-signals), [signal priority
 change](#tasksignal-signal-priority-change) on `dependentSignal` with
 `priority`.

9. Set `signal`'s [priority
 changing](#tasksignal-priority-changing) to false.

To [create a fixed priority unabortable task
signal] given
[`TaskPriority`](#enumdef-taskpriority) `priority` and a
[realm](https://tc39.es/ecma262/multipage/executable-code-and-execution-contexts.html#realm) `realm`.

1. Let `init` be a new
 [`TaskSignalAnyInit`](#dictdef-tasksignalanyinit).

2. Set
 `init`\[\"[`priority`](#dom-tasksignalanyinit-priority)\"\] to `priority`.

3. Return the result of [creating a dependent task
 signal](#create-a-dependent-task-signal) from « », `init`, and
 `realm`.

#### 3.3.1. Garbage Collection

A [dependent](#tasksignal-dependent) [`TaskSignal`](#tasksignal) object must not be garbage collected while its [source
signal](#tasksignal-source-signal) is non-null and it has registered event listeners for
its
[`prioritychange`](#eventdef-tasksignal-prioritychange) event or its [priority change
algorithms](#tasksignal-priority-change-algorithms) is non-empty.

### 3.4. Examples

**TODO**(shaseley): Add examples.

## 4. Modifications to Other Standards

### 4.1. The HTML Standard

#### 4.1.1. `WindowOrWorkerGlobalScope`

Each object implementing the
[`WindowOrWorkerGlobalScope`](https://html.spec.whatwg.org/multipage/webappapis.html#windoworworkerglobalscope) mixin has a corresponding
[scheduler], which
is initialized as a new
[`Scheduler`](#scheduler).

```
partial interface mixin WindowOrWorkerGlobalScope {
 [Replaceable] readonly attribute Scheduler scheduler;
};
```

The [`scheduler`] attribute's getter steps are to return
[this](https://webidl.spec.whatwg.org/#this)'s
[scheduler](#windoworworkerglobalscope-scheduler).

#### [4.1.2. ][[Event loop: definitions](https://html.spec.whatwg.org/multipage/webappapis.html#definitions-3)]
Replace: For each [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop), every [task
source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) must be associated with a specific [task
queue](https://html.spec.whatwg.org/multipage/webappapis.html#task-queue).

With: For each [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop), every [task
source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) that is not a [scheduler task
source](#scheduler-task-sources) must be associated with a specific [task
queue](https://html.spec.whatwg.org/multipage/webappapis.html#task-queue).

Add: An [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop) has a numeric [next enqueue
order] which is initialized to
1.

 The [next enqueue
order](#event-loop-next-enqueue-order) is a strictly increasing number that is used to
determine task execution order across [scheduler task
queues](#scheduler-task-queue) of the same
[`TaskPriority`](#enumdef-taskpriority) across all
[`Scheduler`](#scheduler)s
associated with the same [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop). A timestamp would also suffice as long as it is
guaranteed to be strictly increasing and unique.

Add: An [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop) has a [current continuation
state] (a [continuation
state](#continuation-state)
or null), which is initially null.

Add the following algorithms:

To [set the continuation state value] for `key` to
`value` given an `eventLoop` (an [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop)):

1. If `eventLoop`'s [current continuation
 state](#event-loop-current-continuation-state) is null, then set `eventLoop`'s [current
 continuation
 state](#event-loop-current-continuation-state) to a new [continuation
 state](#continuation-state).

2. Let `continuationState` be `eventLoop`'s
 [current continuation
 state](#event-loop-current-continuation-state).

3. Assert: `continuationState`'s [state
 map](#continuation-state-state-map)\[`key`\] does not
 [exist](https://infra.spec.whatwg.org/#map-exists).

4. Set `continuationState`'s [state
 map](#continuation-state-state-map)\[`key`\] to `value`.

To [get the continuation state value] for `key` given
an `eventLoop` (an [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop)):

1. Let `continuationState` be `eventLoop`'s
 [current continuation
 state](#event-loop-current-continuation-state).

2. If `continuationState` is not null and
 `continuationState`'s [state
 map](#continuation-state-state-map)\[`key`\]
 [exists](https://infra.spec.whatwg.org/#map-exists), then return `continuationState`'s
 [state
 map](#continuation-state-state-map)\[`key`\], otherwise return null.

#### [4.1.3. ][[Event loop: processing model](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop-processing-model)]
Add the following steps to the event loop processing steps, before step
2:

1. Let `queues` be the
 [set](https://infra.spec.whatwg.org/#ordered-set) of the [event
 loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop)'s [task
 queues](https://html.spec.whatwg.org/multipage/webappapis.html#task-queue) that contain at least one
 [runnable](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task-runnable)
 [task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task).

2. Let `schedulerQueue` be the result of [selecting the next
 scheduler task queue from all
 schedulers](#select-the-next-scheduler-task-queue-from-all-schedulers).

Modify step 2 to read:

1. If `schedulerQueue` is not null or `queues` is
 not
 [empty](https://infra.spec.whatwg.org/#list-empty):

Modify step 2.1 to read:

1. Let `taskQueue` be one of the following, chosen in an
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) manner:

 - If `queues` is not
 [empty](https://infra.spec.whatwg.org/#list-empty), one of the [task
 queues](https://html.spec.whatwg.org/multipage/webappapis.html#task-queue) in `queues`, chosen in an
 [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) manner.

 - `schedulerQueue`'s
 [tasks](#scheduler-task-queue-tasks), if `schedulerQueue` is not null.

 the HTML specification enables per-[task
source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) prioritization by making the selection of the next
[task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task)'s [task
queue](https://html.spec.whatwg.org/multipage/webappapis.html#task-queue) in the event loop processing steps
[implementation-defined](https://infra.spec.whatwg.org/#implementation-defined). Similarly, this specification makes selecting between
the next [`Scheduler`](#scheduler) task and the next task from an [event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop)'s [task
queues](https://html.spec.whatwg.org/multipage/webappapis.html#task-queue)
[implementation-defined](https://infra.spec.whatwg.org/#implementation-defined), which provides UAs with the most scheduling
flexibility.\
\
But the intent of this specification is that the
[`TaskPriority`](#enumdef-taskpriority) of [`Scheduler`](#scheduler) tasks would influence the event loop priority.
Specifically,
\"[`background`](#dom-taskpriority-background)\" tasks and continuations are typically considered less
important than most other event loop tasks, while
\"[`user-blocking`](#dom-taskpriority-user-blocking)\" tasks and continuations, as well as
\"[`user-visible`](#dom-taskpriority-user-visible)\" continuations (but not tasks), are typically
considered to be more important.\
\
One strategy is to run
[`Scheduler`](#scheduler)
tasks with an [effective
priority](#scheduler-task-queue-effective-priority) of 3 or higher with an elevated priority, e.g. lower
than input, rendering, and other *urgent* work, but higher than most
other [task
sources](https://html.spec.whatwg.org/multipage/webappapis.html#task-source). [`Scheduler`](#scheduler) tasks with an [effective
priority](#scheduler-task-queue-effective-priority) of 0 or 1 could be run only when no other tasks in an
[event
loop](https://html.spec.whatwg.org/multipage/webappapis.html#event-loop)'s [task
queues](https://html.spec.whatwg.org/multipage/webappapis.html#task-queue) are
[runnable](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task-runnable), and
[`Scheduler`](#scheduler)
tasks with an [effective
priority](#scheduler-task-queue-effective-priority) of 2 could be scheduled like other scheduling-related
[task
sources](https://html.spec.whatwg.org/multipage/webappapis.html#task-source), e.g. the [timer task
source](https://html.spec.whatwg.org/multipage/timers-and-user-prompts.html#timer-task-source).

The `taskQueue` in this step
will either be a
[set](https://infra.spec.whatwg.org/#ordered-set) of
[tasks](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) or a
[set](https://infra.spec.whatwg.org/#ordered-set) of [scheduler
tasks](#scheduler-task). The
steps that follow only
[remove](https://infra.spec.whatwg.org/#list-remove) an
[item](https://infra.spec.whatwg.org/#list-item), so they are *roughly* compatible. Ideally, there would
be a common task queue interface that supports a `pop()` method that
would return a plain
[task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task), but that would involve a fair amount of refactoring.

#### [4.1.4. ][[Event Loop: Queuing Tasks](https://html.spec.whatwg.org/#queuing-tasks)]
Change the [To queue a
microtask](https://html.spec.whatwg.org/#queue-a-microtask) algorithm to
accept an optional boolean `ignoreContinuationState` (default
false).

Change Step 5 to the following:

1. Let `continuationState` be null.

2. If `ignoreContinuationState` is false and
 `eventLoop`'s [current continuation
 state](#event-loop-current-continuation-state) is not null, then set
 `continuationState` to the result of
 [cloning](https://infra.spec.whatwg.org/#list-clone) `event loop`'s [current continuation
 state](#event-loop-current-continuation-state).

3. Set `microtask`'s
 [steps](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task-steps) to the following:

 1. If `ignoreContinuationState` is false, then set
 `eventLoop`'s [current continuation
 state](#event-loop-current-continuation-state) to `continuationState`.

 2. Run `steps`.

 3. If `ignoreContinuationState` is false, then set
 `eventLoop`'s [current continuation
 state](#event-loop-current-continuation-state) to null.

#### [4.1.5. ][[HostMakeJobCallback(callable)](https://html.spec.whatwg.org/multipage/webappapis.html#hostmakejobcallback)]
Add the following before step 5:

1. Let `event loop` be
 `incumbent settings``'s `[`realm`](https://html.spec.whatwg.org/multipage/webappapis.html#environment-settings-object's-realm)`’s `[`agent`](https://html.spec.whatwg.org/multipage/webappapis.html#realm's-agent)`’s `[`event loop`](https://html.spec.whatwg.org/multipage/webappapis.html#concept-agent-event-loop)`.`

2. Let `state` be the result of
 [cloning](https://infra.spec.whatwg.org/#list-clone) `event loop`'s [current continuation
 state](#event-loop-current-continuation-state) if [current continuation
 state](#event-loop-current-continuation-state) is not null, or otherwise null.

Modify step 5 to read:

1. Return the JobCallback Record { \[\[Callback\]\]:
 `callable`, \[\[HostDefined\]\]: {
 \[\[IncumbentSettings\]\]: `incumbent settings`,
 \[\[ActiveScriptContext\]\]: `script execution context`,
 \[\[ContinuationState\]\]: `state` } }.

#### [4.1.6. ][[HostCallJobCallback(callback, V, argumentsList)](https://html.spec.whatwg.org/multipage/webappapis.html#hostcalljobcallback)]
Add the following steps before step 5:

1. Let `event loop` be
 `incumbent settings``'s `[`realm`](https://html.spec.whatwg.org/multipage/webappapis.html#environment-settings-object's-realm)`’s `[`agent`](https://html.spec.whatwg.org/multipage/webappapis.html#realm's-agent)`’s `[`event loop`](https://html.spec.whatwg.org/multipage/webappapis.html#concept-agent-event-loop)`.`

2. Set `event loop`'s [current continuation
 state](#event-loop-current-continuation-state) to
 `callback`.\[\[HostDefined\]\].\[\[ContinuationState\]\].

Add the following after step 7:

1. Set `event loop`'s [current continuation
 state](#event-loop-current-continuation-state) to null.

#### [4.1.7. ][[HostEnqueuePromiseJob(job, realm)](https://html.spec.whatwg.org/multipage/webappapis.html#hostenqueuepromisejob)]
Change step 2 to:

1. Queue a microtask to perform the following steps with
 `ignoreContinuationState` set to true:

### [4.2. ][[`requestIdleCallback()`](https://w3c.github.io/requestidlecallback/)]
#### [4.2.1. ][[Invoke idle callbacks algorithm](https://w3c.github.io/requestidlecallback/#invoke-idle-callbacks-algorithm)]
Add the following step before step 3.3:

1. Let `realm` be the [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm) for `window`.

2. Let `state` be a new [scheduling
 state](#scheduling-state).

3. Set `state`'s [priority
 source](#scheduling-state-priority-source) to the result of [creating a fixed priority
 unabortable task
 signal](#create-a-fixed-priority-unabortable-task-signal) given
 \"[`background`](#dom-taskpriority-background)\" and `realm`.

4. Let `scheduler` be the
 [`Scheduler`](#scheduler) whose [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm) is `realm`.

5. [Set the current scheduling
 state](#set-the-current-scheduling-state) for `scheduler` to `state`.

Add the following after step 3.3:

1. Set `event loop`'s [current continuation
 state](#event-loop-current-continuation-state) to null.

## 5. Security Considerations

::: non-normative
*This section is non-normative.*

The main security consideration for the APIs defined in this
specification is whether or not any information is potentially leaked
between origins by timing-based side-channel attacks.

### 5.1. `postTask` as a High-Resolution Timing Source

::: non-normative
This API cannot be used as a high-resolution timing source. Like
[`setTimeout()`](https://html.spec.whatwg.org/multipage/timers-and-user-prompts.html#dom-settimeout)'s timeout value,
[`postTask()`](#dom-scheduler-posttask)'s
[`delay`](#dom-schedulerposttaskoptions-delay) is expressed in whole milliseconds (the minimum
non-zero delay being 1 ms), so callers cannot express any timing more
precise than 1 ms. Further, since tasks are queued when their delay
expires and not run instantly, the precision available to callers is
further reduced.

### 5.2. Monitoring Another Origin's Tasks

::: non-normative
The second consideration is whether
[`postTask()`](#dom-scheduler-posttask) or
[`yield()`](#dom-scheduler-yield) leak any information about other origins\' tasks. We
consider an attacker running on one origin trying to obtain information
about code executing in another origin (and hence in a separate event
loop) that is scheduled in the same thread in a browser.

Because a thread within a UA can only run tasks from one event loop at a
time, an attacker might be able to gain information about tasks running
in another event loop by monitoring when their tasks run. For example,
an attacker could flood the system with tasks and expect them to run
consecutively; if there are large gaps in between, then the attacker
could infer that another task ran, potentially in a different event
loop. The information exposed in such a case would depend on
implementation details, and implementations can reduce the amount of
information as described below.

**What Information Might Be Gained?**\
Concretely, an attacker would be able to detect when other tasks are
executed by the browser by either flooding the system with tasks or by
recursively scheduling tasks. This is a [known
attack](https://www.usenix.org/conference/usenixsecurity17/technical-sessions/presentation/vila)
that can be executed with existing APIs like
[`postMessage()`](https://html.spec.whatwg.org/multipage/web-messaging.html#dom-window-postmessage-options). The tasks that run instead of the attacker's can be
tasks in other event loops as well as other tasks in the attacker's
event loop, including internal UA tasks (e.g. garbage collection).

Assuming the attacker can determine with a high degree of probability
that the task executing is in another event loop, then the question
becomes what additional information can the attacker learn? Since
inter-event-loop task selection is not specified, this information will
be implementation-dependent and depends on how UAs order tasks between
event loops. But UAs that use a prioritization scheme that treats event
loops sharing a thread as a single event loop are vulnerable to exposing
more information.

It is helpful to think about the *set of potential tasks* that a UA
might choose instead of the attacker's, which corresponds to the
information gained. When an attacker floods the system with tasks, the
set of possible tasks would be anything the UA deems to be higher
priority at that moment. This could be the result of a static
prioritization scheme, e.g. input is always highest priority, network is
second highest, etc., or this could be more dynamic, e.g. the UA
occasionally chooses to run tasks from other task sources depending on
how long they've been starved. Using a dynamic scheme increases the set
of potential task which in turn decreases the fidelity of the
information.

[`postTask()`](#dom-scheduler-posttask) and
[`yield()`](#dom-scheduler-yield) support prioritization for the tasks and continuations
they schedule. How these tasks are interleaved with other task sources
is also implementation-dependent, however it might be possible for an
attacker to further reduce the set of potential tasks that can run
instead of its own by leveraging this priority. For example, if a UA
uses a simple static prioritization scheme spanning all event loops in a
thread, then using
\"[`user-blocking`](#dom-taskpriority-user-blocking)\"
[`postTask()`](#dom-scheduler-posttask) tasks or
\"[`user-visible`](#dom-taskpriority-user-visible)\" and higher priority
[`yield()`](#dom-scheduler-yield) continuations --- which are meant to have a higher
event loop priority --- instead of
[`postMessage()`](https://html.spec.whatwg.org/multipage/web-messaging.html#dom-window-postmessage-options) tasks might decrease this set, depending on their
relative prioritization and what runs between.

**What Mitigations are Possible?**\
There are mitigations that implementers can consider to minimize the
risk:

- Where possible, isolate cross-origin event loops by running them in
 different threads. This type of attack depends on the event loops
 sharing a thread.

- Use an inter-event-loop scheduling policy that is not strictly based
 on priority. For example, an implementation might use round-robin or
 fair-scheduling between event loops to prevent leaking information
 about task priority. Another possibility is to ensure lower priority
 tasks are periodically cycled in to prevent inferring priority
 information.

## 6. Privacy Considerations

::: non-normative
*This section is non-normative.*

We have evaluated the APIs defined in this specification from a privacy
perspective and do not believe there to be any privacy considerations.
