# What wakes an event loop

A loop with nothing to do sleeps: a page's (`src/browser/event_loop.zig`, `runOnceBlocking`) until its next deadline, a worker's
(`src/html/worker_event_loop.zig`, `turn`) without any limit. Nobody looks once a millisecond any more, so **news that another
thread brings and that wakes nobody is never heard of**. In a worker that is a promise which stands open for good. In a page it comes a
second or two late, or not at all, since the loop still turns a few times for steps of its own.

That is how the end of a parse was lost (GitHub #1285): it had been found by a loop that looked once a millisecond for another reason.

## The rule

1. Who brings the news makes it readable first and wakes the loop after: `TaskSink.post` for a task, `TaskSink.notify` for something
   that the turn asks for.
2. The turn reads the wake word before it looks at anything, and its wait ends at once if the word has moved since
   (`TaskSink.wakeWord`, `waitForWorkSince`).
3. What nobody can tell of bounds the wait, and only while somebody waits for it: `waitCapMs` in a page's loop, `waitBound` in a
   worker's, `AgentFetches.sleepBoundMs` for both.

Whoever lets a turn look at one thing more adds its row here, with a test in which the loop sleeps before the news comes.

## What a turn of either loop looks at

| What | Who changes it | What wakes the loop | Test |
|---|---|---|---|
| tasks from other threads: a message of a worker or a port, a lock, a storage event, the answer of IndexedDB or of an image's decode, an event of the system, a command of DevTools or of the host | any thread | `TaskSink.post`, `postUrgent` | `tests/runtime/task_sink_test.zig`, `tests/html/rep2_window_wake_test.zig`, `tests/html/tabclose1_idle_loop_test.zig` |
| the engine's tasks | the engine's threads, or another agent (`Atomics.notify`) | the task runner's post (`wakeEngineLoop`); a task for later is a deadline (`nextEngineTaskDelay`) | `tests/v8/bf1_engine_tasks_test.zig`, `tests/browser/oom422_window_agent_wake_test.zig` (a page), `tests/html/evt657_sleeping_loop_test.zig` (a worker) |
| the engine's work in the background, which ends without a word | the engine's threads | nobody: asked for once a millisecond while there is any (`hasPendingEngineWork`) | `tests/html/webassembly_streaming_test.zig` |
| a parse that reads a text as it comes: whether it has stopped, and its thread, once nobody waits for it | the parse's thread | `parseStopped` (`src/runtime/engines/v8/protocol_script_stream.zig`) | `tests/v8/evt657_script_stream_wake_test.zig`, `tests/html/evt657_parsed_answer_test.zig` (a page), `tests/html/evt657_sleeping_loop_test.zig` (a worker) |
| the same for whom the engine tells of the end (`engine.ScriptStreamEnded`): a script's fetch, whose text another thread parses. The loop has pending work until then (`TaskSink.addSource`) | the parse's thread | the same wake; the steps run with the engine's tasks | `tests/html/bst598_script_parse_test.zig` |
| a place among the parses that the process runs at a time | any agent | nobody: asked for once a frame while an answer waits for one | `tests/fetch/evt657_fetch_wakes_test.zig` |
| a request's answer, its body and its end; whether a request has left | the network thread | `Port.post` (`src/fetch/network/scheduler.zig`) | `tests/fetch/netthread1_progress_test.zig`, `tests/html/evt657_open_request_test.zig` (a page), `tests/html/evt657_sleeping_loop_test.zig` (a worker) |
| the same, when there was no memory to list it or to take it | the network thread | nobody: asked for once a frame (`leftNewsBehind`) | `tests/html/clk574_frame_clock_oom_rearm_test.zig` |
| a service worker's answer | the service worker's thread | `Call.answer`, by the `Waker` that `Call.watch` gave it | `tests/fetch/evt657_fetch_wakes_test.zig`, `tests/html/evt657_open_request_test.zig` |
| the requests that a worker of the Browser has left to the window agent as it ended, and what the network brings for them after | the worker's thread; the network thread | `LeftFetches.leave` (`src/fetch/algorithms/left_fetches.zig`), by the agent's `Waker`; the port that they came with, which nudges the agent's own (`Port.nudge`) | `tests/fetch/parse2_left_fetches_test.zig` |
| a body that another thread writes, and its end | the writer's thread | `BodyRelay.write` and `close`, by `watchBody` | the same two, `tests/html/workers/evt657_worker_open_request_test.zig` |
| whether another thread still reads a request's body | the reader's thread | `BodyRelay`, by `watchReader` | `tests/fetch/evt657_fetch_wakes_test.zig` |
| the HTTP cache's store of a response that another fetch brings | any agent's thread | nobody: asked for once a millisecond while a fetch waits for one | `tests/fetch/evt657_fetch_wakes_test.zig` |
| what a fetch waits for from its own agent: a preload's answer, the end of a request's body | the loop's own thread | a task that ran before the turn's look at the fetches needs none. After it: no sleep in a worker's turn that ran one, a millisecond's at most in a page's; and one more look after each step that a fetch took (`stirred`) | `tests/html/workers/evt657_worker_open_request_test.zig`, `tests/fetch/evt657_fetch_wakes_test.zig` |
| whether the agent is to end | the host's thread | `BrowserHost.endPages`: the flag, then a wake | `tests/html/evt657_sleeping_loop_test.zig` |
| tasks in the queue, trees to tear down, changes that no task's end has looked at | the loop's own thread | no sleep while there are any | `src/browser/event_loop.zig` |
| deadlines: timers, idle periods, the frame clock when it had no memory, the end of a kept request's time | the clock | they bound the wait | `tests/html/rep2_window_wake_test.zig`, `tests/html/idle3_network_idleness_test.zig`, `tests/html/clk574_frame_clock_oom_rearm_test.zig`, `tests/fetch/evt657_fetch_wakes_test.zig` |

## A page's loop only

| What | Who changes it | What wakes the loop | Test |
|---|---|---|---|
| the memory that an idle loop gives back; whether another Browser's release still runs | the clock; the release's thread | the next step's time bounds the wait; the other's end tells nobody and is asked for every 100 ms (`release_running_recheck_ns`) | `tests/browser/hard1_browser_heap_loop_test.zig`, `src/browser/memory_release.zig` |
| what the loop's driver waits for (`SpinGoal`): a load's end, the stop of a host | tasks of the loop | the task itself; a goal that time alone changes names its moment (`next_look`) | `tests/html/tabclose1_idle_loop_test.zig` |

## A worker's loop only

| What | Who changes it | What wakes the loop | Test |
|---|---|---|---|
| whether it is closing or suspended | its owner's thread | `WorkerLink.terminate`, `suspendExecution`, `resumeFromSuspension`: the flag, then a wake | `tests/html/workers/worker_thread_test.zig`, `tests/html/bfw2_worker_suspension_loop_test.zig` |
| DevTools' tasks for it | DevTools' thread | the task goes to its channel, then a post to the sink | `tests/html/workers/worker_inspector_wake_test.zig` |
| how much waits for it while it is suspended | whoever sends it something | `TaskSink.chargeHeld`, then a wake | `tests/dom/bfw2_port_hold_test.zig` |

## What the loop's own thread does

It needs no wake, as long as a turn looks again before it sleeps. Whether tasks, trees, timers or changes wait is asked at the wait
itself; only the fetches are looked at before, once a turn. So each thing that the thread runs has its place on one side of that look:

- Before it, in the same turn: the tasks in the queue, those that other threads posted (a host's and DevTools' commands and the system's
  events are such tasks, and a worker's commands from DevTools come first of all), the engine's tasks, each with its microtasks, and the
  trees that are torn down.
- Between it and the sleep: the background tasks of the page's or the worker's scheduler, and in a page what was posted meanwhile and the
  start of an idle period. A worker's turn does not sleep after one, a page's a millisecond at most.
- After the sleep: the timers and the last microtask checkpoint. And between two turns: what a host does on this thread. The next turn
  looks before it sleeps.
