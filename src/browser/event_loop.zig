//! The Browser's event loop (HTML 8.1.7): the host's, for the page's agent.
//!
//! An event loop is the host's - its task queues, its timers, the network
//! it waits on - and runs the engine only through the agent operations: the
//! microtask checkpoint (engine.performMicrotaskCheckpoint), the work the
//! engine posts for itself (engine.runEngineTasks: an asynchronous
//! WebAssembly compile's result, FinalizationRegistry cleanup) and the
//! microtask queue (engine.queueMicrotask). It was the V8 adapter's
//! V8EventLoop; that one stays for the worker realms until they move too.
//!
//! One turn (`runOnceBlocking`) follows the Node.js/Chromium pattern:
//! checkpoint; the tasks queued before the turn began, each followed by a
//! checkpoint; the engine's own tasks; the network; then a wait for the next
//! timer, the deadline, or I/O; timer callbacks; a last checkpoint. A turn
//! that finds no task queued starts an idle period for the windows that asked
//! for one (HTML 8.1.7.3 step 5; requestIdleCallback) - unless a frame is
//! coming, which runs first (`idleRequestsAllowed`, Blink's model).
//! A loop that has had nothing to run for memory_release.idle_delay_ns asks
//! the platform, once per idle stretch, to return the allocator's free
//! memory to the OS (the turn's last step; memory_release.zig holds the rule
//! and the browsers it follows).
//!
//! ## Tasks from other threads
//!
//! Every worker runs on a thread of its own, and what crosses to this loop -
//! a message a worker posted, a port's "has messages", a worker's end - is
//! posted to the loop's TaskSink. Each turn takes what was posted into the
//! task queue (step 2), where it runs as any other task, followed by a
//! checkpoint. A loop that owns a running worker is not idle: the worker
//! may post at any time (`hasPendingWork`). A post ends the turn's wait at
//! once (TaskSink.waitForWorkSince), so an idle loop sleeps until its next
//! timer, idle period, engine task or post, whoever drives it (step 4).
//!
//! ## Bfcache support
//!
//! A document the back/forward cache holds has its tasks kept in a group of
//! their own (`suspendDocument`, `resumeDocument`, `discardDocument`: WebKit's
//! EventLoopTaskGroup), so a page cached for minutes costs the drain nothing.
//! freeze() suspends all timer and task processing and thaw() resumes it:
//! while frozen, a turn returns at once and runs nothing (unused).

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const engine = @import("engine");
const runtime = @import("runtime");
const dom = @import("dom");
const html = @import("html");
const idle_periods = dom.idle_periods;
const rendering = @import("rendering.zig");
const memory_release = @import("memory_release.zig");

const TimerManager = runtime.native_timer.NativeTimerManager;
const Task = runtime.EventLoopTask;
const TaskSource = Task.Source;
const Microtask = runtime.EventLoopMicrotask;

/// An agent's fetches on its event loop (on its host: AgentHost.fetches).
const AgentFetches = @import("fetch").algorithms.AgentFetches;

pub const EventLoop = struct {
    /// The agent whose event loop this is.
    agent: *engine.Agent,

    /// Allocator for the loop's bookkeeping.
    allocator: Allocator,

    /// Arena for promise allocation (owned by this event loop)
    promise_arena: std.heap.ArenaAllocator,

    /// The page's task queue: the engine has none of its own for the host's
    /// tasks. Its first `waiting` tasks are the ones the last drain left in
    /// place because their documents were not fully active (`drainTasks`).
    ///
    /// Every page task source is associated with this ONE queue (HTML
    /// 8.1.7.1: "Task queues are used by user agents to coalesce task
    /// sources"), so the oldest runnable task of any source runs first, and
    /// each source's tasks keep their order (8.1.7.3 step 2.1 chooses "in an
    /// implementation-defined manner"). Golden rule 2, unanimous (lane
    /// loop1, confirmed by the integrator 2026-11-27): Chromium runs every
    /// HTML task type - kUserInteraction, kDOMManipulation, kNetworking,
    /// kPostedMessage, the timers - at kNormalPriority
    /// (third_party/blink/renderer/platform/scheduler/main_thread/
    /// frame_scheduler_impl.cc, CreateQueueTraitsForTaskType and
    /// ComputePriority) and takes the oldest TaskOrder of a priority's queues
    /// (base/task/sequence_manager/task_queue_selector.cc
    /// SelectWorkQueueToService; task_queue_selector.h SetOperationOldest;
    /// Chromium 461c62b66d7c); Gecko orders by priority, then sequence
    /// number, with DOM runnables at Normal (xpcom/threads/TaskController.h
    /// PriorityCompare; firefox ac1fc4756876); WebKit appends every
    /// TaskSource to one vector and runs it in order
    /// (Source/WebCore/dom/EventLoop.cpp EventLoop::queueTask, EventLoop::run;
    /// WebKit 0e47ccdf2cfd). Each task still names its source (`Task.source`).
    tasks: std.ArrayList(Task),

    /// How many tasks at the front of `tasks` the last drain left waiting:
    /// their documents are not fully active, and may be again (HTML 8.1.7.1,
    /// "a task is runnable if its document is either null or fully active").
    /// Exact between drains - nothing but a drain and `deinit` removes from
    /// `tasks`, and queueing appends - so `tasks.len > waiting` is "a
    /// runnable task may be queued" (`runnableQueued`). 0 while a drain runs.
    waiting: usize = 0,

    /// While a drain walks `tasks` (`drainTasks`): the slots it already took
    /// a task out of and has not compacted - `[drain_kept, drain_read)`,
    /// stale copies of tasks that ran or were dropped - which
    /// `discardDocumentTasks` and `leave` must not read. Both 0, and
    /// `draining` false, between drains.
    drain_kept: usize = 0,
    drain_read: usize = 0,
    draining: bool = false,
    /// While a drain runs: where the tasks begin in `tasks` that are queued
    /// meanwhile, and how many of them were there when a refresh moment
    /// passed (`noteRefreshMoment`), `drain_mark_due_ns` - null while none has.
    drain_end: usize = 0,
    drain_mark: ?usize = null,
    drain_mark_due_ns: i64 = 0,

    /// Track if we're inside runOnce to prevent reentrancy
    in_run_once: bool,

    /// The host microtasks queued in the agent and not yet run (each one's
    /// record is linked here until it runs). The loop ends before its agent
    /// (Browser.deinit), whose end still runs what is queued: a record left
    /// at the loop's end is orphaned - it frees itself when the agent runs
    /// it, without its steps, whose context was the loop's promise arena.
    microtasks: ?*QueuedMicrotask = null,

    /// The door other threads post this loop's tasks through (a worker's
    /// messages and its end, a port's "has messages"): taken into `tasks` at
    /// each turn's step 2, closed - what it still holds dropped - when the
    /// loop ends. The loop holds one reference; every poster holds its own.
    sink: *runtime.TaskSink,

    /// The timers setTimeout/setInterval and the loop's own waits run on.
    timer_manager: ?*TimerManager,

    /// Whether this event loop is frozen (for bfcache)
    frozen: bool,

    /// The same-loop windows that asked for an idle period
    /// (requestIdleCallback), in the order they asked: each runs its "start
    /// an idle period" steps when the next one starts.
    idle_requests: std.ArrayListUnmanaged(IdleRequest) = .empty,

    /// HTML 8.1.7.1: the window event loop's last idle period start time
    /// (clock.monotonicNanos); 0 before the first.
    last_idle_period_start_ns: i64 = 0,

    /// The current idle period's deadline: computeDeadline when it started,
    /// brought forward by timers that came due sooner while it lasted. One
    /// idle period at a time: the next starts once this has passed.
    idle_period_end_ns: i64 = 0,

    /// Which idle period is current (Period.id); 0 before the first.
    idle_period_id: u64 = 0,

    /// No idle period starts before this time: the loop has just run work a
    /// frame long or longer (`noteWork`).
    idle_blocked_until_ns: i64 = 0,

    /// The end of the short idle period after the last rendering update
    /// (`frameEnded`): the refresh moment after the one it ran for. While a
    /// frame is coming, idle periods start only before this
    /// (`idleRequestsAllowed`). 0 before the first frame.
    short_idle_until_ns: i64 = 0,

    /// How many of `idle_requests`, from the first, asked before the last
    /// frame ended: the ones its short idle period is for (Blink's fence,
    /// `idleRequestsAllowed`).
    idle_requests_before_frame: usize = 0,

    /// The agent's deferred teardown queue (the host's AgentHost owns it;
    /// engine.AgentOptions.deferred_teardown): the nodes whose wrappers the
    /// collector took, freed here between tasks, a slice at a time. Null for
    /// a loop whose agent has none.
    deferred_teardown: ?*runtime.gc.DeferredTeardown = null,
    /// `deferred_teardown_turn_ns`; a test has it 0, and a turn frees then what it frees whatever the clock says.
    teardown_turn_ns: i64 = deferred_teardown_turn_ns,

    /// The agent's fetches (its host's: AgentHost.fetches), which this loop
    /// pumps each turn - every fetch the agent's realms started, and no
    /// other agent's. Null for a loop whose agent has none.
    fetches: ?*AgentFetches = null,
    /// The fetches whose network wakes this loop's sink (`wireFetches`).
    wired_fetches: ?*AgentFetches = null,
    /// The agent is killed for good (the host's AgentHost.killed): HTML
    /// 8.1.4.5, its script reached its memory limit and the engine killed it
    /// (HostHooks.scriptExceededMemoryLimit; GH #418) - or its host ended it
    /// at shutdown (engine.killAgent, BrowserHost.endPages; GH #161), as a
    /// browser terminates a renderer. Once it is set the loop runs nothing
    /// more - no task, timer, engine task or rendering step - and waits for
    /// nothing: read after every task and checkpoint and before every wait
    /// (`agentKilled`), so a killed script that unwinds into a turn ends the
    /// turn at once and the host's spin sees it (error.RendererCrashed; only
    /// the memory limit is a crash, Browser.crashed). What is still queued
    /// goes with the loop's end, dropped. Null for a loop whose host keeps
    /// no such flag.
    agent_killed: ?*const std.atomic.Value(bool) = null,
    /// Asked on the loop's thread at each boundary once the agent is killed:
    /// whether the loop is that thread's still, or another one's, which goes on
    /// without it (`leave`; BrowserHost.askWhoEnds). It returns when the loop
    /// is this thread's to touch. Null for a loop that nobody leaves behind.
    owner: ?Owner = null,
    /// A timer callback's script killed the agent, as `afterTimerTask`'s
    /// check found: the timer poll running now stops (`killedAfterTimer`
    /// reads it, so a callback costs one load of the flag; GH #418).
    timer_poll_stopped: bool = false,

    /// How many of the loop's tasks are over, each with its microtask
    /// checkpoint: what tells the task that runs now from the last. The
    /// loop's thread's (BrowserHost.zig ScriptAbort).
    tasks_ended: u64 = 0,

    /// The documents the back/forward cache holds, each with the tasks that
    /// wait for it (`suspendDocument`), in the order they were suspended.
    suspended: std.ArrayListUnmanaged(SuspendedGroup) = .empty,

    /// The thread the loop runs on - the one that made it.
    owner_thread: std.Thread.Id,

    /// The frame clocks of the tabs whose documents this loop runs - each
    /// tab's rendering opportunities, its documents' maps of animation frame
    /// callbacks and "update the rendering" (rendering.zig): OWNED by each
    /// tab (its scope's `frames` slot), listed here for the loop's idle
    /// deadline and its end (rendering.loopEnded). Each one's timer is one
    /// of this loop's.
    frame_clocks: std.ArrayListUnmanaged(*rendering.Frames) = .empty,
    /// Something changed, in the task that runs or outside of any, that
    /// somebody may wait for (rendering.noteChange): the end of the task looks
    /// at it (`endOfTask`).
    changes_noted: bool = false,
    /// The refresh grid's origin (monotonic ns, the loop's creation on its
    /// clock): every tab's frame clock is on the one grid of the display -
    /// one vsync for every tab, as Chrome's per-display BeginFrameSource.
    frame_origin_ns: i64,

    /// HTML 8.1.7.3's rendering task source: how many "update the
    /// rendering" tasks wait in `tasks` (`queueRenderingTask`).
    rendering_queued: u32 = 0,
    /// When the last rendering task ended (the loop's clock, ns; the loop's
    /// creation before the first): Chromium's `last_frame_time`, initially
    /// the scheduler's creation (main_thread_scheduler_impl.cc).
    last_frame_end_ns: i64 = 0,
    /// A discrete input event ran since the last frame: the next rendering
    /// task runs ahead of the page's tasks (Chromium's
    /// kWaitingForInputResponse; set by the input queue, lane loop1 Q2).
    waiting_for_input_response: bool = false,
    /// Where the rendering task of the refresh moment `render_mark_due_ns`
    /// goes in `tasks` - behind the tasks queued before that moment, ahead
    /// of those queued after it - when one was queued after it during this
    /// turn's drain (`noteRefreshMoment`); null otherwise (it is appended).
    /// Valid until the turn ends.
    render_mark: ?usize = null,
    render_mark_due_ns: i64 = 0,

    /// The input events from outside the page (TaskSource.user_input), in
    /// a queue of their own, ordered by Gecko's rule (`inputFirst`; golden
    /// rule 2, the integrator's ruling of 2026-11-27). No document: the
    /// embedder's dispatch finds its target.
    input_tasks: std.ArrayListUnmanaged(Task) = .empty,
    /// While a drain walks `input_tasks`: the ones it took out.
    input_read: usize = 0,

    /// While `runPosted` runs what other threads posted: the batch, and how
    /// many of it are taken. Whoever leaves the loop meanwhile finds the rest
    /// here (`leave`).
    batch: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty,
    batch_read: usize = 0,

    /// What runs BETWEEN tasks, ahead of the page's queued ones, in the
    /// order it came (`runBetweenTasks`; GH #220, [ruling busynav1-1]):
    /// - the steps a specification runs in parallel, which Crane runs on
    ///   this thread (Task.in_parallel: the navigate algorithm's after
    ///   its synchronous part, the session history traversal queue);
    /// - the browser's own commands other threads post urgent
    ///   (TaskSink.postUrgent: a navigation the browser's UI, a host or
    ///   CDP's Page.navigate starts).
    /// "In parallel" waits for no task of the event loop, and the browsers
    /// run these outside the page's thread altogether - Chromium's
    /// NavigationRequest in the browser process, which sends the commit as
    /// an urgent message the renderer runs ahead of the page's tasks
    /// (TaskSink.postUrgent cites it); Gecko's DocumentLoadListener in the
    /// parent process. Before, each waited behind every task the page had
    /// queued, and a page whose tasks each ran long held a navigation away
    /// from it for three and a half queues. A task such a step queues
    /// (a global task on the navigation and traversal task source) is a
    /// task: it waits behind the page's, as the spec and Gecko have it.
    /// The page's tasks keep their order among themselves.
    between_tasks: std.ArrayListUnmanaged(Task) = .empty,

    /// The tasks of the pages' own schedulers - `scheduler.postTask()`,
    /// `scheduler.yield()` (Prioritized Task Scheduling; GitHub #58) - in
    /// queues of their own, by priority. Which of them and of the loop's other
    /// tasks goes first is implementation-defined (4.1.3, "Event loop:
    /// processing model"); a page that has none of them sees the order that
    /// it always saw (tests/html/evt657_s1_page_order_test.zig).
    ///
    /// - "user-blocking" tasks and their continuations, and the continuations
    ///   of "user-visible" ones, in front of every other task of the page -
    ///   its timers, its messages, what the network brings - but behind input,
    ///   a frame that is due (`drainTasks`, `turnGoesOn`), and what the
    ///   browser itself runs between tasks: "lower than input, rendering, and
    ///   other urgent work, but higher than most other task sources" (4.1.3).
    ///   A page breaks up its work with them to stay responsive to input and
    ///   rendering (2.1).
    /// - "user-visible" tasks, the default, among the page's others, where
    ///   each was queued.
    /// - "background" tasks and their continuations when nothing else is
    ///   runnable, in front of an idle period (`runBehind`).
    ///
    /// Blink's main thread and Gecko's rank them so (runtime.ScheduledTasks
    /// cites both): in Blink a task of kHighPriority goes in front of a frame
    /// at its kNormalPriority, until the frame has starved for 100 ms, where
    /// Gecko's vsync task goes in front of its MediumHigh ones. Crane does as
    /// Gecko: a chain of tasks that a page makes to stay responsive must not
    /// hold back what it wants to show.
    scheduled: runtime.ScheduledTasks,
    /// How many more of them may run in this turn (`turnGoesOn`), since when
    /// they run, and for how long they may.
    turn_left: u32 = turn_most,
    turn_since_ns: i64 = 0,
    turn_longest_ns: i64 = 4 * std.time.ns_per_ms,
    /// The turn ends at its next step: what is raised goes on in the next one,
    /// in front of all that this one would still have run.
    turn_over: bool = false,
    /// The input tasks that run ahead of a queued rendering task, and until
    /// when (Gecko's InputTaskManager::InputPriorityController: the input
    /// pending when the vsync task became pending, for at most
    /// dom.input_event_queue.duration.max).
    input_before_render: usize = 0,
    input_before_render_until_ns: i64 = 0,
    /// The source of the task running now (HTML 8.1.7.1's "currently running
    /// task"), and whether it dispatched a discrete input event
    /// (`noteDiscreteInput`).
    running_source: ?TaskSource = null,
    /// Whether the drain running now classifies real documents (its
    /// classifier is `classifyTask`): a unit test's drain names stand-ins,
    /// which frame timing must not read.
    documents_are_real: bool = true,
    discrete_input_ran: bool = false,

    /// The Browser's clock (platform.browserClock): what the loop's idle
    /// periods, its frame clock and its timers measure time with. The
    /// platform's own clocks, unless the Browser's is virtual (the testing
    /// platform's opt-in, Chromium's MOCK_TIME): then the loop moves it to
    /// its next wake-up whenever it is idle (`fastForwardToNextWakeUp`), and
    /// never waits for a timer in real time. BORROWED from the Browser's
    /// platform state, which outlives the loop.
    browser_clock: platform.BrowserClock = .real,

    /// How long the loop has had nothing to run - no task, no timer's
    /// callback, none of the engine's tasks, no teardown slice, no fetch
    /// moved on - and whether it has worked since it last had the
    /// allocator's free memory released: it asks once per idle stretch (step
    /// 6). In real time (platform.monotonicNow), whatever the Browser's
    /// clock: what a release costs is real.
    memory_idle: memory_release.IdleWatch = .{},

    /// The last collection of the agent's that `hearOfCollection` heard of.
    heard_collection: u32 = 0,
    /// How long the layout of a page is kept that nobody asks about
    /// (`releaseRestingLayouts`): a test's is as short as it likes.
    layout_rest_ns: u64 = memory_release.layout_rest_ns,
    /// When the next page's rest is over, in real monotonic ns; null for none.
    layouts_due_ns: ?i64 = null,

    /// What the loop's owner has to do once the loop has had nothing to run for memory_release.idle_delay_ns: asked once, and
    /// forgotten then (`releaseMemoryWhenIdle`). A Browser whose last tab closed sets it (Browser.releaseIfNoTabLeft).
    when_idle: ?WhenIdle = null,

    /// The gate the loop asks through: the process's
    /// (memory_release.processGate, over the process's own record), since
    /// the allocator is the process's. A test gives its loop a gate over a
    /// record of its own, which outlives any release started through it
    /// (Gate.settle).
    memory_gate: memory_release.Gate,

    /// The span engine of the window agent's Browser (runtime.heap.Engine),
    /// for a window loop: its task-scoped quarantine runs while a turn runs
    /// and is purged as each task ends (`endOfTask`), and its empty spans
    /// are decommitted on idle turns (`decommitWhenIdle`). Null for a loop
    /// with no Browser heap (a test's). BORROWED from the Browser's scope,
    /// which outlives the loop.
    heap: ?*runtime.heap.Engine = null,

    /// The heap of the Browser's Profile, where the network has its bodies and
    /// its decoders: a turn tells it the time, and an idle one gives it what
    /// this thread's agents keep of it (`decommitWhenIdle`). Null without a Profile. BORROWED: the Browser
    /// holds the Profile until after its loop has ended.
    profile_heap: ?*runtime.heap.Engine = null,

    /// The window agent's Browser, whose documents' query indexes an idle
    /// loop frees (`releaseMemoryWhenIdle`). Null for a worker's loop, which
    /// has no document, and for one with no Browser (a test's). BORROWED: it
    /// outlives the loop.
    scope: ?*runtime.BrowserScope = null,

    /// The Browser's published cached localStorage areas (its scope's
    /// `storage_checkpoint`, BORROWED with the scope, which outlives the
    /// loop), checkpointed at the end of each task (`endOfTask`; GH #413,
    /// lane conc1 #413-5b, [ruling conc1-71]). Null for a loop with no
    /// Browser (a test's).
    storage_checkpoint: ?*const std.atomic.Value(?*anyopaque) = null,

    /// When the heap's next empty span is old enough to decommit (the
    /// engine's ms clock), or null: none is aging.
    heap_decommit_due_ms: ?u32 = null,

    /// This idle stretch's decommit pass found nothing left to age: none
    /// runs again until the loop works (`decommitWhenIdle`), and the idle
    /// loop has no decommit to wake for (`idleStepsWaitMs`).
    heap_decommit_idle_done: bool = false,

    /// How many turns the loop has run (`runOnceBlocking` calls that ran a
    /// turn). Its own record, read by tests: an idle loop's count says
    /// whether it sleeps (tests/html/tabclose1_idle_loop_test.zig, GH #138).
    turns: u64 = 0,
    /// How many spins for a goal (Browser.spinEventLoopUntil) are turning
    /// this loop now: a host waiting for something - a milestone, a page's
    /// work - rather than running the page until it is idle. Only their
    /// turns move a virtual clock to an unreferenced timer (step 3a): a run
    /// until idle quits when idle instead, as Chromium's MOCK_TIME never
    /// fast-forwards a quit-when-idle run (base/test/task_environment.cc,
    /// MockTimeDomain::MaybeFastForwardToWakeUp).
    goal_spins: u32 = 0,

    /// A test's seam between the turn's look and step 4's wait: called with
    /// the wait the turn is about to make, on the loop's thread, where a
    /// test makes something land that the look did not see (a bare
    /// TaskSink.notify, as the network's news and the engine's tasks are).
    /// Null outside such a test.
    before_wait: ?BeforeWait = null,

    /// CDP Emulation.setCPUThrottlingRate slowdown factor (1.0 = unthrottled).
    /// Checked once per task with `@branchHint(.unlikely)`: zero clock reads,
    /// allocations or sleeps while 1.0.
    cpu_throttling_rate: f64 = 1.0,

    /// Accumulated CPU-throttle sleep debt (ns) carried across sub-millisecond
    /// tasks so OS sleep granularity does not inflate bursts of tiny tasks.
    cpu_throttle_debt_ns: i64 = 0,

    /// What the CPU throttle has paused this loop, in total (ns of debt paid):
    /// its own record. Read by tests/browser/mcp2_cpu_throttling_test.zig in
    /// place of a wall-clock bound that host load can exceed; nothing in
    /// devtools reports it yet (lane mcp3, 2026-11-27).
    cpu_throttle_paused_ns: u64 = 0,

    /// The Browser's pause (its scope's runtime.BrowserPause), in which a
    /// CPU throttle's debt is paid: session messages run during it, and the
    /// host's stop ends it. Null for a loop with no Browser (a test's): the
    /// debt is then slept. BORROWED from the Browser's scope.
    pause: ?*runtime.BrowserPause = null,

    const Self = @This();

    /// Default maximum wait time when no explicit timeout is provided.
    /// This allows the event loop to block efficiently while still being responsive.
    const DEFAULT_MAX_WAIT_MS: u64 = 100;

    /// A new event loop for `agent`, with its timers, on the process's clocks.
    pub fn init(agent: *engine.Agent, allocator: Allocator) !Self {
        return initWithClock(agent, allocator, .real, allocator);
    }

    /// `init`, measuring time with `browser_clock` - its Browser's
    /// (platform.browserClock) - for its idle periods, its frame clock and
    /// its timers. Its cross-thread sink comes from `sink_allocator`: a
    /// counted object its holders (a BrowserHost, a worker's link) may
    /// release after the loop's Browser ended, so it is the host's, never
    /// the Browser's heap (allocator-hardening batch B: the heap's
    /// reservation goes with its Browser).
    pub fn initWithClock(agent: *engine.Agent, allocator: Allocator, browser_clock: platform.BrowserClock, sink_allocator: Allocator) !Self {
        const sink = try runtime.TaskSink.create(sink_allocator);
        errdefer sink.release();
        return initWithClockAndSink(agent, allocator, browser_clock, sink);
    }

    /// `initWithClock`, with the cross-thread sink made by the caller and
    /// given to this loop: the loop takes the caller's reference (`deinit`
    /// releases it); on an error it takes nothing. A Browser makes its sink
    /// before its window agent so the agent is made with it
    /// (AgentOptions.engine_task_sink): what the engine posts for the agent
    /// from another thread then wakes this loop (GH #469), as a worker's
    /// loop exists before its agent (html/worker_host.zig).
    pub fn initWithClockAndSink(agent: *engine.Agent, allocator: Allocator, browser_clock: platform.BrowserClock, sink: *runtime.TaskSink) !Self {
        const timer_mgr = try TimerManager.initWithClock(allocator, .{
            .context = browser_clock.context,
            .monotonic_now = browser_clock.monotonic_now,
        });
        errdefer timer_mgr.deinit();

        return .{
            .agent = agent,
            .allocator = allocator,
            .promise_arena = std.heap.ArenaAllocator.init(allocator),
            .tasks = .empty,
            .scheduled = .init(allocator),
            .in_run_once = false,
            .sink = sink,
            .timer_manager = timer_mgr,
            .frozen = false,
            .owner_thread = std.Thread.getCurrentId(),
            .frame_origin_ns = @intCast(browser_clock.monotonicNow().ns),
            .last_frame_end_ns = @intCast(browser_clock.monotonicNow().ns),
            .browser_clock = browser_clock,
            .memory_gate = memory_release.processGate(),
        };
    }

    /// Free all resources: the timers (every pending one cancelled, an owned
    /// one's data dropped), the tasks still queued and the ones other threads
    /// posted (each told it will never run), the promise arena. Microtasks
    /// still in the agent's queue are the engine's.
    pub fn deinit(self: *Self) void {
        if (self.timer_manager) |mgr| mgr.deinit();
        // What the pages' ends left in the tabs' maps of animation frame
        // callbacks (nothing, normally: Context.deinit ends each page first)
        // is released while the agent lives; each tab's clock forgets the
        // loop, and its tab ends it later.
        rendering.loopEnded(self);
        // Other threads post nothing more; what they posted is dropped.
        self.sink.close();
        // A task still queued will never run: let it free what it carries.
        for (self.tasks.items) |task| {
            if (task.drop) |drop| drop(task.context);
        }
        self.tasks.deinit(self.allocator);
        for (self.input_tasks.items) |task| {
            if (task.drop) |drop| drop(task.context);
        }
        self.input_tasks.deinit(self.allocator);
        for (self.between_tasks.items) |task| {
            if (task.drop) |drop| drop(task.context);
        }
        self.between_tasks.deinit(self.allocator);
        self.scheduled.deinit();
        // So does one waiting for a document the cache still holds (the
        // cache empties itself before the loop ends; this is the net).
        for (self.suspended.items) |*group| {
            for (group.tasks.items) |task| {
                if (task.drop) |drop| drop(task.context);
            }
            group.tasks.deinit(self.allocator);
        }
        self.suspended.deinit(self.allocator);
        // A poster still holding the sink finds it closed.
        self.sink.release();
        // A window still waiting for an idle period is told nothing: its
        // idle callbacks went with its document (Window's unloading cleanup
        // step), and a request holds no data of its own.
        self.idle_requests.deinit(self.allocator);
        // Microtasks the agent has not run: their steps never run. Each is
        // told so, and releases its context (Microtask.drop; one of the
        // promise arena's goes with the arena, next); the record is
        // orphaned, and frees itself when the agent's end runs it.
        while (self.microtasks) |queued| {
            queued.unlink();
            queued.orphaned = true;
            if (queued.task.drop) |drop| drop(queued.task.context);
        }
        self.promise_arena.deinit();
    }

    /// The process ends behind this loop, which runs nothing any more
    /// (Browser.leave, GitHub #1106): other threads post nothing more to it,
    /// and what they posted is dropped - also what the loop had taken and not
    /// come to, as in the turn that the agent was killed in. Who posted it may
    /// wait for it: a host's command (BrowserHost.call), whose caller hears
    /// that the Browser is gone. The page's own tasks stand as they are.
    ///
    /// The loop's thread may stand in a task that nothing ends, and another
    /// thread be here (BrowserHost.leaveBehindIfStuck, GitHub #2053). That task,
    /// and what ran before it in the same drain or batch, is taken: its entry
    /// is a stale copy, and what it carried is its own to free.
    pub fn leave(self: *Self) void {
        self.sink.close();
        while (self.batch_read < self.batch.items.len) {
            const item = self.batch.items[self.batch_read];
            self.batch_read += 1;
            item.drop(item.data);
        }
        dropPosted(&self.tasks, 0, self.drain_kept);
        dropPosted(&self.tasks, self.drain_read, null);
        dropPosted(&self.input_tasks, self.input_read, null);
        dropPosted(&self.between_tasks, 0, null);
        for (0..self.suspended.items.len) |at| dropPosted(&self.suspended.items[at].tasks, 0, null);
    }

    /// Those of `tasks` from `first` on, up to `end` or the last. Each once: a
    /// build that looks for leaks ends the loop behind `leave`.
    fn dropPosted(tasks: *std.ArrayListUnmanaged(Task), first: usize, end: ?usize) void {
        var at = first;
        // (By their places: what one frees may queue another.)
        while (at < end orelse tasks.items.len) : (at += 1) {
            const task = tasks.items[at];
            if (!task.posted) continue;
            tasks.items[at].posted = false;
            tasks.items[at].drop = null;
            if (task.drop) |drop| drop(task.context);
        }
    }

    /// The sink other threads post this loop's tasks to. BORROWED: a holder
    /// that keeps it past the call takes a reference (`retain`).
    pub fn taskSink(self: *Self) *runtime.TaskSink {
        return self.sink;
    }

    /// The timer interface realms schedule on (setTimeout, AbortSignal.timeout).
    pub fn timerInterface(self: *Self) ?runtime.TimerInterface {
        if (self.timer_manager) |mgr| return mgr.timerInterface();
        return null;
    }

    /// Drain all pending timer close callbacks: a cancelled timer's handle is
    /// fully released only once its close callback has run.
    pub fn drainCloseCallbacks(self: *Self) u32 {
        if (self.timer_manager) |mgr| return mgr.drainCloseCallbacks();
        return 0;
    }

    /// The count of pending timers (including those being closed).
    pub fn getPendingTimerCount(self: *Self) usize {
        if (self.timer_manager) |mgr| return mgr.getPendingCount();
        return 0;
    }

    /// The EventLoop interface host algorithms queue on (streams, Blob).
    pub fn eventLoop(self: *Self) runtime.EventLoop {
        return .{ .ptr = self, .vtable = &interface_vtable };
    }

    /// One table for every loop, so that a realm's EventLoop interface tells
    /// whether it is this type's (`of`).
    const interface_vtable: runtime.EventLoop.VTable = .{
        .queueMicrotask = queueMicrotask,
        .queueTask = queueTask,
        .runMicrotasks = runMicrotasks,
        .runOnce = runOnce,
        .promiseAllocator = promiseAllocator,
        .discardDocumentTasks = discardDocumentTasksOf,
        .noteDiscreteInput = noteDiscreteInputOf,
        .scheduledTasks = scheduledTasksOf,
    };

    fn scheduledTasksOf(ptr: *anyopaque) *runtime.ScheduledTasks {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.assertOwnThread();
        return &self.scheduled;
    }

    fn noteDiscreteInputOf(ptr: *anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.noteDiscreteInput();
    }

    fn discardDocumentTasksOf(ptr: *anyopaque, document: *anyopaque, generation: u64) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.discardDocumentTasks(document, generation);
    }

    /// HTML "destroy a document" step 5: "Remove any tasks whose document is
    /// document from any task queue (without running those tasks)" - every
    /// task queued for `document` (at `generation`: a freed document's slot
    /// may hold another) leaves the queue now, its `drop` freeing what it
    /// carries, and so does a document group the back/forward cache made for
    /// it. What a task holds - a counted reference on its element - goes
    /// with the document's destruction, before its realm's end decides what
    /// is freed (refcount step 7b), not at the next drain that finds the
    /// document gone. WebKit's EventLoopTaskGroup::stopAndDiscardAllTasks,
    /// which Document::stopActiveDOMObjects calls as the document is
    /// destroyed (Source/WebCore/dom/EventLoop.cpp, Document.cpp).
    ///
    /// Safe while a task runs - inside a drain, which reads the queue slot by
    /// slot: a removed task's slot keeps a task that does nothing, so no
    /// index moves, and the slots the drain has taken tasks out of and not
    /// compacted yet (stale copies, the running task's among them) are left
    /// alone.
    pub fn discardDocumentTasks(self: *Self, document: *anyopaque, generation: u64) void {
        self.discardDocument(document, generation);
        self.scheduled.discard(document, generation);
        const len = self.tasks.items.len;
        var at: usize = 0;
        while (at < len) : (at += 1) {
            if (self.draining and at == self.drain_kept) {
                at = self.drain_read;
                if (at >= len) break;
            }
            // Read afresh: a `drop` below can queue a task (and move the
            // storage), but never removes one.
            const task = self.tasks.items[at];
            const named = task.document orelse continue;
            if (named != document or task.document_generation != generation) continue;
            // It settles a promise: that is done, whatever became of the document (`Task.settles`).
            if (task.settles) continue;
            self.tasks.items[at] = .{ .callback = discardedTask, .context = null, .source = task.source };
            if (task.drop) |drop| drop(task.context);
        }
    }

    /// What a discarded task's slot runs: nothing.
    fn discardedTask(_: ?*anyopaque) void {}

    /// The Browser event loop `realm` queues on, when it is one (a worker's
    /// realm runs on another kind).
    pub fn of(realm: runtime.Context) ?*Self {
        const loop = realm.getOptionalEventLoop() orelse return null;
        if (loop.vtable != &interface_vtable) return null;
        return @ptrCast(@alignCast(loop.ptr));
    }

    // ========================================================================
    // Bfcache Freeze/Thaw Support
    // ========================================================================

    /// Freeze the event loop for bfcache: a turn runs nothing (timers keep
    /// their remaining times; tasks stay queued) until thaw().
    pub fn freeze(self: *Self) !void {
        if (self.frozen) return error.AlreadyFrozen;
        self.frozen = true;
    }

    /// Thaw the event loop after bfcache restoration.
    pub fn thaw(self: *Self) !void {
        if (!self.frozen) return error.NotFrozen;
        self.frozen = false;
    }

    /// Whether the event loop is currently frozen.
    pub fn isFrozen(self: *Self) bool {
        return self.frozen;
    }

    // ========================================================================
    // CPU Throttling (CDP Emulation.setCPUThrottlingRate)
    // ========================================================================

    /// Minimum accumulated CPU-throttle debt before sleeping (1 ms): avoids
    /// multiplying OS sleep granularity across bursts of microsecond tasks.
    const min_throttle_sleep_ns: i64 = 1 * std.time.ns_per_ms;
    /// Cap on accumulated throttle debt (10 s) so extreme raw CDP rates cannot
    /// overflow integer conversion or stall teardown indefinitely.
    const max_throttle_debt_ns: i64 = 10 * std.time.ns_per_s;
    /// Cap on negative credit carried across sleeps from OS sleep overshoot.
    const max_throttle_credit_ns: i64 = 4 * std.time.ns_per_ms;

    /// Set the CPU throttling slowdown factor (Blink's
    /// InspectorEmulationAgent::setCPUThrottlingRate / ThreadCPUThrottler).
    /// Values <= 1.0 (or NaN) disable throttling and clear residual debt.
    pub fn setCpuThrottlingRate(self: *Self, rate: f64) void {
        if (rate > 1.0) {
            self.cpu_throttling_rate = rate;
        } else {
            self.cpu_throttling_rate = 1.0;
            self.cpu_throttle_debt_ns = 0;
        }
    }

    /// Current CPU throttling slowdown factor (1.0 when unthrottled).
    pub fn cpuThrottlingRate(self: *const Self) f64 {
        return self.cpu_throttling_rate;
    }

    /// Apply `(rate - 1) * work_ns` throttling delay using a debt accumulator
    /// (conceptually matching Blink's ThreadCPUThrottler / CPUTimeBudgetPool
    /// without process-global POSIX signals, keeping Browsers isolated).
    noinline fn throttleAfterWork(self: *Self, work_ns: i64) void {
        if (work_ns <= 0 or !(self.cpu_throttling_rate > 1.0)) return;
        const add_f = (self.cpu_throttling_rate - 1.0) * @as(f64, @floatFromInt(work_ns));
        const add_ns: i64 = if (add_f >= @as(f64, @floatFromInt(max_throttle_debt_ns)))
            max_throttle_debt_ns
        else
            @intFromFloat(add_f);
        self.cpu_throttle_debt_ns = @min(self.cpu_throttle_debt_ns +| add_ns, max_throttle_debt_ns);
        if (self.cpu_throttle_debt_ns < min_throttle_sleep_ns) return;
        const sleep_ns: u64 = @intCast(self.cpu_throttle_debt_ns);
        const sleep_start = realMonotonicNs();
        // The debt is a pause, not one blocking sleep (audit report C, M5):
        // DevTools session messages run during it and the host's stop ends
        // it (BrowserPause.pauseUntilDeadline: Chrome's ThreadCPUThrottler
        // suspends the main thread in slices while the inspector's tasks
        // still run). Page tasks, timers and other posts wait for its end,
        // as they wait for a throttled task in Chrome. What a stop or the
        // deadline leaves unpaid carries to the next task.
        if (self.pause) |pause| {
            // Each session message the pause runs ends as a task does: its
            // microtask checkpoint (`endOfTaskAfterMessage`).
            pause.pauseUntilDeadline(@as(u64, @intCast(sleep_start)) + sleep_ns, .{ .context = self, .run = endOfTaskAfterMessage });
        } else {
            platform.sleepThread(sleep_ns);
        }
        const actual_sleep = realMonotonicNs() - sleep_start;
        self.cpu_throttle_paused_ns +|= @intCast(@max(actual_sleep, 0));
        self.cpu_throttle_debt_ns = @max(self.cpu_throttle_debt_ns - actual_sleep, -max_throttle_credit_ns);
    }

    // ========================================================================
    // Suspended documents (the back/forward cache)
    // ========================================================================

    //
    // A document the back/forward cache holds is not fully active for
    // minutes, and its tasks wait for it ("the first runnable task in
    // taskQueue"). Left in the queue, as the transient inactive documents'
    // tasks are, every drain would classify them again. WebKit's task groups
    // (WebCore/dom/EventLoop.cpp EventLoopTaskGroup::suspend, resume and
    // stopAndDiscardAllTasks) give each document's tasks a place of their
    // own; so does this:
    //
    // - `suspendDocument` makes the document's group. It moves nothing: it
    //   runs inside a task the drain is running, and the drain must be the
    //   only thing that removes from the queue while it walks it. The drain
    //   moves each task it classifies inactive that belongs to a group, in
    //   queue order; fully active and gone tasks are handled exactly as
    //   before, so the hot path is unchanged.
    // - `resumeDocument` marks the group; the next drain, before it takes
    //   its budget, puts the group's tasks back at the front of the queue.
    // - `discardDocument` drops the group's tasks unrun.
    //
    // All three run on the loop's own thread (asserted). Another thread's
    // post for a cached document arrives through the sink, joins the queue
    // at a turn's step 2 and reaches the group through a drain like any
    // other task.

    /// The back/forward cache keeps `document` - its Window `window`, for the
    /// global tasks that name the Window (runtime.EventLoopTask.document) -
    /// each with the slab generation it has now: its tasks wait in a group of
    /// their own until `resumeDocument` or `discardDocument`. Suspending a
    /// document whose group is still waiting to be put back keeps the group.
    /// On out of memory nothing changes: its tasks wait in the queue, as any
    /// inactive document's do.
    pub fn suspendDocument(self: *Self, document: *anyopaque, document_generation: u64, window: ?*anyopaque, window_generation: u64) error{OutOfMemory}!void {
        self.assertOwnThread();
        if (self.groupIndexOf(document, document_generation)) |index| {
            self.suspended.items[index].resumed = false;
            return;
        }
        try self.suspended.append(self.allocator, .{
            .document = document,
            .document_generation = document_generation,
            .window = window,
            .window_generation = window_generation,
        });
    }

    /// `document` is fully active again (HTML "reactivate"): the tasks of its
    /// group run first at the next drain - never in the middle of one, whose
    /// walk of the queue they would shift - ahead of every task queued since.
    /// Nothing for a document with no group.
    pub fn resumeDocument(self: *Self, document: *anyopaque, document_generation: u64) void {
        self.assertOwnThread();
        const index = self.groupIndexOf(document, document_generation) orelse return;
        self.suspended.items[index].resumed = true;
    }

    /// `document` leaves the cache to be destroyed (HTML "destroy a document"
    /// step 5: "remove any tasks whose document is document from any task
    /// queue (without running those tasks)"): its group goes, and each task's
    /// `drop` frees what it carries. A `drop` never runs script or a
    /// callback - it frees memory - so this is safe wherever eviction runs,
    /// which is itself a task (src/browser/back_forward_cache.zig), never
    /// inside the collector. Nothing for a document with no group.
    pub fn discardDocument(self: *Self, document: *anyopaque, document_generation: u64) void {
        self.assertOwnThread();
        const index = self.groupIndexOf(document, document_generation) orelse return;
        var group = self.suspended.orderedRemove(index);
        for (group.tasks.items) |task| {
            if (task.drop) |drop| drop(task.context);
        }
        group.tasks.deinit(self.allocator);
    }

    /// The group of `document` as suspended with that generation.
    ///
    /// A linear scan: there is a group per document the Browser's
    /// back/forward cache holds - BrowserConfig.back_forward_cache_size of
    /// them, 8 by default and rarely more - and it runs only for a task the
    /// drain found inactive, never for a runnable one. A Browser configured
    /// with a large cache pays a scan of that many per waiting task, which is
    /// still far less than classifying each waiting task again every drain.
    fn groupIndexOf(self: *const Self, document: *anyopaque, document_generation: u64) ?usize {
        for (self.suspended.items, 0..) |group, index| {
            if (group.document == document and group.document_generation == document_generation) return index;
        }
        return null;
    }

    /// The group `task` belongs to: its document's, or its document's
    /// window's for a global task that names the Window - each matched with
    /// the generation it was queued with, so a task of a document freed and
    /// made again in the same slot is never taken for the cached one's. A
    /// group waiting to be put back takes no more: its document is fully
    /// active, and a task classified inactive is not its.
    noinline fn groupOf(self: *Self, task: Task) ?*SuspendedGroup {
        const document = task.document orelse return null;
        for (self.suspended.items) |*group| {
            if (group.resumed) continue;
            if (group.document == document and group.document_generation == task.document_generation) return group;
            if (group.window) |window| {
                if (window == document and group.window_generation == task.document_generation) return group;
            }
        }
        return null;
    }

    /// Put the resumed groups' tasks back at the front of the queue, in the
    /// order the groups were suspended, each group's in the order its tasks
    /// were queued, and let the groups go. Only between drains (`drainTasks`
    /// calls it before it takes its budget).
    ///
    /// Stated reorder: a task queued for the document WHILE it was cached is
    /// in its group too, so it now runs ahead of another document's task
    /// queued earlier during that time. Only the page that replaced the
    /// cached one can have such a task, and a restore is unloading that page
    /// - its tasks are inactive or gone - so nothing observes the order.
    noinline fn spliceResumed(self: *Self) void {
        var count: usize = 0;
        for (self.suspended.items) |group| {
            if (group.resumed) count += group.tasks.items.len;
        }
        // A group with no tasks goes all the same.
        var back: std.ArrayListUnmanaged(Task) = .empty;
        defer back.deinit(self.allocator);
        if (count > 0) {
            back.ensureTotalCapacityPrecise(self.allocator, count) catch return;
            self.tasks.ensureUnusedCapacity(self.allocator, count) catch return;
        }
        var index: usize = 0;
        while (index < self.suspended.items.len) {
            if (!self.suspended.items[index].resumed) {
                index += 1;
                continue;
            }
            var group = self.suspended.orderedRemove(index);
            back.appendSliceAssumeCapacity(group.tasks.items);
            group.tasks.deinit(self.allocator);
        }
        if (back.items.len > 0) self.tasks.insertSliceAssumeCapacity(0, back.items);
    }

    /// Whether a resumed group waits to be put back: runnable work.
    noinline fn resumedPending(self: *const Self) bool {
        for (self.suspended.items) |group| {
            if (group.resumed) return true;
        }
        return false;
    }

    /// The loop's suspend, resume and discard steps run on its own thread:
    /// its queue and groups are not locked.
    fn assertOwnThread(self: *const Self) void {
        if (std.debug.runtime_safety) invariant.assert(std.Thread.getCurrentId() == self.owner_thread, @src());
    }

    /// The network thread's news for `fetches` wakes this loop's wait (its
    /// TaskSink), from now on: set once per fetches, on its first turn. The
    /// target holds a reference to the sink, which the fetches' scheduler
    /// lets go at its end.
    fn wireFetches(self: *Self, fetches: *AgentFetches) void {
        if (self.wired_fetches == fetches) return;
        self.wired_fetches = fetches;
        fetches.scheduler.setWake(.{ .context = self.sink.retain(), .wake = wakeSink, .release = releaseSink });
    }

    fn wakeSink(context: *anyopaque) void {
        const sink: *runtime.TaskSink = @ptrCast(@alignCast(context));
        sink.notify();
    }

    fn releaseSink(context: *anyopaque) void {
        const sink: *runtime.TaskSink = @ptrCast(@alignCast(context));
        sink.release();
    }

    // ========================================================================
    // A turn
    // ========================================================================

    /// Run one turn of the event loop, blocking at most `max_wait_ms` for a
    /// timer or I/O (0: a non-blocking check). Whether any work was done, or
    /// is waiting for the next turn.
    pub fn runOnceBlocking(self: *Self, max_wait_ms: u64) bool {
        // Don't process tasks or timers when frozen (bfcache support)
        if (self.frozen) return false;
        // Nor for a killed agent: its Browser has crashed (`agentKilled`).
        if (self.agentKilled()) return false;

        // Prevent reentrancy
        if (self.in_run_once) return false;
        self.in_run_once = true;
        defer self.in_run_once = false;
        self.turns +%= 1;
        // The sink's wake word before the turn looks at anything: a bare
        // notify that lands after the look - the network's news, an engine
        // task - ends step 4's wait at once (TaskSink.waitForWorkSince).
        const wake_seen = self.sink.wakeWord();
        // Debug: no native frame holds a computed style across a turn
        // (runtime.native_holds; lane cs1).
        runtime.native_holds.assertNone(self.agent, "an event-loop turn");

        var did_work = false;
        self.turn_over = false;
        self.turn_left = turn_most;
        self.turn_since_ns = 0;

        // The heap's quarantine holds what this turn's tasks free until
        // each task ends (allocator-hardening design 3.5; Chrome purges its
        // scheduler-loop quarantine at each task's end, 541ac7163f78).
        if (self.heap) |h| {
            const now_ms = realMonotonicMs();
            h.setNow(now_ms);
            // (What a thread frees there from now on is as old as this turn.)
            if (self.profile_heap) |of_profile| of_profile.setNow(now_ms);
            h.beginTask();
        }
        defer if (self.heap) |h| h.endTask();

        // Step 1: the microtasks pending from before the turn.
        self.endOfTask();

        const work_start = self.nowNs();

        // Step 2: the tasks queued before this turn began - with the ones
        // other threads posted, taken into the queue now.
        self.takePosted();
        if (self.runQueuedTasks()) did_work = true;
        // A task's script reached the agent's memory limit: the turn ends
        // here, waiting for nothing (`agentKilled`).
        if (self.agentKilled()) return true;
        // Step 2a: a refresh moment the drain passed has its rendering
        // opportunity now, its task queued where the drain marked the moment
        // (`render_mark`, this turn's), not when the frame clock's timer of
        // whole milliseconds gets to run (rendering.deliverPassedOpportunities).
        rendering.deliverPassedOpportunities(self);

        // Step 2b: the tasks the engine has posted for itself (a bounded
        // batch, each followed by a microtask checkpoint, since it may have
        // settled a promise - d8's ProcessMessages does the same).
        if (engine.runEngineTasks(self.agent)) did_work = true;
        if (self.agentKilled()) return true;

        // Step 2b': the collected trees the agent queued for teardown -
        // between tasks, never inside script (runtime.gc.DeferredTeardown).
        if (self.runDeferredTeardown(wake_seen)) did_work = true;

        // Step 2c: hand the fetches what the Browser's network thread
        // received for them (fetch.network.NetworkThread: transfers run there
        // while script runs). A fetch that ended queues its task for the next
        // turn. The thread's news wakes the wait below (`wireFetches`), so a
        // response is delivered when it arrives, not at the end of a slice
        // (queue item 86).
        if (self.fetches) |fetches| {
            self.wireFetches(fetches);
            if (fetches.pump()) did_work = true;
        }

        const now = self.nowNs();
        self.noteWork(work_start, now);
        // The turn's latest reading of the Browser's clock, for step 6.
        var turn_now = now;

        // Step 2c': what the page's scheduler raised, and this turn did not
        // get to, goes in front of the timers and of what other threads
        // posted: the next turn has it, behind the input and the frame that
        // came meanwhile (`turnGoesOn`).
        if (self.turn_over or self.scheduled.any(.raised)) {
            @branchHint(.unlikely);
            return true;
        }
        // Step 2c'': nothing else is runnable, and the page's scheduler has
        // tasks in the background.
        if (self.scheduled.any(.behind)) {
            @branchHint(.unlikely);
            if (self.runBehind(classifyTask, checkpointAfterTask)) did_work = true;
            if (self.agentKilled()) return true;
        }

        // Step 2d (HTML 8.1.7.3 step 5): no runnable task, so an idle period
        // for the same-loop windows that asked for one. Each queues its
        // "invoke idle callbacks" task, which the next turn runs.
        if (self.startIdlePeriod(now)) did_work = true;

        // Step 3: how long to wait - until the loop's next wake-up (a timer,
        // an idle period, an engine task, the idle steps' next due time) or
        // max_wait_ms. Whole milliseconds, a timer's rounded down:
        // `timer_within_ms` says that the wait is nothing ONLY because a
        // timer is due in under a millisecond, which step 4 waits for
        // exactly.
        var timer_within_ms = false;
        var wait_time = blk: {
            // A task left for the next turn is work waiting now: poll, but
            // do not block. So is one another thread posted meanwhile, and a
            // tree still waiting for its teardown.
            // And a change that was made outside of any task, which the next
            // turn looks at first (`endOfTask`).
            if (self.runnableQueued() or self.sink.hasPosted() or self.deferredPending() or self.changes_noted) break :blk 0;
            var wait = max_wait_ms;
            // A window waiting for an idle period: wake when one can start.
            if (self.idleWaitMs(now)) |idle_wait| wait = @min(idle_wait, wait);
            // The engine's next delayed task (V8's memory reducer, its
            // incremental marking): a task it posts from another thread
            // wakes the sink, but one it posts for later only becomes due.
            // Rounded up: a task is never run early.
            if (engine.nextEngineTaskDelay(self.agent)) |ns| wait = @min(wait, ceilMs(ns));
            // Step 6's idle memory release and heap decommit, coming due.
            if (self.idleStepsWaitMs()) |idle_steps| wait = @min(wait, idle_steps);
            // A frame clock that could not arm, out of memory: the next turn
            // tries again, at its next refresh moment (GitHub #574; null for
            // every other loop, whose wait this leaves as it was).
            if (rendering.rearmWaitMs(self, now)) |rearm| wait = @min(wait, rearm);
            if (wait > 0) {
                if (self.timer_manager) |mgr| {
                    if (mgr.getNextTimerDeadline()) |deadline| {
                        timer_within_ms = deadline == 0;
                        wait = @min(deadline, wait);
                    }
                }
            }
            break :blk wait;
        };

        // Step 3a: on a Browser whose clock is virtual, a turn with nothing
        // runnable waits for nothing - its clock moves to the loop's next
        // wake-up, exactly, and step 4 runs what came due (Chromium's
        // MOCK_TIME: "time advances to the soonest delay" when idle). Not
        // only when the wait above is positive: a timer due in under a
        // millisecond reads as a wait of 0 (whole milliseconds, rounded
        // down), and on a clock that stands still it would never come due.
        // A real clock never moves: the turn waits, as it always did.
        //
        // Only a turn that may wait, though (`max_wait_ms` > 0): a
        // non-blocking turn - the caller's single non-blocking check,
        // Browser.runEventLoopBlocking(0) - never moves a virtual clock, as
        // Chromium's MOCK_TIME advances only a run that would block, never
        // a quit-when-idle one (base/test/task_environment.cc,
        // MockTimeDomain::MaybeFastForwardToWakeUp: "if
        // (quit_when_idle_requested) { return false; }"; GH #444, [ruling
        // flk444-3]).
        //
        // An unreferenced timer (runtime.native_timer: a document's network
        // idleness check) is no pending work, so a run until idle quits
        // before it is due, and its clock stays where its work left it
        // (tests/html/timeline1_frame_at_its_moment_test, nd2's attribute
        // cache test: a settled page's clock moved 500 ms, to the check,
        // past its last frame). It is a wake-up only for a host spinning for
        // a goal (`goal_spins`), in a turn that found nothing to do - a real
        // clock's turn that worked waits a millisecond at most (step 4's
        // cap), never for it.
        if (!self.browser_clock.isReal() and max_wait_ms > 0 and
            !(self.runnableQueued() or self.sink.hasPosted() or self.deferredPending() or self.changes_noted) and
            self.fastForwardToNextWakeUp(now, !did_work and self.goal_spins > 0))
        {
            wait_time = 0;
            timer_within_ms = false;
        }

        // Step 3b: what other threads - or this one's channels - posted while
        // this turn ran: a port's message posted by a task above runs before
        // the timers that task armed, as it did when a port's delivery was a
        // 0 ms timer armed at the post, and as browsers deliver a port's
        // message ahead of a setTimeout(0) (one batch: what these post waits
        // for the next turn).
        if (self.runPosted()) did_work = true;
        // Before step 4's wait: a posted task's script may have reached the
        // agent's memory limit (`agentKilled`).
        if (self.agentKilled()) return true;

        // Step 4: wait for a timer, a post or I/O, and run the timer
        // callbacks - each a task, followed by a microtask checkpoint (HTML
        // 8.1.7.3). The wait is this loop's task sink's (TaskSink.waitForWork,
        // as a worker's loop waits): a post from another thread - a
        // worker's message, a port's, a service worker's answer - ends it at
        // once, where the timer backend's plain sleep ran out its slice
        // first, and a worker's reply waited up to a millisecond for its task
        // (perf_bench workers.start-stop, lane rep2). It is bounded by step
        // 3's wake-ups and the caller's bound, and by a millisecond
        // (native_timer.zig max_block_ms) after a turn that worked - its
        // caller, which may be waiting for what that work did, hears of it
        // within the millisecond it always did - and while something the
        // turn moves may be ready without a word to the sink (`waitCapMs`:
        // the engine's background work, a few waits of a fetch's). A turn that
        // found nothing to do otherwise sleeps until its next wake-up, as
        // Chromium's pump sleeps with no delayed work
        // (MessagePumpDefault::Run: event_.Wait()) and as this Browser's
        // workers' loops sleep (html/worker_event_loop.zig `waitBound`).
        // Capped always, an idle Browser - one whose tabs were all closed,
        // or whose only tab is an idle about:blank - turned a thousand times
        // a second for as long as it lived, each turn running the heap's
        // decommit pass: about 2.5% of a core per Browser, and an MCP
        // session's eight contexts used 9.6% of the CPU doing nothing (GH
        // #138). Every loop sleeps, whoever drives it (GH #201): a driver
        // whose goal changes with no task - the console's look after an
        // input, its deadlines - makes that change a task, a post or a
        // deadline of its own (Context.SpinGoal.next_look), which bounds
        // the wait; it never turns the loop to find out. The console kept
        // the millisecond turn until then: about 2.5% of a core at its
        // prompt.
        //
        // A timer due in under a millisecond is waited for too, to the
        // nanosecond (`untilNextTimerNs`), as every browser's loop waits for
        // its next delayed task: Chromium's pump sleeps on its event for the
        // task's exact remaining delay (base/message_loop/
        // message_pump_default.cc, MessagePumpDefault::Run:
        // event_.TimedWait(next_work_info.remaining_delay()); read
        // 2026-11-16). The whole-millisecond count rounds that wait down to
        // nothing, and the loop then turned without a wait until the timer
        // was due - 500 to 600 turns and 0.85 ms of this thread's CPU for
        // every timer (server1, lane flk2). On a busy host that is a late
        // wake, not only heat: the scheduler runs last the thread that has
        // just burned a millisecond, so a task posted to this loop right
        // after one of its timers waited for it while the poster's thread
        // ran at once (tests/html/rep2_window_wake_test.zig).
        const wait_cap_ms = if (did_work) TimerManager.max_block_ms else self.waitCapMs();
        if (self.timer_manager) |mgr| {
            // After each timer's task, its end and its task boundary
            // (`afterTimerTask`), then whether its script killed the agent:
            // the timers still due never fire (GH #418).
            const after_each: TimerManager.AfterEach = .{ .context = self, .run = checkpointAfterTimer, .stop = killedAfterTimer };
            var start = self.nowNs();
            // Anything already due fires now, rather than after a wait. A
            // poll that fired anything ends the step, as the backend's own
            // poll does (pollBlockingEach): a timer its callbacks armed -
            // due at once at 0 ms - waits for the next turn, behind the
            // tasks those callbacks queued (permissions/event-model.https.html:
            // test_driver.set_permission's 0 ms timer, armed by a timer's
            // callback, ran ahead of the permissions query's task that
            // callback queued, and the status it made never heard the
            // change; tests/html/rep2_window_wake_test.zig).
            if (self.cpu_throttling_rate > 1.0) {
                @branchHint(.unlikely);
                const poll_start = realMonotonicNs();
                if (mgr.pollEach(after_each)) {
                    did_work = true;
                    self.throttleAfterWork(realMonotonicNs() - poll_start);
                } else {
                    var wait_ns: u64 = 0;
                    if (wait_time > 0) {
                        const next = mgr.getNextTimerDeadline() orelse wait_time;
                        const wait_ms: u64 = @min(@min(next, wait_time), wait_cap_ms);
                        wait_ns = wait_ms *| std.time.ns_per_ms;
                        if (wait_ms == 0) timer_within_ms = true;
                    }
                    if (wait_ns == 0 and timer_within_ms and self.browser_clock.isReal() and
                        !(self.runnableQueued() or self.deferredPending())) wait_ns = untilNextTimerNs(mgr);
                    if (wait_ns > 0) {
                        self.cpu_throttle_debt_ns = 0;
                        self.waitForWork(wake_seen, wait_ns);
                        start = self.nowNs();
                        const wake_start = realMonotonicNs();
                        if (mgr.pollEach(after_each)) {
                            did_work = true;
                            self.throttleAfterWork(realMonotonicNs() - wake_start);
                        }
                    }
                }
            } else if (mgr.pollEach(after_each)) {
                did_work = true;
            } else {
                var wait_ns: u64 = 0;
                if (wait_time > 0) {
                    const next = mgr.getNextTimerDeadline() orelse wait_time;
                    const wait_ms: u64 = @min(@min(next, wait_time), wait_cap_ms);
                    wait_ns = wait_ms *| std.time.ns_per_ms;
                    // Under a millisecond away since step 3 counted.
                    if (wait_ms == 0) timer_within_ms = true;
                }
                // Not while a task step 3b's tasks queued waits for the
                // next turn, and only on a real clock: on a virtual one a
                // timer comes due when the clock is moved (step 3a).
                if (wait_ns == 0 and timer_within_ms and self.browser_clock.isReal() and
                    !(self.runnableQueued() or self.deferredPending())) wait_ns = untilNextTimerNs(mgr);
                if (wait_ns > 0) {
                    self.waitForWork(wake_seen, wait_ns);
                    // The wait is no work; the callbacks after it are.
                    start = self.nowNs();
                    if (mgr.pollEach(after_each)) did_work = true;
                }
            }
            turn_now = self.nowNs();
            self.noteWork(start, turn_now);
        }

        // A timer's script reached the agent's memory limit: nothing more
        // (`agentKilled`).
        if (self.agentKilled()) return true;
        // Step 5: the microtasks the timer callbacks queued.
        self.endOfTask();

        // Step 6: a loop with nothing to run for a while asks for the
        // allocator's free memory to go back to the OS - and gives back the
        // heap's spans that have been empty a while.
        self.hearOfCollection();
        self.releaseMemoryWhenIdle(did_work, turn_now);
        self.decommitWhenIdle(did_work);
        self.releaseRestingLayouts(did_work, turn_now);

        // Tasks queued during this turn - by the tasks above or by timer
        // callbacks - wait for the next one, which a non-empty queue makes
        // the caller start at once.
        return did_work or self.hasPendingWork();
    }

    /// How long until the next timer is due (ns), when that is under a
    /// millisecond: what step 4 waits when the whole-millisecond count says
    /// nothing. 0: no timer, or one that is due.
    fn untilNextTimerNs(mgr: *TimerManager) u64 {
        const deadline = mgr.nextDeadlineNs() orelse return 0;
        const now = mgr.nowNs();
        if (deadline <= now) return 0;
        return @intCast(@min(deadline - now, std.time.ns_per_ms));
    }

    /// The first turn behind a collection: what the documents keep to save memory or work lets go of what that made useless
    /// (dom.attribute_block_cache, dom.query_index). A page that draws something at every frame has no rest in which all of it would go.
    fn hearOfCollection(self: *Self) void {
        const queue = self.deferred_teardown orelse return;
        if (queue.dead_objects.over == self.heard_collection) return;
        self.heard_collection = queue.dead_objects.over;
        const scope = self.scope orelse return;
        dom.attribute_block_cache.collectionOver(scope);
        dom.query_index.collectionOver(scope);
    }

    /// Step 6 of a turn: return the allocator's free memory to the OS once
    /// the loop has had nothing to run for memory_release.idle_delay_ns, and
    /// once per idle stretch - the loop asks again only after it has worked
    /// again. Away from the allocation path, where no allocator setting
    /// returns it without slowing every large allocation (lane mem2), and as
    /// browsers return theirs when a page is idle: Chrome's MemoryReclaimer
    /// runs in idle time (base/allocator/partition_alloc_support.cc,
    /// MemoryReclaimerSupport), Firefox purges when the main thread has no
    /// task left, 500 ms after the memory was last reused
    /// (xpcom/threads/TaskController.cpp, MayScheduleMemoryCleanup), WebKit
    /// calls malloc_trim(0) once its process has no visible page
    /// (Source/WebKit/WebProcess/WebProcess.cpp,
    /// nonVisibleProcessEarlyMemoryCleanupTimerFired). The process's gate may
    /// refuse (the hold-off after the last release, any Browser's, or a
    /// release still running): the loop then asks on a later idle turn.
    ///
    /// The loop only starts the release: it runs on a detached thread of its
    /// own (memory_release.Source.platform_source), never on this one - the
    /// allocator's call cannot be interrupted, and a task posted meanwhile
    /// (a worker's reply) must not wait for it. This thread can meet a
    /// release only where it allocates from the arena being trimmed at that
    /// moment.
    ///
    /// `turn_now` is the turn's latest reading of the Browser's clock, which
    /// is the real one unless the Browser's is virtual: the step reads no
    /// clock of its own on a real one, and none at all on a turn that
    /// worked.
    fn releaseMemoryWhenIdle(self: *Self, did_work: bool, turn_now: i64) void {
        if (did_work) return self.memory_idle.worked();
        if (!self.memory_idle.armed) return;
        // Work waiting for the next turn: not idle.
        if (self.runnableQueued() or self.sink.hasPosted() or self.deferredPending()) return self.memory_idle.worked();
        if (!self.memory_idle.idleTurn(if (self.browser_clock.isReal()) turn_now else realMonotonicNs())) return;
        if (self.when_idle) |steps| {
            self.when_idle = null;
            steps.run(steps.context);
        }
        // The storage of dead elements goes whatever the gate says: it is megabytes where a page made many.
        if (self.heap) |heap| dom.prepared_elements.letGoOfStorage(runtime.BrowserScope.ofHeap(heap.heap));
        // And of its other objects: the agent's, a worker's too.
        if (self.deferred_teardown) |queue| queue.dead_objects.letGo();
        // And what the engine keeps of the buffers that pages dropped, for the next ones (GitHub #2429).
        engine.releaseFreedBuffers();
        // The lists queries keep of their documents, first: what they held is
        // returned with the rest ([ruling sel667-49]).
        if (self.scope) |scope| {
            dom.query_index.releaseAll(scope);
            dom.style.restyle_memo.releaseAll(scope);
            dom.attribute_block_cache.releaseAll(scope);
        }
        if (!self.memory_gate.idleReleaseMayStart()) return;
        self.letGoOfCaches();
        if (self.memory_gate.release(.idle)) self.memory_idle.released();
    }

    /// What the Browser's documents keep to save work alone goes before the
    /// allocator's free memory does, so that it is part of it: their prepared
    /// elements (dom.prepared_elements). On the loop's thread, the documents'.
    pub fn letGoOfCaches(self: *Self) void {
        const heap = self.heap orelse return;
        dom.prepared_elements.forgetAll(runtime.BrowserScope.ofHeap(heap.heap));
    }

    /// Steps on the loop's thread, and what they are for.
    pub const WhenIdle = struct {
        context: *anyopaque,
        run: *const fn (context: *anyopaque) void,
    };

    /// Step 6, the pages' part: the boxes of each one that nobody has asked about
    /// for `layout_rest_ns` go (GitHub #1529), whatever else it does meanwhile, and
    /// their memory with the allocator's next release, which this asks for as the
    /// end of a stretch of work does. On an idle turn: there is one behind every
    /// stretch, a question's too, and that is where its rest begins. The loop wakes
    /// for the end of a rest (`idleStepsWaitMs`), and for nothing once the boxes went.
    /// `turn_now` as for `releaseMemoryWhenIdle`.
    fn releaseRestingLayouts(self: *Self, did_work: bool, turn_now: i64) void {
        if (did_work) return;
        const scope = self.scope orelse return;
        const now = if (self.browser_clock.isReal()) turn_now else realMonotonicNs();
        if (self.layouts_due_ns) |due| if (now >= due) {
            self.memory_idle.armed = true;
        };
        const left = html.platform_state.releaseLayouts(scope, .{ .ns = @intCast(now) }, self.layout_rest_ns);
        self.layouts_due_ns = if (left) |ns| now +| @as(i64, @intCast(ns)) else null;
    }

    /// Step 6, the heap's half: on a turn of an idle stretch past
    /// memory_release.idle_delay_ns, decommit the heap's spans that have been
    /// empty for heap.decommit_age_ms (design 5.1: libpas's 1.5 s on Mac),
    /// on this thread - the node partition has no lock - in slices of
    /// `decommit_slice_spans` while `decommit_turn_ns` lasts (Chrome keeps
    /// its foreground reclaim to about a millisecond). Asks again when the
    /// next empty span comes of age, on the idle turn the loop wakes for
    /// then (`idleStepsWaitMs`); a pass that leaves nothing aging is the
    /// stretch's last, until the loop works again. It ran on every idle
    /// turn - a thousand a second while the turn's wait was capped at a
    /// millisecond - and was most of what an idle Browser's thread did
    /// (GH #138: decommitAged's drainMagazines in 35 of the 51 samples a
    /// tab-less Browser was awake in).
    ///
    /// The Profile's heap gives back by itself (profile_thread.zig `giveBack`),
    /// but for what this thread's agents keep of it: that goes to it from here.
    fn decommitWhenIdle(self: *Self, did_work: bool) void {
        const h = self.heap orelse return;
        if (did_work) {
            self.heap_decommit_due_ms = null;
            self.heap_decommit_idle_done = false;
            return;
        }
        if (self.heap_decommit_idle_done) return;
        if (self.runnableQueued() or self.sink.hasPosted() or self.deferredPending()) return;
        const since = self.memory_idle.idle_since_ns orelse return;
        const now_ns = realMonotonicNs();
        if (now_ns - since < memory_release.idle_delay_ns) return;
        const now_ms = realMonotonicMs();
        if (self.heap_decommit_due_ms) |due| if (@as(i32, @bitCast(now_ms -% due)) < 0) return;
        h.setNow(now_ms);
        if (self.profile_heap) |of_profile| {
            of_profile.setNow(now_ms);
            of_profile.giveBackWhatAgentsKeep(now_ms, runtime.heap.decommit_age_ms);
        }
        self.heap_decommit_due_ms = null;
        while (true) {
            const result = h.decommitAged(now_ms, runtime.heap.decommit_age_ms, decommit_slice_spans);
            if (result.next_due_ms) |due| self.heap_decommit_due_ms = due;
            if (!result.more) break;
            if (realMonotonicNs() - now_ns >= decommit_turn_ns) {
                // The rest on the next idle turn.
                self.heap_decommit_due_ms = now_ms;
                return;
            }
        }
        if (self.heap_decommit_due_ms == null) self.heap_decommit_idle_done = true;
    }

    /// When step 6 next has something to do while the loop has nothing to
    /// run, in ms from now (0: on the next turn), or null: nothing until the
    /// loop works again. Both halves wait for the idle stretch to be
    /// memory_release.idle_delay_ns old: the allocator's release once per
    /// stretch - and, when the process's gate held it off, again once the
    /// hold-off ends - and the heap's decommit, then when its next span comes
    /// of age. The stretch begins at the first turn that finds nothing to run
    /// after the loop worked: due at once. Real time, as step 6 reads it. And the
    /// end of the rest of a page's layout, if one is kept (`releaseRestingLayouts`).
    fn idleStepsWaitMs(self: *Self) ?u64 {
        const now = realMonotonicNs();
        const stretch_ripe: i64 = if (self.memory_idle.idle_since_ns) |since| since + memory_release.idle_delay_ns else now;
        var due: ?i64 = null;
        if (self.memory_idle.armed) {
            const not_before = self.memory_gate.hold.not_before_ns.load(.acquire);
            // A release running now (another Browser's): ask again shortly
            // after; its end writes the hold-off, which nothing announces.
            const gate_open = if (memory_release.HoldOff.isRunning(not_before)) now + memory_release.running_recheck_ns else not_before;
            due = @max(stretch_ripe, gate_open);
        }
        if (self.heap != null and !self.heap_decommit_idle_done) {
            var at = stretch_ripe;
            if (self.heap_decommit_due_ms) |due_ms| {
                const left: i64 = @as(i32, @bitCast(due_ms -% realMonotonicMs()));
                at = @max(at, now + @max(left, 0) * std.time.ns_per_ms);
            }
            due = if (due) |d| @min(d, at) else at;
        }
        if (self.layouts_due_ns) |at| due = if (due) |d| @min(d, at) else at;
        const at = due orelse return null;
        if (at <= now) return 0;
        return ceilMs(@intCast(at - now));
    }

    pub const BeforeWait = struct {
        context: *anyopaque,
        run: *const fn (context: *anyopaque, wait_ns: u64) void,
    };

    /// Step 4's wait on the loop's sink, for `wait_ns` at most - or none, when
    /// the sink was posted to or notified since the turn read `wake_seen`.
    fn waitForWork(self: *Self, wake_seen: u32, wait_ns: u64) void {
        if (self.before_wait) |hook| hook.run(hook.context, wait_ns);
        // (Who samples the page's scripts is told that there is nothing to do.)
        engine.setIdle(self.agent, true);
        defer engine.setIdle(self.agent, false);
        self.sink.waitForWorkSince(wake_seen, wait_ns);
    }

    /// The longest step 4 may wait, whatever its wake-ups (step 3): none
    /// when work came while the turn ran - a command step 3b ran may have
    /// queued a task, or the engine a task due now; a millisecond
    /// (native_timer.zig max_block_ms, the worker loop's busy slice) while
    /// the engine's background work may be ready with no word to the sink;
    /// as long as the fetches in flight say, for the few things that they
    /// have to ask for (AgentFetches.sleepBoundMs); otherwise no cap: every
    /// other source of work posts to the sink or is a deadline step 3
    /// counted. docs/event-loop-wake-ups.md lists each thing that a turn
    /// looks at with what wakes the loop for it: a new one needs its row.
    fn waitCapMs(self: *Self) u64 {
        if (self.runnableQueued() or self.sink.hasPosted() or self.deferredPending()) return 0;
        var cap: u64 = std.math.maxInt(u64);
        if (engine.nextEngineTaskDelay(self.agent)) |ns| cap = ceilMs(ns);
        if (self.fetches) |fetches| if (fetches.sleepBoundMs()) |ms| {
            cap = @min(cap, ms);
        };
        if (engine.hasPendingEngineWork(self.agent)) cap = @min(cap, TimerManager.max_block_ms);
        return cap;
    }

    /// `ns` in whole milliseconds, rounded up: a wait for a deadline never
    /// ends before it.
    fn ceilMs(ns: u64) u64 {
        return ns / std.time.ns_per_ms + @intFromBool(ns % std.time.ns_per_ms != 0);
    }

    /// Spans one decommit slice gives back at most (a madvise each: 1-2 us
    /// on macOS, [ARCH] 4.3).
    const decommit_slice_spans: usize = 64;
    /// How long one idle turn decommits at most.
    const decommit_turn_ns: i64 = std.time.ns_per_ms;

    /// The task a posted one becomes on this loop. A global task posted
    /// from another thread names the Window it was queued given
    /// (runtime.CrossThreadTask.global - captured on this thread, copied by
    /// the poster): it becomes the task's document, so the drain classifies
    /// it as any task queued here (runtime.global_tasks, lane queuetask1).
    fn taskOfPosted(item: runtime.CrossThreadTask) Task {
        return .{ .callback = item.run, .context = item.data, .drop = item.drop, .document = item.global, .document_generation = item.global_generation, .settles = item.settles, .posted = true, .source = item.source };
    }

    /// Move what other threads posted to the end of the task queue, in the
    /// order it was posted: each runs as a task of this loop. A task the
    /// queue cannot take is dropped.
    fn takePosted(self: *Self) void {
        var posted: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty;
        defer posted.deinit(self.allocator);
        self.sink.takeAll(&posted, self.allocator) catch {
            // Left in the sink for the next turn.
            std.log.err("event loop: out of memory taking posted tasks", .{});
            return;
        };
        for (posted.items) |item| queueTask(self, taskOfPosted(item));
    }

    /// Run what other threads posted so far - a snapshot: what these tasks
    /// post waits - each followed by a checkpoint. Whether any ran or was
    /// dropped.
    fn runPosted(self: *Self) bool {
        return self.runPostedWith(classifyTask, checkpointAfterTask);
    }

    /// `runPosted`, its tasks classified as the drain classifies them (HTML
    /// 8.1.7.3 step 2.3, "runnable"), in their place - a port's message
    /// still runs ahead of the timers the task before it armed:
    ///
    /// - fully active, or no document (a post that is no global task): run
    ///   now, as the drain runs a task (`runTask`: its time recorded for
    ///   Long Animation Frames, then `after`);
    /// - inactive: queued, so the drain keeps it - with the page's group
    ///   while the back/forward cache holds the page - until its document is
    ///   fully active again;
    /// - gone: dropped, its `drop` freeing what it carries.
    ///
    /// Once a task's script reaches the agent's memory limit, the rest of
    /// the batch never runs (`agentKilled`; GH #418).
    fn runPostedWith(self: *Self, classify: Classify, after: AfterTask) bool {
        invariant.assert(self.batch.items.len == 0, @src());
        self.sink.takeAll(&self.batch, self.allocator) catch return false;
        if (self.batch.items.len == 0) return false;
        defer {
            self.batch.clearAndFree(self.allocator);
            self.batch_read = 0;
        }
        // As in a drain: a test's documents are no real ones.
        const real = self.documents_are_real;
        self.documents_are_real = classify == classifyTask;
        defer self.documents_are_real = real;
        while (self.batch_read < self.batch.items.len) {
            // What the page's scheduler raised meanwhile goes first; the turn
            // may be over with it, and the next one's drain has the rest.
            if (self.scheduled.any(.raised)) {
                @branchHint(.unlikely);
                self.runRaised(classify, after);
                if (self.turn_over) {
                    for (self.batch.items[self.batch_read..]) |rest| queueTask(self, taskOfPosted(rest));
                    break;
                }
            }
            // The agent was killed by a task before this one: this task and
            // the rest are dropped here, each freeing what it carries, as
            // the loop's end drops what is still queued - taken from the
            // sink, they are no longer the sink's to drop.
            if (self.agentKilled()) {
                @branchHint(.unlikely);
                for (self.batch.items[self.batch_read..]) |rest| rest.drop(rest.data);
                break;
            }
            const task = taskOfPosted(self.batch.items[self.batch_read]);
            self.batch_read += 1;
            if (task.document == null) {
                self.runTask(task, after);
                continue;
            }
            switch (classify(task)) {
                .fully_active => self.runTask(task, after),
                .inactive => queueTask(self, task),
                .gone => self.runOrDrop(task, after),
            }
        }
        // And at the boundary after the last one, before the batch goes.
        _ = self.agentKilled();
        return true;
    }

    /// How long one turn frees collected trees at most, past its first slice:
    /// a task that arrives meanwhile waits at most a slice, a timer due
    /// meanwhile at most this - the order of a frame's idle work.
    const deferred_teardown_turn_ns: i64 = 4 * std.time.ns_per_ms;

    /// The agent's deferred teardown, between tasks: a slice, and more while
    /// no task waits and the turn's share lasts - and, past the queue's
    /// `loop_low_water`, down to it whatever waits. Whether any ran.
    /// `wake_seen` is the sink's wake word before the turn looked at anything.
    fn runDeferredTeardown(self: *Self, wake_seen: u32) bool {
        const DeferredTeardown = runtime.gc.DeferredTeardown;
        const queue = self.deferred_teardown orelse return false;
        if (queue.isEmpty()) return false;
        // A work budget, so real time even on a virtual clock - which
        // stands still while the loop works.
        const start = realMonotonicNs();
        while (queue.ownWaits()) {
            _ = queue.runSlice(DeferredTeardown.slice_budget);
            // A slice's frees are held until it ends, as a task's are: the
            // slices run between tasks with no checkpoint of their own.
            if (self.heap) |h| h.purge();
            if (queue.pendingNodes() > DeferredTeardown.loop_low_water) continue;
            if (self.runnableQueued() or self.sink.hasPosted()) break;
            if (realMonotonicNs() - start >= self.teardown_turn_ns) break;
        }
        // The pages that the agent's tabs have left (GitHub #2121): what is due beside what the pages make now, and the rest while
        // nobody waits. Anybody's word ends it, that of the network's thread too: an answer waits for a slice, not for a page.
        if (queue.leftWaits()) {
            _ = queue.runLeft(queue.leftDue(.a_turn));
            while (true) {
                if (self.heap) |h| h.purge();
                if (!queue.leftWaits() or self.isWantedSince(wake_seen)) break;
                if (realMonotonicNs() - start >= self.teardown_turn_ns) break;
                _ = queue.runLeft(DeferredTeardown.left_slice);
            }
        }
        return true;
    }

    /// Whether somebody waits for this turn's end: a task, one that another thread posted, a timer that is due, or whoever woke the loop since
    /// its wake word was `wake_seen` - the network's news, an engine's task.
    fn isWantedSince(self: *Self, wake_seen: u32) bool {
        if (self.runnableQueued() or self.changes_noted or self.sink.hasPosted() or self.sink.wakeWord() != wake_seen) return true;
        const timers = self.timer_manager orelse return false;
        const deadline = timers.nextDeadlineNs() orelse return false;
        return deadline <= timers.nowNs();
    }

    /// Collected trees wait for their teardown, or finalizers the engine's
    /// collector queued wait for their slices (lane finpace1: a slice a turn,
    /// engine.runEngineTasks): the loop turns again instead of waiting - an
    /// idle agent finalizes in back-to-back slices, its timers between them.
    fn deferredPending(self: *const Self) bool {
        const queue = self.deferred_teardown orelse return false;
        return !queue.isEmpty() or queue.finalizersWaiting();
    }

    pub const Owner = struct {
        context: *anyopaque,
        ask: *const fn (context: *anyopaque) void,
    };

    /// Whether the loop's agent is killed - its script reached its memory
    /// limit, or its host ended it (`agent_killed`): one load, at every task
    /// boundary. With the agent killed it is settled here whose the loop is
    /// (`owner`), before the queues are touched. Not with a script beneath, as
    /// where a command asks for turns in a pause: that one may never end, and
    /// such a turn is refused (`in_run_once`).
    pub inline fn agentKilled(self: *const Self) bool {
        if (self.isKilled()) {
            @branchHint(.unlikely);
            if (self.owner) |owner| if (!engine.hasRunningScript(self.agent)) owner.ask(owner.context);
            return true;
        }
        return false;
    }

    /// `agentKilled` inside a task.
    fn isKilled(self: *const Self) bool {
        const flag = self.agent_killed orelse return false;
        return flag.load(.acquire);
    }

    /// HTML "perform a microtask checkpoint", the agent's.
    fn checkpoint(self: *Self) void {
        engine.performMicrotaskCheckpoint(self.agent) catch {};
    }

    /// A task of this loop has ended: its microtask checkpoint, then the
    /// heap's quarantine is purged - what the task freed may be reused now,
    /// when no frame of the task is left on the stack to hold a pointer into
    /// it (allocator-hardening design 3.5).
    fn endOfTask(self: *Self) void {
        self.checkpoint();
        dom.scheduling_state.endOfTask(self.agent);
        // Whether an update of the rendering is needed for what the task and
        // its microtasks changed: one word where nobody waits for a change.
        if (self.changes_noted) rendering.lookAtChanges(self);
        // The task's localStorage writes reach the Profile's shared areas
        // now, after its microtask checkpoint: Firefox's stable state, where
        // CycleCollectedJSContext::AfterProcessTask runs LSSnapshot::Run
        // (xpcom/base/CycleCollectedJSContext.cpp; GH #413, #413-5b,
        // [rulings conc1-71, conc1-72]). One load, no call, while the
        // Browser has no cached areas.
        //
        // A killed agent's too - the end of the task whose script reached
        // the memory limit (GH #418, [ruling oom418-18]): the writes its
        // script made before the kill are kept and told to the other
        // Browsers, as the browsers keep them. Chrome's renderer sends each
        // write to the browser process at the call (third_party/blink/
        // renderer/modules/storage/cached_storage_area.cc, CachedStorageArea
        // ::SetItem: remote_area_->Put inline) and Safari's web process to
        // the network process (Source/WebKit/WebProcess/WebStorage/
        // StorageAreaMap.cpp, StorageAreaMap::setItem: sendWithAsyncReply of
        // NetworkStorageManager::SetItem inline), so a write made before the
        // renderer dies outlives it; and HTML 8.1.4.5 ("killing scripts")
        // stops a script without undoing what it did. Zig only - no script
        // runs - before the loop's crashed check.
        if (self.storage_checkpoint) |slot| if (slot.load(.acquire)) |areas| dom.storage_checkpoint.flush(areas);
        if (self.heap) |h| h.purge();
        self.tasks_ended += 1;
    }

    /// The end of a DevTools session message the CPU throttle's pause ran
    /// (BrowserPause.pauseUntilDeadline): the end of a task, as when the
    /// message runs as a task of its own (`checkpointAfterTask`).
    fn endOfTaskAfterMessage(context: *anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(context));
        self.endOfTask();
    }

    /// The checkpoint after a timer's task (NativeTimerManager.AfterEach).
    fn checkpointAfterTimer(context: *anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(context));
        self.afterTimerTask(checkpointAfterTask);
    }

    /// The end of a timer callback's task, and the task boundary after it.
    /// Each timer callback is a task of its own (HTML 8.6, the timer
    /// initialization steps queue a global task on the timer task source for
    /// each expiry; 8.1.7.3 runs one task per iteration), so the boundary
    /// after one is where the
    /// event loop's urgent work runs, as drainTasks runs it between the
    /// page's queued tasks: the browser's own commands other threads post
    /// urgent (TaskSink.postUrgent: a navigation, Target.closeTarget's
    /// close) and the steps in parallel (`runBetweenTasks`). The order per
    /// callback: its microtask checkpoint, then its storage checkpoint (both
    /// `after`, endOfTask), then runBetweenTasks. A check that the agent was
    /// stopped as crashed (GH #418) goes between the two, after `after` and
    /// before runBetweenTasks.
    ///
    /// Before, the timer step fired every due timer back to back, and urgent
    /// work waited for the batch: a closed tab's busy timers ran on for 0.75
    /// to 13 s ahead of its close, and every other tab of the Browser waited
    /// with them (GH #417). Chromium's renderer scheduler chooses its next
    /// task at every task boundary, from the highest-priority queue first,
    /// and while an urgent message is pending it puts the IPC queue above
    /// the page's tasks, timers included (third_party/blink/renderer/
    /// platform/scheduler/main_thread/main_thread_scheduler_impl.cc,
    /// should_prioritize_ipc_tasks; the mechanism TaskSink.postUrgent
    /// cites; BSD-3, the design, not the code). The check is one length and
    /// two atomic loads (`betweenTasksWaiting`).
    fn afterTimerTask(self: *Self, after: AfterTask) void {
        after(self);
        // The callback's script killed the agent: no urgent work runs after
        // it, and the poll stops (`killedAfterTimer` reads what this check
        // found; GH #418).
        if (self.agentKilled()) {
            @branchHint(.unlikely);
            self.timer_poll_stopped = true;
            return;
        }
        if (self.betweenTasksWaiting()) {
            @branchHint(.unlikely);
            _ = self.runBetweenTasks(after);
        }
        // What the callback had the page's scheduler raise goes in front of
        // the next timer.
        if (self.scheduled.any(.raised)) {
            @branchHint(.unlikely);
            self.runRaised(classifyTask, after);
        }
    }

    /// After a timer's task and its boundary: whether the poll stops, the
    /// task's script having killed the agent - what `afterTimerTask`'s check
    /// of the flag found, read again from no atomic (NativeTimerManager.
    /// AfterEach.stop) - or raised more than this turn runs (`turnGoesOn`).
    fn killedAfterTimer(context: *anyopaque) bool {
        const self: *Self = @ptrCast(@alignCast(context));
        return self.timer_poll_stopped or self.turn_over;
    }

    /// `task` as the drain sees it.
    fn taskOfScheduled(entry: *runtime.ScheduledTask) Task {
        return .{ .callback = runEntry, .context = entry, .drop = dropEntry, .document = entry.document, .document_generation = entry.document_generation, .source = .posted_task };
    }

    fn runEntry(context: ?*anyopaque) void {
        const entry: *runtime.ScheduledTask = @ptrCast(@alignCast(context.?));
        entry.run(entry);
    }

    fn dropEntry(context: ?*anyopaque) void {
        const entry: *runtime.ScheduledTask = @ptrCast(@alignCast(context.?));
        entry.drop(entry);
    }

    fn askScheduled(classify: Classify, entry: *const runtime.ScheduledTask) runtime.ScheduledTasks.Answer {
        return switch (classify(taskOfScheduled(@constCast(entry)))) {
            .fully_active => .runs,
            .inactive => .waits,
            .gone => .gone,
        };
    }

    /// Whether `entry`, the next one of its rank, may run. One that may not is
    /// the next no more.
    fn mayRunScheduled(self: *Self, entry: *runtime.ScheduledTask, classify: Classify) bool {
        switch (askScheduled(classify, entry)) {
            .runs => return true,
            .waits => self.scheduled.park(entry),
            .gone => {
                self.scheduled.remove(entry);
                entry.drop(entry);
            },
        }
        return false;
    }

    fn runScheduled(self: *Self, entry: *runtime.ScheduledTask, after: AfterTask) void {
        self.scheduled.remove(entry);
        self.runTask(taskOfScheduled(entry), after);
    }

    /// Whether the page's scheduler has raised a task that waits.
    pub fn hasRaised(self: *const Self) bool {
        return self.scheduled.any(.raised);
    }

    /// The task of the page's own scheduler that is next at this boundary, or
    /// null where another task is (`scheduled`). `before`: the enqueue order
    /// when the drain began. A user-visible one that was queued since waits
    /// for the next turn, as every other task does; a raised one, which goes
    /// in front of all of them, does not (`turnGoesOn`).
    fn nextScheduled(self: *Self, before: u64, classify: Classify) ?*runtime.ScheduledTask {
        while (true) {
            const entry = self.scheduled.first(.raised) orelse visible: {
                const entry = self.scheduled.first(.visible) orelse return null;
                const unread = self.tasks.items.len - self.drain_read;
                if (entry.order >= before or entry.place > self.scheduled.others - unread) return null;
                break :visible entry;
            };
            if (!self.mayRunScheduled(entry, classify)) continue;
            return if (entry.priority.rank() == .raised and !self.turnGoesOn()) null else entry;
        }
    }

    /// Raised tasks go on in a turn, one after the other - a page that breaks
    /// up its work has many of them, or a chain, each of which schedules the
    /// next - until there is somebody whom they have to let by: another thread
    /// posted something, which may be input; the frame that the page waits for
    /// is due; or whoever turns the loop has waited for this many of them, or
    /// for so long. Then the turn is over at once, and the next one goes on
    /// with them, behind input and the frame. So do those of the background.
    /// (The first of a turn runs: the turn began with a look at all of that.)
    const turn_most = 1_000;

    fn turnGoesOn(self: *Self) bool {
        if (self.turn_left != turn_most) {
            self.turn_over = self.turn_left == 0 or self.sink.hasPosted() or self.framePassed() or self.turnIsLong();
            if (self.turn_over) return false;
        } else self.turn_since_ns = realMonotonicNs();
        self.turn_left -= 1;
        return true;
    }

    /// Whether the refresh moment of a frame that is asked for has passed.
    fn framePassed(self: *Self) bool {
        if (self.frame_clocks.items.len == 0) return false;
        const due = rendering.nextRenderDeadlineOf(self) orelse return false;
        return self.nowNs() >= due;
    }

    /// Real time, as a work budget is (`deferred_teardown_turn_ns`).
    fn turnIsLong(self: *const Self) bool {
        return realMonotonicNs() - self.turn_since_ns >= self.turn_longest_ns;
    }

    /// A task outside the drain is over: what the page's scheduler has raised
    /// goes in front of the next one.
    fn runRaised(self: *Self, classify: Classify, after: AfterTask) void {
        while (self.scheduled.any(.raised) and !self.agentKilled()) {
            // (`before` 0: no other is asked for.)
            const entry = self.nextScheduled(0, classify) orelse return;
            self.runScheduled(entry, after);
        }
    }

    /// The background tasks of the page's scheduler, while nothing else is
    /// runnable, as far as the turn goes: the network, the engine's own tasks
    /// and the idle steps are looked at between two turns. Whether any ran.
    fn runBehind(self: *Self, classify: Classify, after: AfterTask) bool {
        // As in a drain: a test's documents are no real ones.
        const real = self.documents_are_real;
        self.documents_are_real = classify == classifyTask;
        defer self.documents_are_real = real;
        var ran = false;
        while (self.scheduled.first(.behind)) |entry| {
            if (self.agentKilled() or self.othersRunnable() or self.sink.hasPosted() or self.scheduled.anyInFront()) break;
            if (self.timer_manager) |mgr| if (mgr.getNextTimerDeadline() == 0 and untilNextTimerNs(mgr) == 0) break;
            if (!self.mayRunScheduled(entry, classify)) continue;
            if (!self.turnGoesOn()) break;
            self.runScheduled(entry, after);
            ran = true;
        }
        // Not over for the timers' sake: they go in front of these.
        self.turn_over = false;
        return ran;
    }

    /// Run the tasks queued so far, each followed by a microtask checkpoint
    /// (it may have resolved promises). A task they queue waits for the next
    /// turn, as HTML's event loop runs one task per iteration: draining until
    /// the queue was empty let a task that queues a task keep a turn from
    /// ever returning, and with it the deadline its caller checks between
    /// turns. Whether any task ran, or was dropped.
    fn runQueuedTasks(self: *Self) bool {
        return self.drainTasks(classifyTask, checkpointAfterTask);
    }

    /// How a drain classifies a task's document: dom.document_activity's
    /// answer, or a test's.
    const Classify = *const fn (task: Task) dom.document_activity.Activity;

    /// What a drain does after each task it runs: the microtask checkpoint,
    /// or a test's nothing.
    const AfterTask = *const fn (self: *Self) void;

    /// The drain, step 2: each task queued before it began, from the front,
    /// classified by its document (HTML 8.1.7.3 step 2.3, "the first runnable
    /// task in taskQueue"):
    ///
    /// - fully active, or no document: removed and run, then `after`;
    /// - inactive - not fully active, and it may be again: LEFT IN PLACE,
    ///   ahead of every task queued after it, to run once its document is
    ///   fully active again (a task queue is a set, not a queue, for exactly
    ///   this: "grabs the first runnable task ... instead of dequeuing the
    ///   first task");
    /// - gone - it can never be fully active again: removed without running,
    ///   its `drop` freeing what it carries ("destroy a document" step 5
    ///   removes its tasks; here at the first drain after, as before).
    ///
    /// An inactive task of a document the back/forward cache holds goes to
    /// that document's group instead (`suspendDocument`), and a resumed
    /// group's tasks are put back at the front before the drain begins.
    ///
    /// The other waiting tasks - transient: a document not fully active for
    /// the length of a navigation - end up a prefix of the queue, `waiting`
    /// long; every drain classifies them again (O(waiting)). WebKit's EventLoop::run does
    /// the same: a suspended group's tasks are put back, in order, ahead of
    /// those queued meanwhile, a stopped group's are discarded
    /// (WebCore/dom/EventLoop.cpp). Whether any task ran or was dropped.
    ///
    /// The queue moves ONCE per drain: the walk reads each task where it is
    /// and copies a waiting one down behind the waiting ones before it, and
    /// at the end the tasks queued meanwhile are moved down behind those.
    /// Removing each task from the front as it ran moved every task behind
    /// it - a burst of n due timers, n tasks since window timers became
    /// tasks (lane loadpath1), cost n²/2 task copies: two thirds of a
    /// setInterval chain's time in gc_bench. Chromium's sequence manager
    /// pops a task from the front of a deque (WorkQueue over
    /// TaskQueueImpl::TaskDeque); WebKit's EventLoop::run exchanges its queue
    /// for an empty one, walks the old one and appends what it keeps and what
    /// was queued meanwhile to a new vector - neither moves the queue per
    /// task.
    fn drainTasks(self: *Self, classify: Classify, after: AfterTask) bool {
        // The tasks of documents a restore made fully active again come
        // first: they were queued before anything queued while they waited.
        if (self.suspended.items.len != 0) self.spliceResumed();
        // The tasks queued before the drain began: `drain_read` walks them.
        // Those left waiting are `self.tasks.items[0..drain_kept]`; while a
        // task runs, `[drain_kept, drain_read)` holds none - stale copies
        // (nothing reads the queue's tasks during a drain but the drain,
        // `discardDocumentTasks` and `leave`, which skip that range; nothing but a
        // drain and `deinit` removes from it, and queueing appends past
        // `end`, where the walk never goes).
        const end = self.tasks.items.len;
        // Until this drain is done, any queued task may be runnable.
        self.waiting = 0;
        invariant.assert(!self.draining, @src());
        self.draining = true;
        self.drain_kept = 0;
        self.drain_read = 0;
        self.drain_end = end;
        self.drain_mark = null;
        self.render_mark = null;
        self.documents_are_real = classify == classifyTask;
        defer {
            self.documents_are_real = true;
            self.draining = false;
            self.drain_kept = 0;
            self.drain_read = 0;
        }
        // Whether `[drain_read, end)` may still hold a rendering task.
        var rendering_in_drain = self.rendering_queued != 0;
        // Those of the page's own scheduler that waited when the drain began.
        const scheduled_before = self.scheduled.next_order;
        if (self.scheduled.parked.items.len != 0) self.scheduled.unpark(classify, askScheduled);
        // The input events queued before the drain began, `input_read` the
        // ones taken (`input_tasks` is compacted once, at the end).
        const input_end = self.input_tasks.items.len;
        self.input_read = 0;
        defer {
            const taken = self.input_read;
            if (taken != 0) {
                const left = self.input_tasks.items.len - taken;
                std.mem.copyForwards(Task, self.input_tasks.items[0..left], self.input_tasks.items[taken..]);
                self.input_tasks.shrinkRetainingCapacity(left);
            }
            self.input_read = 0;
        }
        var progressed = false;
        while (self.drain_read < end or self.input_read < input_end or self.scheduled.anyInFront()) {
            // A task's script reached the agent's memory limit: the drain
            // ends at this boundary, and what it has not read stays queued -
            // moved down below with what was queued meanwhile - for the
            // loop's end to drop (`agentKilled`).
            if (self.agentKilled()) {
                @branchHint(.unlikely);
                break;
            }
            // What runs between tasks, first: at every boundary, the steps
            // in parallel and the urgent posts that came meanwhile
            // (`between_tasks`).
            if (self.betweenTasksWaiting()) {
                @branchHint(.unlikely);
                if (self.runBetweenTasks(after)) progressed = true;
            }
            // Gecko's input rule, first: an input event ahead of the page's
            // tasks while no frame is armed, or ahead of a queued rendering
            // task (`inputFirst`).
            if (self.input_read < input_end and self.inputFirst(rendering_in_drain)) {
                self.runInputTask(after);
                progressed = true;
                continue;
            }
            // A rendering task the browsers run ahead of the page's tasks,
            // out of its place (`renderingRaised`).
            if (rendering_in_drain and self.renderingRaised()) {
                if (self.takeRenderingTask(end)) |task| {
                    self.runTask(task, after);
                    progressed = true;
                    rendering_in_drain = self.rendering_queued != 0;
                    continue;
                }
                rendering_in_drain = false;
            }
            // The page's own scheduler: what it raised, behind input and a
            // frame that is queued, and a user-visible task in its place
            // (`scheduled`).
            if (self.scheduled.anyInFront()) {
                @branchHint(.unlikely);
                // The input that waits for the page's tasks while a frame is
                // armed (Gecko's InputLow, below) does not wait for these.
                if (self.input_read < input_end and self.scheduled.any(.raised)) {
                    self.runInputTask(after);
                    progressed = true;
                    continue;
                }
                if (self.nextScheduled(scheduled_before, classify)) |entry| {
                    if (rendering_in_drain and entry.priority.rank() == .raised) {
                        if (self.takeRenderingTask(end)) |task| {
                            self.runTask(task, after);
                            progressed = true;
                            rendering_in_drain = self.rendering_queued != 0;
                            continue;
                        }
                        rendering_in_drain = false;
                    }
                    self.runScheduled(entry, after);
                    progressed = true;
                    continue;
                }
                if (self.turn_over or (self.drain_read == end and self.input_read == input_end)) break;
            }
            // Gecko's InputLow: an input event while a frame is armed waits
            // for the page's tasks.
            if (self.drain_read == end) {
                // There may be none: the turn began for the page's scheduler
                // alone, and what ran between tasks took the last of its
                // tasks in front (a client closed the page).
                if (self.input_read == input_end) break;
                self.runInputTask(after);
                progressed = true;
                continue;
            }
            // Read afresh each time: a task that ran may have queued one,
            // and the queue's storage moved.
            const task = self.tasks.items[self.drain_read];
            self.drain_read += 1;
            switch (classify(task)) {
                .inactive => {
                    // A document the back/forward cache holds: into its
                    // group, in queue order.
                    if (self.suspended.items.len != 0) {
                        if (self.groupOf(task)) |group| {
                            if (group.tasks.ensureUnusedCapacity(self.allocator, 1)) {
                                group.tasks.appendAssumeCapacity(task);
                                continue;
                            } else |_| {}
                        }
                    }
                    // Left in the queue, behind the ones left before it:
                    // the next drain asks again.
                    self.tasks.items[self.drain_kept] = task;
                    self.drain_kept += 1;
                },
                .gone => {
                    self.runOrDrop(task, after);
                    progressed = true;
                },
                .fully_active => {
                    self.runTask(task, after);
                    progressed = true;
                },
            }
        }
        // And at the boundary after the last task (or with none queued).
        if (!self.agentKilled() and self.betweenTasksWaiting()) {
            if (self.runBetweenTasks(after)) progressed = true;
        }
        // The tasks queued during the drain follow the waiting ones.
        const kept = self.drain_kept;
        const read = self.drain_read;
        if (kept != read) {
            const queued_meanwhile = self.tasks.items.len - read;
            std.mem.copyForwards(Task, self.tasks.items[kept .. kept + queued_meanwhile], self.tasks.items[read..]);
            self.tasks.shrinkRetainingCapacity(kept + queued_meanwhile);
        }
        self.waiting = kept;
        if (self.drain_mark) |count| {
            self.render_mark = kept + count;
            self.render_mark_due_ns = self.drain_mark_due_ns;
        }
        return progressed;
    }

    /// A task is about to be queued while a drain runs. When the refresh
    /// moment of a frame that is asked for has passed by now, the frame's
    /// place is here (`queueRenderingTask`): behind what was queued so far and
    /// ahead of this task, as Chromium posts BeginMainFrame at the vsync,
    /// whatever the main thread is running. Whoever asked for the frame, and
    /// when: the task under way may have, and then run past its moment (GitHub
    /// #157). A moment that nothing is queued after needs no mark: the frame's
    /// place is the end of the queue.
    ///
    /// Read off the clock at each task queued while a frame is asked for, and
    /// at no other: a clock read a task.
    inline fn noteRefreshMoment(self: *Self) void {
        if (!self.draining or self.drain_mark != null or self.frame_clocks.items.len == 0) return;
        const due = rendering.nextRenderDeadlineOf(self) orelse return;
        if (self.nowNs() < due) return;
        self.drain_mark = self.tasks.items.len - self.drain_end;
        self.drain_mark_due_ns = due;
    }

    /// Whether anything waits to run between tasks: a step in parallel, an
    /// urgent post, or a navigation's news from the network. Cheap - a
    /// length and two atomic loads - since a drain asks it at every task
    /// boundary.
    inline fn betweenTasksWaiting(self: *const Self) bool {
        if (self.between_tasks.items.len != 0) return true;
        if (self.sink.hasUrgent()) return true;
        if (self.fetches) |fetches| if (fetches.hasNavigationNews()) return true;
        return false;
    }

    /// The task boundary's own work (`between_tasks`), each followed by
    /// `after` as a task is: the network's news for a navigation - its
    /// response, which the browser handles the moment it arrives (Chromium's
    /// NavigationURLLoader in the browser process), not once the drain has
    /// run every queued task (step 2c) - then the urgent posts, in the order
    /// they were made, after the steps queued before they were taken; then
    /// every step in parallel, including those the ones before it queue:
    /// steps in parallel wait for no task. They end: each is a step of a
    /// navigation or of the traversal queue, whose next step waits for the
    /// network or for a task it queued. Whether anything ran.
    fn runBetweenTasks(self: *Self, after: AfterTask) bool {
        var ran = false;
        // A pump that delivered nothing (out of memory taking the news, which
        // stays listed) is not asked again until a step has run.
        var pump_idle = false;
        while (true) {
            // A step's script reached the agent's memory limit: nothing more
            // runs between tasks - what is left in `between_tasks` and the
            // sink goes with the loop's end, dropped (`agentKilled`; GH #418).
            if (self.agentKilled()) {
                @branchHint(.unlikely);
                return ran;
            }
            if (!pump_idle) if (self.fetches) |fetches| if (fetches.hasNavigationNews()) {
                // A native frame, as a task is (`runTask`): the news's steps
                // may fire events.
                const frame = engine.enterNativeFrame(self.agent);
                defer frame.leave();
                if (fetches.pump()) {
                    after(self);
                    ran = true;
                } else pump_idle = true;
            };
            if (self.sink.hasUrgent()) self.takeUrgent();
            if (self.between_tasks.items.len == 0) return ran;
            // The pump's news may have run script too.
            if (self.agentKilled()) {
                @branchHint(.unlikely);
                return ran;
            }
            const task = self.between_tasks.orderedRemove(0);
            self.runTask(task, after);
            ran = true;
            pump_idle = false;
        }
    }

    /// Move the urgent posts to the end of `between_tasks`, in the order they
    /// were posted. Out of memory, they stay in the sink for the next look.
    fn takeUrgent(self: *Self) void {
        var posted: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty;
        defer posted.deinit(self.allocator);
        self.sink.takeUrgent(&posted, self.allocator) catch return;
        for (posted.items) |item| {
            // A command, no global task: it names no document.
            const task = taskOfPosted(item);
            invariant.assert(task.document == null, @src());
            self.between_tasks.append(self.allocator, task) catch {
                if (task.drop) |drop| drop(task.context);
            };
        }
    }

    /// Run one task of the drain - fully active, or no document - then
    /// `after` (its microtask checkpoint). A rendering task ending is a
    /// frame (`last_frame_end_ns`).
    inline fn runTask(self: *Self, task: Task, after: AfterTask) void {
        if (self.scope) |scope| if (dom.trace.on(scope, .run_task) != null) return self.runTraced(task, after);
        self.runPlain(task, after);
    }

    /// `runTask` where a client records a trace, which has when each task began and ended (GitHub #415).
    noinline fn runTraced(self: *Self, task: Task, after: AfterTask) void {
        @branchHint(.cold);
        const from = self.nowNs();
        self.runPlain(task, after);
        // (Asked for again: the task may have taken the recorder away.)
        if (dom.trace.on(self.scope orelse return, .run_task)) |recorder| recorder.span(.run_task, from, self.nowNs());
    }

    // inline: `runTask`, as ever.
    inline fn runPlain(self: *Self, task: Task, after: AfterTask) void {
        self.running_source = task.source;
        defer self.running_source = null;
        // HTML 8.1.7.3 steps 2.2 and 2.4: taskStartTime, and "record task
        // start time" given it and the task's document (Long Animation
        // Frames §3.2.1), for a task that has one. Both moments are on the
        // loop's clock, the Browser's, which the window realm's HR-Time
        // reads (GH #573); the throttling below keeps real time.
        const document = if (!self.documents_are_real) null else if (task.document) |named| dom.frame_timing.documentOfTask(named, task.document_generation) else null;
        const document_generation = if (document) |d| runtime.SlabAllocator.generationOf(d) else 0;
        var timed: ?*dom.long_tasks.Current = null;
        if (document) |d| {
            const start_ns = self.nowNs();
            dom.frame_timing.recordTaskStartTime(d, start_ns);
            timed = dom.long_tasks.taskBegins(d, start_ns);
        }
        defer if (document) |d| {
            // Steps 3 and 4.4: taskEndTime, after the task's microtask
            // checkpoint, and "record task end time" - which ends the frame
            // here when no rendering update is coming (§3.2.1 step 8). Not
            // for a document the task destroyed.
            if (runtime.SlabAllocator.generationOf(d) == document_generation)
                dom.frame_timing.recordTaskEndTime(d, self.nowNs(), rendering.renderingExpectedOf(d));
            dom.long_tasks.over(timed);
        };
        // The task and its checkpoint are a native frame of the agent's: what
        // they hand to script - an event to its listeners, from the first to
        // the last - keeps its wrapper, and the values it keeps on traced
        // edges, until the task is over (engine.enterNativeFrame; lane
        // wedge1, GitHub #604).
        const frame = engine.enterNativeFrame(self.agent);
        defer frame.leave();
        if (self.cpu_throttling_rate > 1.0) {
            @branchHint(.unlikely);
            const task_start = realMonotonicNs();
            task.callback(task.context);
            after(self);
            self.throttleAfterWork(realMonotonicNs() - task_start);
        } else {
            task.callback(task.context);
            after(self);
        }
        if (task.source == .rendering) {
            @branchHint(.unlikely);
            self.frameEnded();
        }
    }

    /// A task whose document can never be fully active again: dropped, its
    /// `drop` freeing what it carries ("destroy a document" step 5) - but for
    /// one that only settles a promise, which runs with no document
    /// (`Task.settles`).
    fn runOrDrop(self: *Self, task: Task, after: AfterTask) void {
        if (task.settles) {
            var settling = task;
            settling.document = null;
            return self.runTask(settling, after);
        }
        if (task.drop) |drop| drop(task.context);
    }

    /// The next input event of the drain, then its checkpoint. One that
    /// dispatched a discrete input event raises the next frame (Chromium:
    /// an input queue task that is discrete input moves the state to
    /// kWaitingForInputResponse - main_thread_scheduler_impl.cc
    /// UpdateRenderingPrioritizationStateOnTaskCompleted - for the events
    /// WebInputEvent::IsWebInteractionEvent names).
    fn runInputTask(self: *Self, after: AfterTask) void {
        const task = self.input_tasks.items[self.input_read];
        self.input_read += 1;
        if (self.input_before_render != 0) self.input_before_render -= 1;
        self.discrete_input_ran = false;
        self.runTask(task, after);
        if (self.discrete_input_ran) self.waiting_for_input_response = true;
        self.discrete_input_ran = false;
    }

    /// The input task running now dispatched a discrete input event - a
    /// press or release of a button, a key or a touch point (Chromium's
    /// WebInputEvent::IsWebInteractionEvent:
    /// third_party/blink/public/common/input/web_input_event.h). Nothing for
    /// a task of another source.
    pub fn noteDiscreteInput(self: *Self) void {
        if (self.running_source == .user_input) self.discrete_input_ran = true;
    }

    /// Gecko's cap on the input run ahead of a pending frame:
    /// dom.input_event_queue.duration.max, 8 ms
    /// (modules/libpref/init/StaticPrefList.yaml; firefox ac1fc4756876).
    pub const input_before_render_max_ns: i64 = 8 * std.time.ns_per_ms;

    /// Whether the next input event runs before anything else (golden rule
    /// 2, the integrator's ruling of 2026-11-27: Gecko's model, which the
    /// three browsers' majorities make mechanism by mechanism). Gecko's
    /// InputTaskManager (xpcom/threads/InputTaskManager.cpp,
    /// GetPriorityModifierForEventLoopTurnForStrictVsyncAlignment, with
    /// InputPriorityController; firefox ac1fc4756876) gives input:
    /// - InputHighest while a vsync task is pending, for the input pending
    ///   when it became so and at most 8 ms - here, the input ahead of a
    ///   queued rendering task (`input_before_render`);
    /// - InputHigh, ahead of Normal, while the refresh driver has no next
    ///   tick (nsRefreshDriver::GetNextTickHint() is Nothing) - here, no
    ///   frame clock armed and no rendering task queued;
    /// - InputLow otherwise, behind the page's tasks (the drain runs it once
    ///   they are done).
    /// Chromium runs input at kHighestPriority always (WidgetSchedulerImpl's
    /// input queue; MainThreadSchedulerImpl::ComputePriority) and differs
    /// only in the last case; WebKit raises input not at all (WebPage
    /// dispatches it from its IPC message).
    fn inputFirst(self: *Self, rendering_in_drain: bool) bool {
        if (self.input_before_render != 0) {
            if (rendering_in_drain and self.nowNs() < self.input_before_render_until_ns) return true;
            self.input_before_render = 0;
        }
        return !self.frameArmed();
    }

    /// Whether a frame is coming: a frame clock armed for a refresh moment,
    /// or its rendering task queued (Gecko's GetNextTickHint).
    fn frameArmed(self: *const Self) bool {
        if (self.rendering_queued != 0) return true;
        return rendering.nextRenderDeadlineOf(self) != null;
    }

    /// A rendering task ran: the frame Chromium's starvation and
    /// input-response rules count from (main_thread_scheduler_impl.cc,
    /// UpdateRenderingPrioritizationStateOnTaskCompleted: "A main frame task
    /// resets the rendering prioritization state").
    fn frameEnded(self: *Self) void {
        self.rendering_queued -|= 1;
        self.last_frame_end_ns = self.nowNs();
        self.waiting_for_input_response = false;
        // Gecko's WillRunVsync: the input run ahead of it ends.
        self.input_before_render = 0;
        // Blink's DidCommitFrameToCompositor: the short idle period, until
        // the next frame is expected, for the windows that asked before now
        // (`idleRequestsAllowed`).
        self.short_idle_until_ns = self.nextFrameAfterLastRendering();
        self.idle_requests_before_frame = self.idle_requests.items.len;
    }

    /// The refresh moment after the one the latest rendering update ran for
    /// (Blink's estimated_next_frame_begin, frame_time + interval): the end
    /// of the short idle period after it. Every tab's clock is on the one
    /// grid; the clock that rendered last gives the latest.
    fn nextFrameAfterLastRendering(self: *const Self) i64 {
        var until: i64 = 0;
        for (self.frame_clocks.items) |frames| {
            until = @max(until, frames.nextRefreshAfterLast());
        }
        return until;
    }

    /// How long without a frame starves rendering: Chromium's
    /// kDefaultRenderingStarvationThreshold
    /// (third_party/blink/renderer/platform/scheduler/main_thread/
    /// main_thread_scheduler_impl.h; Chromium 461c62b66d7c).
    pub const rendering_starvation_ns: i64 = 100 * std.time.ns_per_ms;

    /// Whether a queued rendering task runs ahead of the page's tasks
    /// (golden rule 2, the integrator's ruling of 2026-11-27, Chromium's
    /// model): it waits its turn at normal priority, FIFO with the page's
    /// tasks (the compositor queue's kNormalPriority,
    /// MainThreadSchedulerImpl::ComputeCompositorPriority), unless a discrete
    /// input ran since the last frame (kWaitingForInputResponse: the
    /// compositor queue at kHighestPriority until the next frame) or the last
    /// frame ended `rendering_starvation_ns` ago or more (kRenderingStarved:
    /// kVeryHighPriority) - ComputeCompositorPriorityForMainFrame.
    fn renderingRaised(self: *const Self) bool {
        if (self.waiting_for_input_response) return true;
        return self.nowNs() - self.last_frame_end_ns >= rendering_starvation_ns;
    }

    /// Take the first rendering task among the drain's `[drain_read, end)`
    /// out of its place, leaving a task that does nothing in its slot; null
    /// when the drain holds none (the one queued is for the next turn).
    fn takeRenderingTask(self: *Self, end: usize) ?Task {
        var at = self.drain_read;
        while (at < end) : (at += 1) {
            const task = self.tasks.items[at];
            if (task.source != .rendering) continue;
            self.tasks.items[at] = .{ .callback = discardedTask, .context = null, .source = .internal };
            return task;
        }
        return null;
    }

    /// HTML 8.1.7.1: "A task is runnable if its document is either null or
    /// fully active" - and when it is not, whether it may be again.
    fn classifyTask(task: Task) dom.document_activity.Activity {
        const document = task.document orelse return .fully_active;
        return dom.document_activity.activity(document, task.document_generation);
    }

    fn checkpointAfterTask(self: *Self) void {
        self.endOfTask();
    }

    /// Whether a task that may be runnable is queued: one the last drain did
    /// not leave waiting, or any while a drain runs - or a resumed document's
    /// group, which the next drain puts back. A suspended group is not.
    fn runnableQueued(self: *const Self) bool {
        return self.othersRunnable() or self.scheduled.count() != 0;
    }

    /// `runnableQueued` but for the tasks of the page's own scheduler.
    fn othersRunnable(self: *const Self) bool {
        return self.tasks.items.len > self.waiting or self.input_tasks.items.len != 0 or self.between_tasks.items.len != 0 or (self.suspended.items.len != 0 and self.resumedPending());
    }

    /// Whether there is pending work that should keep the loop from idling:
    /// any source of `hasPendingWorkBesidesArming`, or a frame clock with
    /// work that could not arm, out of memory - the next turn arms it
    /// (rendering.clockWaitsToArm, GitHub #574).
    pub fn hasPendingWork(self: *Self) bool {
        return self.hasPendingWorkBesidesArming() or rendering.clockWaitsToArm(self);
    }

    /// `hasPendingWork` but for a frame clock waiting to arm: every other
    /// source of work. An out-of-memory test whose failure never ends asks
    /// it, since memory that stays out never lets the clock arm
    /// (tests/html/oom_round.zig roundDone; [ruling clk574-8]).
    pub fn hasPendingWorkBesidesArming(self: *Self) bool {
        // A task waiting for its document to be fully active again is not
        // work: only a task of this loop can make it so (reactivation), and
        // that task is work of its own (WebKit's
        // EventLoop::hasTasksForFullyActiveDocument).
        if (self.runnableQueued()) return true;
        // Collected trees waiting for their teardown.
        if (self.deferredPending()) return true;
        // A change that no task's end has looked at yet.
        if (self.changes_noted) return true;
        // Posted by another thread, and not taken yet.
        if (self.sink.hasPosted()) return true;
        // A worker this loop owns is running: it may post at any time.
        if (self.sink.sourceCount() > 0) return true;
        // A window waiting for an idle period: one will start - unless it is
        // a page the back/forward cache keeps.
        if (self.idleRequestsRunnable()) return true;
        // A fetch in flight will queue a task when it ends.
        if (self.fetches) |fetches| if (fetches.inFlight() > 0) return true;
        // An armed timer - not a background or an unreferenced one, which
        // keep no loop busy (runtime.native_timer: a document's network
        // idleness check is unreferenced, so a loop run until idle is never
        // held by it, and one that waits anyway wakes for it).
        if (self.timer_manager) |mgr| {
            if (mgr.getActiveTimerCount() > 0) return true;
        }
        return false;
    }

    // ========================================================================
    // Idle periods (HTML 8.1.7.3 step 5; requestIdleCallback)
    // ========================================================================
    //
    // Crane renders nothing, but its rendering opportunities are real: the
    // frame clock (rendering.zig) arms one timer of this loop for the next
    // refresh moment while any window has animation frame callbacks or asked
    // for a frame - computeDeadline's "hasPendingRenders" - and none
    // otherwise. So the loop's timers bound a deadline exactly as
    // computeDeadline step 4's nextRenderDeadline does (WebKit's
    // computeIdleDeadline: the next timer and the next scheduled rendering
    // update). Every timer counts, not only the windows' maps of active
    // timers: the engine's own and idle callbacks' timeouts make deadlines
    // earlier, which a user agent may always do ("The user agent is free to
    // end an idle period early").

    /// The longest an idle period lasts: "last idle period start time plus
    /// 50" (computeDeadline step 1).
    pub const max_idle_period_ns: i64 = 50 * std.time.ns_per_ms;

    /// Work this long, in one stretch of a turn, keeps idle periods away for
    /// as long again: a frame. HTML lets the user agent delay an idle period
    /// ("start an idle period" step 1); a browser starts one after a frame,
    /// and a long task leaves the frame pipeline behind
    /// (requestidlecallback/callback-timeout-when-busy.html: no idle callback
    /// between the tasks of a busy chain of timers).
    pub const long_work_ns: i64 = 16 * std.time.ns_per_ms;

    /// The shortest idle period that starts: 1 ms. "Start an idle period"
    /// step 1 lets the user agent delay one; Blink never starts one shorter
    /// than this (IdleHelper::ComputeNewLongIdlePeriodState,
    /// kMinimumIdlePeriodDuration = 1 ms) and tries again after its next
    /// wake-up. Without it, a timer due in under a millisecond - whole
    /// milliseconds, rounded down, read as due now - made a period that was
    /// over as it began: its "invoke idle callbacks" task found now past the
    /// deadline, ran nothing and asked again, and the next turn started
    /// another, about 100 a millisecond until the timer fired (lane flaky3
    /// found it with a fetch in flight; tests/html/fk2_idle_period_spin_test.zig).
    pub const min_idle_period_ns: i64 = 1 * std.time.ns_per_ms;

    /// `realm`'s window asks for an idle period: `start` runs when the next
    /// one starts. The same steps asking again before then is asking once;
    /// another caller's steps in the same realm (the Window's idle callbacks,
    /// html.icon_loading's default /favicon.ico) are a request of their own.
    pub fn requestIdlePeriod(self: *Self, realm: runtime.Context, start: idle_periods.StartIdlePeriod) void {
        for (self.idle_requests.items) |request| {
            if (request.realm == realm and request.start == start) return;
        }
        self.idle_requests.append(self.allocator, .{ .realm = realm, .start = start }) catch {
            std.log.err("event loop: out of memory asking for an idle period; dropped", .{});
        };
    }

    /// computeDeadline now (ns) for `period`: its end, brought forward by a
    /// timer due sooner - and by the loop's own record when `period` is the
    /// current one, which kept every timer it saw come due.
    pub fn idleDeadline(self: *Self, period: idle_periods.Period) i64 {
        var deadline = period.end_ns;
        if (period.id == self.idle_period_id) deadline = @min(deadline, self.idle_period_end_ns);
        if (self.nextTimerDueNs(self.nowNs())) |due| deadline = @min(deadline, due);
        return deadline;
    }

    /// Step 5, when this turn has no runnable task: "Set this event loop's
    /// last idle period start time to the unsafe shared current time", and
    /// for each same-loop window, "start an idle period" with
    /// computeDeadline. Whether one started.
    fn startIdlePeriod(self: *Self, now: i64) bool {
        if (!self.idleRequestsRunnable()) return false;
        // A runnable task: not idle. Tasks waiting for their documents are
        // not runnable ("has no runnable task"). A task in the loop's sink
        // is runnable too: a port's message (a task on its port message
        // queue, HTML 9.4.4) or another thread's waits there for step 3b or
        // the next turn, and a chain of them never leaves the queue empty.
        if (self.runnableQueued() or self.sink.hasPosted()) return false;
        if (!self.idlePeriodMayStart(now)) return false;
        // Step 5.2's computeDeadline, before anything starts: a period that
        // could not last min_idle_period_ns is delayed ("start an idle
        // period" step 1) until the work that bounds it - the next timer or
        // rendering opportunity - has run.
        var end = now + max_idle_period_ns;
        if (self.nextTimerDueNs(now)) |due| end = @min(end, due);
        if (end - now < min_idle_period_ns) return false;

        // Step 5.1.
        self.last_idle_period_start_ns = now;
        self.idle_period_id += 1;
        self.idle_period_end_ns = end;
        const period: idle_periods.Period = .{ .id = self.idle_period_id, .end_ns = end };

        // Step 5.3: the windows that asked before now - and, in the short
        // idle period after a frame, before that frame ended
        // (`idleRequestsAllowed`). One that asks while its steps run waits
        // for the next idle period.
        const allowed = self.idleRequestsAllowed(now);
        var requests = self.idle_requests;
        self.idle_requests = .empty;
        self.idle_requests_before_frame = 0;
        defer requests.deinit(self.allocator);
        for (requests.items, 0..) |request, index| {
            // A cached page's window keeps asking: its idle callbacks run in
            // an idle period after its restore, not into a page that cannot
            // run script (its "invoke idle callbacks" task names no document).
            // A window that asked after the frame waits for the next period.
            if (index >= allowed or self.idleRequestSuspended(request)) {
                self.idle_requests.append(self.allocator, request) catch {};
                continue;
            }
            request.start(request.realm, period);
        }
        return true;
    }

    /// Whether a window that asked for an idle period may get one: any that
    /// is not a page the back/forward cache keeps.
    fn idleRequestsRunnable(self: *const Self) bool {
        for (self.idle_requests.items) |request| {
            if (!self.idleRequestSuspended(request)) return true;
        }
        return false;
    }

    /// Whether `request` is of a window whose document this loop holds
    /// suspended (`suspendDocument`): only read while a group exists.
    fn idleRequestSuspended(self: *const Self, request: IdleRequest) bool {
        if (self.suspended.items.len == 0) return false;
        if (!request.realm.hasEngine()) return false;
        const record = request.realm.getRealm() orelse return false;
        const global = record.global_object orelse return false;
        for (self.suspended.items) |group| {
            if (group.resumed) continue;
            if (group.window) |window| {
                // The same address, and still that Window (lane winslot1,
                // kind 9): a kept page's Window whose slot went back and was
                // issued again is another window.
                if (window == @as(*anyopaque, @ptrCast(global)) and
                    runtime.SlabAllocator.generationOf(@ptrCast(@alignCast(global))) == group.window_generation) return true;
            }
        }
        return false;
    }

    /// Whether a new idle period may start at `now`: the current one has
    /// ended ("There can only be one idle period active at a given time for
    /// any given Window"), and the loop has not just run long work.
    fn idlePeriodMayStart(self: *Self, now: i64) bool {
        if (now < self.idle_blocked_until_ns) return false;
        if (!self.idleRequestsMayStart(now)) return false;
        if (now >= self.idle_period_end_ns) return true;
        // Still current: a timer due sooner ends it sooner.
        if (self.nextTimerDueNs(now)) |due| self.idle_period_end_ns = @min(self.idle_period_end_ns, due);
        return now >= self.idle_period_end_ns;
    }

    /// requestIdleCallback "start an idle period" step 1 ("Optionally, if
    /// the user agent determines the idle period should be delayed, return
    /// from this algorithm"), decided for the loop: how many of
    /// `idle_requests`, from the first, may start an idle period at `now`.
    /// Crane follows Blink, whose idle periods follow the frames (chromium/src
    /// d5f4b92e2a5f, third_party/blink/renderer/platform/scheduler/
    /// main_thread/main_thread_scheduler_impl.cc and common/idle_helper.cc):
    /// - a frame's start ends any idle period (WillBeginFrame ->
    ///   EndIdlePeriod), so while a frame is coming none starts: 0;
    /// - a committed frame starts a short one, until the next frame is
    ///   expected (DidCommitFrameToCompositor -> StartShortIdlePeriod(now,
    ///   estimated_next_frame_begin)), behind a fence: only the idle tasks
    ///   posted before it run in it (IdleHelper::StartIdlePeriod,
    ///   InsertFence(kNow)) - here, the windows that asked before the last
    ///   frame ended (`idle_requests_before_frame`);
    /// - a long one starts when no frame is expected
    ///   (BeginFrameNotExpectedSoon -> EnableLongIdlePeriod): all of them.
    /// So an idle callback asked for while a frame is coming runs after it.
    /// Chrome and Firefox differ here, and Safari ships no
    /// requestIdleCallback: in a new iframe's load handler, headless Chrome
    /// 157 ran the frame first 12 of 12 times and Firefox 161 the idle
    /// callback 11 of 12 (lane idleattr1's probe, 2026-11-29). The user's
    /// ruling [ruling idleattr1-1] takes Chrome's order: Long Animation
    /// Frames, which only Chrome ships, ends the idle callback's long frame
    /// with its task only when no frame is coming, so its entry is the
    /// iframe's (loaf-script-window-attribution.html, the ancestor and
    /// sibling subtests; Blink's animation_frame_timing_monitor.cc
    /// OnMainThreadTaskCompleted, RequestedMainFramePending).
    fn idleRequestsAllowed(self: *const Self, now: i64) usize {
        const all = self.idle_requests.items.len;
        if (!self.frameArmed()) return all;
        if (now < self.short_idle_until_ns) return @min(self.idle_requests_before_frame, all);
        return 0;
    }

    /// Whether a window allowed to start an idle period now
    /// (`idleRequestsAllowed`) is one that may get one (not a page the
    /// back/forward cache keeps).
    fn idleRequestsMayStart(self: *const Self, now: i64) bool {
        const allowed = self.idleRequestsAllowed(now);
        for (self.idle_requests.items[0..allowed]) |request| {
            if (!self.idleRequestSuspended(request)) return true;
        }
        return false;
    }

    /// How long until a waiting window's idle period can start (ms), when
    /// one is waiting.
    /// A period that would be too short to start waits for the work that
    /// bounds it: the timer or the rendering opportunity due next, which the
    /// turn's wait already ends at - no wake-up of its own.
    fn idleWaitMs(self: *Self, now: i64) ?u64 {
        if (!self.idleRequestsRunnable()) return null;
        // Waiting for a frame: its timer ends the turn's wait.
        if (!self.idleRequestsMayStart(now)) return null;
        const at = @max(self.idle_blocked_until_ns, self.idle_period_end_ns);
        if (at <= now) {
            if (self.nextTimerDueNs(now)) |due| if (due - now < min_idle_period_ns) return null;
            return 0;
        }
        return @intCast(@divTrunc(at - now + std.time.ns_per_ms - 1, std.time.ns_per_ms));
    }

    /// Work from `start` to `end` (ns) a frame long or longer keeps idle
    /// periods away for a frame after it.
    fn noteWork(self: *Self, start: i64, end: i64) void {
        if (end - start >= long_work_ns) self.idle_blocked_until_ns = end + long_work_ns;
    }

    /// When the next timer of this loop comes due (ns), if one is armed -
    /// and no later than the next rendering opportunity the frame clock is
    /// armed for (computeDeadline's nextRenderDeadline, exact: the frame
    /// timer itself counts whole milliseconds).
    /// Whether a rendering update is coming: one of the loop's tabs' frame
    /// clocks has its timer armed (rendering.nextRenderDeadlineOf), or its
    /// rendering task is queued (`queueRenderingTask`) - the frame the timer
    /// was the wait for.
    pub fn renderingArmed(self: *const Self) bool {
        return self.frameArmed();
    }

    fn nextTimerDueNs(self: *Self, now: i64) ?i64 {
        const render = rendering.nextRenderDeadlineOf(self);
        const mgr = self.timer_manager orelse return render;
        // Whole milliseconds, rounded down: never later than the timer.
        const due_in_ms = mgr.getNextTimerDeadline() orelse return render;
        // Saturated (GitHub #175): AbortSignal.timeout() takes up to 2^53 - 1
        // ms, about 9.0e21 ns, past i64 - a timer that far ahead is due at
        // the end of the clock, as Chromium's TimeTicks + TimeDelta saturates
        // (base/test/task_environment.cc FastForwardUntilNoTasksRemain).
        // Multiplied in i64 it overflowed: a page arming one beside a
        // requestIdleCallback() panicked at the idle period's start.
        const due_in_ns = (std.math.cast(i64, due_in_ms) orelse std.math.maxInt(i64)) *| std.time.ns_per_ms;
        const due = now +| due_in_ns;
        return if (render) |r| @min(r, due) else due;
    }

    /// The Browser's clock now (ns): the idle periods' time base, and the
    /// frame clock's and the timers'.
    pub fn nowNs(self: *const Self) i64 {
        return @intCast(self.browser_clock.monotonicNow().ns);
    }

    /// Step 3a: when the turn would wait and the loop is idle - no fetch in
    /// flight and no running worker, either of which may make work at any
    /// moment of real time (Blink's virtual time does not advance while
    /// fetches are pending: kDeterministicLoading) - and a wake-up is due,
    /// a virtual clock moves to it (platform.BrowserClock.
    /// maybeFastForwardToWakeUp) and the turn need not wait. A real clock
    /// answers false. Whether the clock moved.
    fn fastForwardToNextWakeUp(self: *Self, now: i64, with_unreferenced: bool) bool {
        if (self.browser_clock.isReal()) return false;
        if (self.sink.sourceCount() > 0) return false;
        if (self.fetches) |fetches| if (fetches.inFlight() > 0) return false;
        const wake = self.nextWakeUpNs(now, with_unreferenced) orelse return false;
        return self.browser_clock.maybeFastForwardToWakeUp(.{ .ns = @intCast(@max(wake, 0)) });
    }

    /// The loop's next wake-up (ns), exactly: the earliest timer's deadline
    /// (the frame clock's timer is one of them; an unreferenced timer's only
    /// `with_unreferenced`) and, for a window waiting for an idle period,
    /// the moment one may start (`idleWaitMs`, in ns).
    fn nextWakeUpNs(self: *Self, now: i64, with_unreferenced: bool) ?i64 {
        var wake: ?i64 = null;
        if (self.timer_manager) |mgr| {
            // The manager's deadline is i128: one past i64 (GitHub #175: up
            // to 2^53 - 1 ms of AbortSignal.timeout()) saturates to the end
            // of the clock, as `nextTimerDueNs`'s does - a wake-up no clock
            // reaches (the virtual clock refuses one past its range:
            // platform.BrowserClock.maybeFastForwardToWakeUp answers false).
            const next = if (with_unreferenced) mgr.nextDeadlineNs() else mgr.nextReferencedDeadlineNs();
            if (next) |deadline| wake = std.math.cast(i64, deadline) orelse std.math.maxInt(i64);
        }
        if (self.idleRequestsRunnable() and self.idleRequestsMayStart(now)) {
            const at = @max(self.idle_blocked_until_ns, self.idle_period_end_ns);
            if (at > now) wake = if (wake) |w| @min(w, at) else at;
        }
        return wake;
    }

    /// dom.idle_periods' loop half: the browser layer installs it at process
    /// start (Context.installHooks).
    pub const idle_period_hooks: idle_periods.Loop = .{
        .request = hookRequestIdlePeriod,
        .deadline = hookIdleDeadline,
    };

    fn hookRequestIdlePeriod(realm: runtime.Context, start: idle_periods.StartIdlePeriod) void {
        const self = of(realm) orelse return;
        self.requestIdlePeriod(realm, start);
    }

    fn hookIdleDeadline(realm: runtime.Context, period: idle_periods.Period) i64 {
        const self = of(realm) orelse return period.end_ns;
        return self.idleDeadline(period);
    }

    // ========================================================================
    // EventLoop Interface Implementation
    // ========================================================================

    fn queueMicrotask(ptr: *anyopaque, task: Microtask) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        const queued = self.allocator.create(QueuedMicrotask) catch {
            // Dropping is better than crashing: the interface cannot fail.
            std.log.err("event loop: out of memory queueing a microtask; dropped", .{});
            if (task.drop) |drop| drop(task.context);
            return;
        };
        queued.* = .{ .task = task, .allocator = self.allocator, .list = &self.microtasks };
        queued.link();
        // [window_agent_microtask_queues] A native step's microtask joins its
        // relevant realm's window agent's queue (Microtask.realm), which no
        // realm need be current to name - outside script none is, since every
        // realm is entered per call (lane bfh1, [ruling bfh1-6]); one script
        // queues joins the current realm's.
        const queued_in: engine.Error!void = if (task.realm) |realm|
            engine.queueAgentMicrotask(@ptrCast(@alignCast(realm)), QueuedMicrotask.run, queued)
        else
            engine.queueMicrotask(self.agent, QueuedMicrotask.run, queued);
        queued_in catch |err| {
            queued.unlink();
            self.allocator.destroy(queued);
            std.log.err("event loop: a microtask was not queued: {}", .{err});
            if (task.drop) |drop| drop(task.context);
        };
    }

    fn queueTask(ptr: *anyopaque, task: Task) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        // A task with a document may be dropped without running (drainTasks):
        // it must be able to free what it carries.
        invariant.assert(task.document == null or task.drop != null, @src());
        // "Update the rendering" is queued by `queueRenderingTask`, which
        // places it at its refresh moment.
        invariant.assert(task.source != .rendering, @src());
        // Nothing runs behind the kill, and the queues may be another thread's by now (`owner`): what a task
        // queues on its way out goes at once.
        if (self.isKilled()) {
            @branchHint(.unlikely);
            if (task.drop) |drop| drop(task.context);
            return;
        }
        // An input event from outside the page: its own queue (stated at
        // TaskSource.user_input).
        if (task.source == .user_input) {
            invariant.assert(task.document == null, @src());
            self.input_tasks.append(self.allocator, task) catch {
                if (task.drop) |drop| drop(task.context);
            };
            return;
        }
        // A step that runs in parallel: between tasks (`between_tasks`). It
        // is no global task, so it names no document.
        if (task.in_parallel) {
            invariant.assert(task.document == null, @src());
            self.between_tasks.append(self.allocator, task) catch {
                if (task.drop) |drop| drop(task.context);
            };
            return;
        }
        self.noteRefreshMoment();
        self.tasks.append(self.allocator, task) catch {
            // The interface cannot fail, so the task is dropped - and a task
            // that will never run frees what it carries, as at the loop's end:
            // a client counting its outstanding tasks hears of this one too.
            if (task.drop) |drop| drop(task.context);
            std.log.debug("event loop: out of memory queueing a task; dropped", .{});
            return;
        };
        self.scheduled.others += 1;
    }

    /// HTML 8.1.7.3, the window event loop's in-parallel steps, step 3: at
    /// a rendering opportunity - the refresh moment `due_ns` - "queue a
    /// global task on the rendering task source ... to update the
    /// rendering". The task takes its place at that moment: behind the tasks
    /// queued before it and ahead of those queued after it, as Chromium's
    /// BeginMainFrame, posted when the vsync arrives, takes the enqueue order
    /// of that moment (base/task/sequence_manager/task_queue_selector.cc
    /// SelectWorkQueueToService, oldest first within a priority). When the
    /// moment passed during this turn's drain and a task was queued after it,
    /// the place is marked (`render_mark`); otherwise it is the end of the
    /// queue. `task.source` is `.rendering`.
    pub fn queueRenderingTask(self: *Self, task: Task, due_ns: i64) void {
        invariant.assert(task.source == .rendering, @src());
        invariant.assert(task.document == null, @src());
        // As in `queueTask`.
        if (self.isKilled()) {
            @branchHint(.unlikely);
            if (task.drop) |drop| drop(task.context);
            return;
        }
        const at = blk: {
            // A drain walks the queue by index: never insert under it.
            if (self.draining) break :blk self.tasks.items.len;
            const mark = self.render_mark orelse break :blk self.tasks.items.len;
            if (self.render_mark_due_ns != due_ns) break :blk self.tasks.items.len;
            break :blk @min(@max(mark, self.waiting), self.tasks.items.len);
        };
        self.tasks.insert(self.allocator, at, task) catch {
            if (task.drop) |drop| drop(task.context);
            return;
        };
        self.scheduled.insertedAt(self.scheduled.others - (self.tasks.items.len - 1 - at));
        // The marked place now follows this task.
        if (self.render_mark) |mark| {
            if (mark >= at) self.render_mark = mark + 1;
        }
        self.rendering_queued += 1;
        // Gecko's EnterPendingVsyncState: the input pending now runs ahead
        // of the frame, for at most `input_before_render_max_ns`.
        if (self.input_tasks.items.len != 0 and self.input_before_render == 0) {
            self.input_before_render = self.input_tasks.items.len;
            self.input_before_render_until_ns = self.nowNs() + input_before_render_max_ns;
        }
    }

    fn runMicrotasks(ptr: *anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.checkpoint();
    }

    fn runOnce(ptr: *anyopaque) bool {
        const self: *Self = @ptrCast(@alignCast(ptr));
        return self.runOnceBlocking(DEFAULT_MAX_WAIT_MS);
    }

    fn promiseAllocator(ptr: *anyopaque) Allocator {
        const self: *Self = @ptrCast(@alignCast(ptr));
        return self.promise_arena.allocator();
    }
};

/// The process's monotonic clock, in nanoseconds: what bounds the loop's own
/// work (`runDeferredTeardown`), whatever the Browser's clock.
fn realMonotonicNs() i64 {
    return @intCast(platform.monotonicNow().ns);
}

/// The same clock in milliseconds, wrapping: the heap engine's clock (span
/// ages only ever subtract two readings).
fn realMonotonicMs() u32 {
    return @truncate(@as(u64, @intCast(realMonotonicNs())) / std.time.ns_per_ms);
}

/// The tasks of a document the back/forward cache holds.
const SuspendedGroup = struct {
    document: *anyopaque,
    document_generation: u64,
    window: ?*anyopaque,
    window_generation: u64,
    tasks: std.ArrayListUnmanaged(Task) = .empty,
    resumed: bool = false,
};

/// A same-loop window waiting for an idle period. Its realm is BORROWED: work
/// on the realm's own agent may keep it across turns, and the start steps
/// check `hasEngine()` before they reach the window.
const IdleRequest = struct {
    realm: runtime.Context,
    start: idle_periods.StartIdlePeriod,
};

/// A host microtask in the agent's queue, until it runs.
const QueuedMicrotask = struct {
    task: Microtask,
    allocator: Allocator,
    /// The loop's list head (`EventLoop.microtasks`), while the loop lives.
    list: *?*QueuedMicrotask,
    prev: ?*QueuedMicrotask = null,
    next: ?*QueuedMicrotask = null,
    /// The loop has ended: free this when it runs, and run nothing.
    orphaned: bool = false,

    fn link(self: *QueuedMicrotask) void {
        self.next = self.list.*;
        if (self.next) |next| next.prev = self;
        self.list.* = self;
    }

    fn unlink(self: *QueuedMicrotask) void {
        if (self.prev) |prev| prev.next = self.next else self.list.* = self.next;
        if (self.next) |next| next.prev = self.prev;
        self.prev = null;
        self.next = null;
    }

    fn run(data: ?*anyopaque) void {
        const self: *QueuedMicrotask = @ptrCast(@alignCast(data.?));
        const task = self.task;
        const orphaned = self.orphaned;
        if (!orphaned) self.unlink();
        self.allocator.destroy(self);
        if (orphaned) return;
        task.callback(task.context);
    }
};

// ============================================================================
// Tests: the idle period step, without an engine (no turn is run - a turn's
// microtask checkpoint needs the agent).
// ============================================================================

const testing = std.testing;

/// A loop over no agent: the idle period steps never reach it.
/// A loop of a real agent of the build's engine (engine.createAgent, as
/// LateMicrotask's below): the tasks a drain runs run in the native frame
/// every task runs in (engine.enterNativeFrame), as in production. Ended,
/// with its agent, by `endTestLoop`.
fn testLoop() !EventLoop {
    const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &.{}, .allocator = testing.allocator });
    errdefer engine.destroyAgent(agent);
    var loop = try EventLoop.init(agent, testing.allocator);
    // No turn of a test's is over for the time that its host took.
    loop.turn_longest_ns = std.math.maxInt(i64);
    return loop;
}

/// `testLoop`'s loop ends, then its agent - Browser.deinit's order.
fn endTestLoop(loop: *EventLoop) void {
    const agent = loop.agent;
    loop.deinit();
    engine.destroyAgent(agent);
}

/// A window, as the idle period steps see it: its realm, and what its start
/// steps were given.
const TestWindow = struct {
    realm: runtime.ContextData = undefined,
    starts: usize = 0,
    period: idle_periods.Period = undefined,
    /// Another caller's steps in the same realm (startOther).
    other_starts: usize = 0,

    fn start(realm: runtime.Context, period: idle_periods.Period) void {
        const self: *TestWindow = @fieldParentPtr("realm", realm);
        self.starts += 1;
        self.period = period;
    }

    fn startOther(realm: runtime.Context, period: idle_periods.Period) void {
        _ = period;
        const self: *TestWindow = @fieldParentPtr("realm", realm);
        self.other_starts += 1;
    }
};

fn noop(_: ?*anyopaque) void {}

test "an idle period starts only with no task queued, for each window that asked, once" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var a: TestWindow = .{};
    var b: TestWindow = .{};

    loop.requestIdlePeriod(&a.realm, &TestWindow.start);
    loop.requestIdlePeriod(&a.realm, &TestWindow.start);
    loop.requestIdlePeriod(&b.realm, &TestWindow.start);
    try testing.expectEqual(@as(usize, 2), loop.idle_requests.items.len);
    try testing.expect(loop.hasPendingWork());

    // A runnable task: the loop is not idle.
    try loop.tasks.append(testing.allocator, .{ .callback = &noop, .context = null, .source = .internal });
    try testing.expect(!loop.startIdlePeriod(1_000 * std.time.ns_per_ms));
    try testing.expectEqual(@as(usize, 0), a.starts);
    _ = loop.tasks.orderedRemove(0);

    const now: i64 = 1_000 * std.time.ns_per_ms;
    try testing.expect(loop.startIdlePeriod(now));
    try testing.expectEqual(@as(usize, 1), a.starts);
    try testing.expectEqual(@as(usize, 1), b.starts);
    // computeDeadline with no timer: the 50 ms cap.
    try testing.expectEqual(now + EventLoop.max_idle_period_ns, a.period.end_ns);
    try testing.expectEqual(a.period.id, b.period.id);
    try testing.expectEqual(now, loop.last_idle_period_start_ns);
    // Every request was answered.
    try testing.expectEqual(@as(usize, 0), loop.idle_requests.items.len);
    try testing.expect(!loop.startIdlePeriod(now + EventLoop.max_idle_period_ns));
}

test "two callers in one realm each get the idle period they asked for" {
    // The Window's idle callbacks and the document's default /favicon.ico
    // (html.icon_loading, the user's ruling icon2-8) ask for an idle period of
    // the same realm with different steps: each must run; the same caller
    // asking twice is still asking once.
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var a: TestWindow = .{};

    loop.requestIdlePeriod(&a.realm, &TestWindow.start);
    loop.requestIdlePeriod(&a.realm, &TestWindow.startOther);
    loop.requestIdlePeriod(&a.realm, &TestWindow.startOther);
    try testing.expectEqual(@as(usize, 2), loop.idle_requests.items.len);
    try testing.expect(loop.startIdlePeriod(1_000 * std.time.ns_per_ms));
    try testing.expectEqual(@as(usize, 1), a.starts);
    try testing.expectEqual(@as(usize, 1), a.other_starts);
}

test "the next idle period waits for the current one's deadline" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var a: TestWindow = .{};
    const t0: i64 = 1_000 * std.time.ns_per_ms;

    loop.requestIdlePeriod(&a.realm, &TestWindow.start);
    try testing.expect(loop.startIdlePeriod(t0));
    const first = a.period;
    // Asked again from inside the period: it waits for the next one.
    loop.requestIdlePeriod(&a.realm, &TestWindow.start);
    try testing.expect(!loop.startIdlePeriod(t0 + 10 * std.time.ns_per_ms));
    try testing.expectEqual(@as(?u64, 40), loop.idleWaitMs(t0 + 10 * std.time.ns_per_ms));
    try testing.expect(loop.startIdlePeriod(t0 + EventLoop.max_idle_period_ns));
    try testing.expectEqual(@as(usize, 2), a.starts);
    try testing.expect(a.period.id > first.id);
}

test "the next timer brings an idle period's deadline forward" {
    // A Browser clock that stands still until the test moves it: on the real
    // clock the time between arming a timer and reading `now` is whatever
    // the host gives the thread (GH #159: a 20 ms stall on a starved host
    // left the 20 ms timer due, and the idle period it bounds too short to
    // start - the last case below).
    const StillClock = struct {
        ns: u64 = 1_000 * std.time.ns_per_s,

        fn monotonic(context: ?*anyopaque) callconv(.c) u64 {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            return self.ns;
        }

        fn wall(context: ?*anyopaque) callconv(.c) i64 {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            return @intCast(self.ns);
        }

        /// The test never turns the loop: nothing fast-forwards.
        fn fastForward(_: ?*anyopaque, _: u64) callconv(.c) bool {
            return false;
        }

        fn browserClock(self: *@This()) platform.BrowserClock {
            return .{ .context = self, .monotonic_now = monotonic, .wall_now = wall, .fast_forward_to = fastForward };
        }

        fn advanceMs(self: *@This(), ms: u64) void {
            self.ns += ms * std.time.ns_per_ms;
        }
    };

    {
        var clock: StillClock = .{};
        var loop = try EventLoop.initWithClock(@ptrFromInt(@alignOf(usize)), testing.allocator, clock.browserClock(), testing.allocator);
        defer loop.deinit();
        var a: TestWindow = .{};
        const mgr = loop.timer_manager.?;
        const id = mgr.setTimeout(20, &noop, null);
        defer _ = mgr.clearTimeout(id);

        const now = loop.nowNs();
        loop.requestIdlePeriod(&a.realm, &TestWindow.start);
        try testing.expect(loop.startIdlePeriod(now));
        const end = a.period.end_ns;
        // computeDeadline: the timer's deadline, sooner than the 50 ms cap.
        try testing.expectEqual(now + 20 * std.time.ns_per_ms, end);
        // Asked again, the deadline is no later than it was.
        try testing.expect(loop.idleDeadline(a.period) <= end);
        // A timer armed during the period, due sooner, brings it forward.
        clock.advanceMs(5);
        const sooner = mgr.setTimeout(1, &noop, null);
        defer _ = mgr.clearTimeout(sooner);
        try testing.expectEqual(loop.nowNs() + 1 * std.time.ns_per_ms, loop.idleDeadline(a.period));
    }
    {
        // The timer came due before the period could start: a period that
        // could not last min_idle_period_ns is delayed ("start an idle
        // period" step 1) until the timer has run.
        var clock: StillClock = .{};
        var loop = try EventLoop.initWithClock(@ptrFromInt(@alignOf(usize)), testing.allocator, clock.browserClock(), testing.allocator);
        defer loop.deinit();
        var a: TestWindow = .{};
        const mgr = loop.timer_manager.?;
        const id = mgr.setTimeout(20, &noop, null);
        defer _ = mgr.clearTimeout(id);
        clock.advanceMs(20);
        loop.requestIdlePeriod(&a.realm, &TestWindow.start);
        try testing.expect(!loop.startIdlePeriod(loop.nowNs()));
        try testing.expectEqual(@as(usize, 0), a.starts);
    }
}

test "work a frame long keeps idle periods away for a frame" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var a: TestWindow = .{};
    const ms = std.time.ns_per_ms;

    // Short work changes nothing.
    loop.noteWork(1_000 * ms, 1_005 * ms);
    loop.requestIdlePeriod(&a.realm, &TestWindow.start);
    try testing.expect(loop.startIdlePeriod(1_005 * ms));

    // Long work: none until a frame after it ends.
    loop.noteWork(2_000 * ms, 2_020 * ms);
    loop.requestIdlePeriod(&a.realm, &TestWindow.start);
    try testing.expect(!loop.startIdlePeriod(2_030 * ms));
    try testing.expectEqual(@as(?u64, 6), loop.idleWaitMs(2_030 * ms));
    try testing.expect(loop.startIdlePeriod(2_036 * ms));
}

test "a task with no document is runnable" {
    try testing.expectEqual(dom.document_activity.Activity.fully_active, EventLoop.classifyTask(.{ .callback = &noop, .context = null, .source = .internal }));
}

/// What a test task carries: whether it ran or was dropped.
const Tally = struct {
    ran: u32 = 0,
    dropped: u32 = 0,

    fn run(data: ?*anyopaque) void {
        const self: *Tally = @ptrCast(@alignCast(data.?));
        self.ran += 1;
    }

    fn drop(data: ?*anyopaque) void {
        const self: *Tally = @ptrCast(@alignCast(data.?));
        self.dropped += 1;
    }
};

test "a task the queue cannot take is dropped, not leaked" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    var loop = try EventLoop.init(@ptrFromInt(@alignOf(usize)), failing.allocator());
    defer loop.deinit();
    var tally: Tally = .{};
    // The next allocation - the queue's growth - fails.
    failing.fail_index = failing.alloc_index;
    loop.eventLoop().queueTask(.{ .callback = &Tally.run, .context = &tally, .drop = &Tally.drop, .source = .internal });
    try testing.expectEqual(@as(usize, 0), loop.tasks.items.len);
    try testing.expectEqual(@as(u32, 1), tally.dropped);
    try testing.expectEqual(@as(u32, 0), tally.ran);
}

/// A task's document, as the drain tests classify it: its activity is
/// whatever the test sets.
const TestDocument = struct {
    activity: dom.document_activity.Activity = .fully_active,

    fn classify(task: Task) dom.document_activity.Activity {
        const document: *TestDocument = @ptrCast(@alignCast(task.document orelse return .fully_active));
        return document.activity;
    }
};

/// The drain tests run no agent: nothing after each task.
fn noCheckpoint(_: *EventLoop) void {}

/// A test task that records the order tasks ran in.
const Ordered = struct {
    log: *std.ArrayListUnmanaged(u8),
    name: u8,
    dropped: bool = false,
    /// A task this one queues when it runs.
    queues: ?*Ordered = null,
    loop: ?*EventLoop = null,
    /// What `task` queues it as: an in-parallel step instead of a task.
    in_parallel: bool = false,
    /// Posted, urgent and plain, to the loop's sink when this one runs.
    posts_urgent: ?*Ordered = null,
    posts_plain: ?*Ordered = null,

    fn run(data: ?*anyopaque) void {
        const self: *Ordered = @ptrCast(@alignCast(data.?));
        self.log.append(testing.allocator, self.name) catch {};
        if (self.queues) |next| self.loop.?.eventLoop().queueTask(next.task(null));
        if (self.posts_urgent) |next| _ = self.loop.?.taskSink().postUrgent(next.posted());
        if (self.posts_plain) |next| _ = self.loop.?.taskSink().post(next.posted());
    }

    fn drop(data: ?*anyopaque) void {
        const self: *Ordered = @ptrCast(@alignCast(data.?));
        self.dropped = true;
    }

    fn task(self: *Ordered, document: ?*TestDocument) Task {
        return .{ .callback = &run, .context = self, .drop = &drop, .document = document, .document_generation = 0, .source = .internal, .in_parallel = self.in_parallel };
    }

    fn posted(self: *Ordered) runtime.CrossThreadTask {
        return .{ .run = &run, .drop = &drop, .data = self, .source = .internal };
    }
};

test "a task whose document is not fully active stays queued, in place, and is not work waiting" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var first: TestDocument = .{ .activity = .inactive };
    var second: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    var c: Ordered = .{ .log = &log, .name = 'c' };
    const queue = loop.eventLoop();
    queue.queueTask(a.task(&first));
    queue.queueTask(b.task(null));
    queue.queueTask(c.task(&second));

    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    try testing.expectEqualStrings("b", log.items);
    // Neither run nor dropped: still queued, in their order, at the front.
    try testing.expect(!a.dropped and !c.dropped);
    try testing.expectEqual(@as(usize, 2), loop.tasks.items.len);
    try testing.expectEqual(@as(?*anyopaque, &a), loop.tasks.items[0].context);
    try testing.expectEqual(@as(?*anyopaque, &c), loop.tasks.items[1].context);
    try testing.expectEqual(@as(usize, 2), loop.waiting);
    // Not work: the loop may idle, and wait, with them queued.
    try testing.expect(!loop.runnableQueued());
    try testing.expect(!loop.hasPendingWork());
    // A drain that finds only waiting tasks did nothing.
    try testing.expect(!loop.drainTasks(TestDocument.classify, noCheckpoint));
    try testing.expectEqualStrings("b", log.items);
}

test "a waiting task runs once its document is fully active again, before the tasks queued after it" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var document: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var d: Ordered = .{ .log = &log, .name = 'd' };
    const queue = loop.eventLoop();
    queue.queueTask(a.task(&document));
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqual(@as(usize, 1), loop.waiting);

    // Queued after it: work again.
    queue.queueTask(d.task(null));
    try testing.expect(loop.hasPendingWork());
    document.activity = .fully_active;
    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    try testing.expectEqualStrings("ad", log.items);
    try testing.expectEqual(@as(usize, 0), loop.tasks.items.len);
    try testing.expectEqual(@as(usize, 0), loop.waiting);
}

test "a waiting task whose document is gone is dropped without running" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var document: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    loop.eventLoop().queueTask(a.task(&document));
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expect(!a.dropped);

    // Destroyed: "remove any tasks whose document is document".
    document.activity = .gone;
    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    try testing.expect(a.dropped);
    try testing.expectEqualStrings("", log.items);
    try testing.expectEqual(@as(usize, 0), loop.tasks.items.len);
    try testing.expectEqual(@as(usize, 0), loop.waiting);
}

test "a task whose document is gone is dropped at once, and one with none runs" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var gone: TestDocument = .{ .activity = .gone };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    loop.eventLoop().queueTask(a.task(&gone));
    loop.eventLoop().queueTask(b.task(null));
    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    try testing.expect(a.dropped);
    try testing.expectEqualStrings("b", log.items);
    try testing.expectEqual(@as(usize, 0), loop.tasks.items.len);
}

test "a task queued while waiting tasks are passed over waits for the next drain, behind them" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var document: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var e: Ordered = .{ .log = &log, .name = 'e' };
    var b: Ordered = .{ .log = &log, .name = 'b', .queues = &e, .loop = &loop };
    const queue = loop.eventLoop();
    queue.queueTask(a.task(&document));
    queue.queueTask(b.task(null));
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    // b ran and queued e; e waits for the next turn, behind a.
    try testing.expectEqualStrings("b", log.items);
    try testing.expectEqual(@as(usize, 1), loop.waiting);
    try testing.expectEqual(@as(usize, 2), loop.tasks.items.len);
    try testing.expectEqual(@as(?*anyopaque, &e), loop.tasks.items[1].context);
    try testing.expect(loop.hasPendingWork());
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqualStrings("be", log.items);
    try testing.expectEqual(@as(usize, 1), loop.waiting);
}

test "one drain over waiting, runnable and gone tasks keeps the waiting ones in order, ahead of what the runnable ones queued" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var first: TestDocument = .{ .activity = .inactive };
    var second: TestDocument = .{ .activity = .inactive };
    var gone: TestDocument = .{ .activity = .gone };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var e: Ordered = .{ .log = &log, .name = 'e' };
    var g: Ordered = .{ .log = &log, .name = 'g' };
    var b: Ordered = .{ .log = &log, .name = 'b', .queues = &e, .loop = &loop };
    var c: Ordered = .{ .log = &log, .name = 'c' };
    var d: Ordered = .{ .log = &log, .name = 'd' };
    var f: Ordered = .{ .log = &log, .name = 'f', .queues = &g, .loop = &loop };
    queueAll(&loop, &.{ a.task(&first), b.task(null), c.task(&gone), d.task(&second), f.task(null) });

    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    // The runnable ones ran in queue order, the gone one was dropped, and
    // what b and f queued waits for the next drain, behind a and d.
    try testing.expectEqualStrings("bf", log.items);
    try testing.expect(c.dropped and !a.dropped and !d.dropped);
    try testing.expectEqual(@as(usize, 4), loop.tasks.items.len);
    for ([_]*Ordered{ &a, &d, &e, &g }, loop.tasks.items) |expected, task| {
        try testing.expectEqual(@as(?*anyopaque, expected), task.context);
    }
    try testing.expectEqual(@as(usize, 2), loop.waiting);

    first.activity = .fully_active;
    second.activity = .gone;
    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    try testing.expectEqualStrings("bfaeg", log.items);
    try testing.expect(d.dropped);
    try testing.expectEqual(@as(usize, 0), loop.tasks.items.len);
    try testing.expectEqual(@as(usize, 0), loop.waiting);
}

test "a drain of a burst runs every task in order, and each one queued meanwhile once, at the next drain" {
    // A burst of due timers is a burst of tasks (lane loadpath1): 5,000 in
    // one drain, each queueing one more, as gc_bench's setTimeout(0) burst
    // and setInterval chain do.
    var loop = try testLoop();
    defer endTestLoop(&loop);
    const n = 5_000;
    const Run = struct {
        loop: *EventLoop,
        /// The index of the next task expected to run.
        next: usize = 0,
        ran: usize = 0,
        in_order: bool = true,
        requeue: bool = true,
    };
    const Slot = struct {
        run: *Run,
        index: usize,
        fn task(context: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            const state = self.run;
            if (self.index != state.next) state.in_order = false;
            state.next = (self.index + 1) % n;
            state.ran += 1;
            if (state.requeue) state.loop.eventLoop().queueTask(.{ .callback = &task, .context = self, .source = .internal });
        }
    };
    var state: Run = .{ .loop = &loop };
    const slots = try testing.allocator.alloc(Slot, n);
    defer testing.allocator.free(slots);
    for (slots, 0..) |*slot, index| {
        slot.* = .{ .run = &state, .index = index };
        loop.eventLoop().queueTask(.{ .callback = &Slot.task, .context = slot, .source = .internal });
    }
    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    try testing.expectEqual(@as(usize, n), state.ran);
    try testing.expect(state.in_order);
    // What they queued, in order, waits for the next drain.
    try testing.expectEqual(@as(usize, n), loop.tasks.items.len);
    try testing.expectEqual(@as(usize, 0), loop.waiting);
    state.requeue = false;
    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    try testing.expectEqual(@as(usize, 2 * n), state.ran);
    try testing.expect(state.in_order);
    try testing.expectEqual(@as(usize, 0), loop.tasks.items.len);
}

test "the loop's end drops a waiting task" {
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var document: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    {
        var loop = try testLoop();
        defer endTestLoop(&loop);
        loop.eventLoop().queueTask(a.task(&document));
        _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
        try testing.expect(!a.dropped);
    }
    try testing.expect(a.dropped);
    try testing.expectEqualStrings("", log.items);
}

// ----------------------------------------------------------------------------
// Between tasks (GH #220): in-parallel steps and urgent posts run at the next
// task boundary, ahead of the page's queued tasks, which keep their order.
// ----------------------------------------------------------------------------

test "an in-parallel step a task queues runs at the next task boundary, ahead of the page's tasks queued before it, which keep their order" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var step: Ordered = .{ .log = &log, .name = 'P', .in_parallel = true };
    var a: Ordered = .{ .log = &log, .name = 'a', .queues = &step, .loop = &loop };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    var c: Ordered = .{ .log = &log, .name = 'c' };
    queueAll(&loop, &.{ a.task(null), b.task(null), c.task(null) });
    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    try testing.expectEqualStrings("aPbc", log.items);
    try testing.expectEqual(@as(usize, 0), loop.tasks.items.len);
    try testing.expectEqual(@as(usize, 0), loop.between_tasks.items.len);
}

test "an in-parallel step another one queues runs at the same boundary: steps in parallel wait for no task" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var second: Ordered = .{ .log = &log, .name = '2', .in_parallel = true };
    var first: Ordered = .{ .log = &log, .name = '1', .in_parallel = true, .queues = &second, .loop = &loop };
    var a: Ordered = .{ .log = &log, .name = 'a', .queues = &first, .loop = &loop };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    queueAll(&loop, &.{ a.task(null), b.task(null) });
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqualStrings("a12b", log.items);
}

test "a task an in-parallel step queues waits behind the page's tasks queued before it" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var queued: Ordered = .{ .log = &log, .name = 'q' };
    var step: Ordered = .{ .log = &log, .name = 'P', .in_parallel = true, .queues = &queued, .loop = &loop };
    var a: Ordered = .{ .log = &log, .name = 'a', .queues = &step, .loop = &loop };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    queueAll(&loop, &.{ a.task(null), b.task(null) });
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    // The task the step queued is a task: the next turn's, after b.
    try testing.expectEqualStrings("aPb", log.items);
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqualStrings("aPbq", log.items);
}

test "an urgent post runs at the next task boundary, ahead of the page's queued tasks; a plain post waits for the turn's end" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var urgent: Ordered = .{ .log = &log, .name = 'U' };
    var plain: Ordered = .{ .log = &log, .name = 'X' };
    var a: Ordered = .{ .log = &log, .name = 'a', .posts_urgent = &urgent, .posts_plain = &plain, .loop = &loop };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    var c: Ordered = .{ .log = &log, .name = 'c' };
    queueAll(&loop, &.{ a.task(null), b.task(null), c.task(null) });
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqualStrings("aUbc", log.items);
    try testing.expect(!loop.taskSink().hasUrgent());
    // The plain post is still the sink's: step 3b's.
    try testing.expect(loop.taskSink().hasPosted());
    try testing.expect(loop.runPostedWith(TestDocument.classify, noCheckpoint));
    try testing.expectEqualStrings("aUbcX", log.items);
}

test "a timer callback's task boundary runs the urgent posts before the next due timer's callback" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    const timers = try TimerManager.init(testing.allocator);
    defer timers.deinit();
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    // Two timers due in one poll; the first one's callback posts urgent work
    // (as Target.closeTarget posts its close, GH #417).
    var urgent: Ordered = .{ .log = &log, .name = 'U' };
    var a: Ordered = .{ .log = &log, .name = 'a', .posts_urgent = &urgent, .loop = &loop };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    _ = timers.setTimeout(0, &Ordered.run, &a);
    _ = timers.setTimeout(0, &Ordered.run, &b);
    const Hook = struct {
        fn run(context: *anyopaque) void {
            const self: *EventLoop = @ptrCast(@alignCast(context));
            self.afterTimerTask(noCheckpoint);
        }
    };
    try testing.expect(timers.pollEach(.{ .context = &loop, .run = Hook.run }));
    // Each timer callback is a task (HTML 8.1.7.3): the urgent post runs at
    // the boundary after a's, before b's.
    try testing.expectEqualStrings("aUb", log.items);
    try testing.expect(!loop.taskSink().hasUrgent());
}

/// An `Ordered` task whose script reaches the agent's memory limit: it runs,
/// then the agent is killed (HostHooks.scriptExceededMemoryLimit sets the
/// flag the loop reads; GH #418).
const Killer = struct {
    ordered: Ordered,
    killed: *std.atomic.Value(bool),

    fn run(data: ?*anyopaque) void {
        const self: *Killer = @ptrCast(@alignCast(data.?));
        Ordered.run(&self.ordered);
        self.killed.store(true, .release);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *Killer = @ptrCast(@alignCast(data.?));
        Ordered.drop(&self.ordered);
    }

    fn posted(self: *Killer) runtime.CrossThreadTask {
        return .{ .run = &run, .drop = &drop, .data = self, .source = .internal };
    }
};

test "a posted batch drops its rest once a task in it kills the agent: none of it runs after the kill" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var killed: std.atomic.Value(bool) = .init(false);
    loop.agent_killed = &killed;
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var a: Killer = .{ .ordered = .{ .log = &log, .name = 'a' }, .killed = &killed };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    var c: Ordered = .{ .log = &log, .name = 'c' };
    _ = loop.taskSink().post(a.posted());
    _ = loop.taskSink().post(b.posted());
    _ = loop.taskSink().post(c.posted());
    try testing.expect(loop.runPostedWith(TestDocument.classify, noCheckpoint));
    try testing.expectEqualStrings("a", log.items);
    // Taken from the sink, the rest are dropped there, each freeing what it
    // carries.
    try testing.expect(b.dropped and c.dropped);
    try testing.expect(!a.ordered.dropped);
}

test "a loop that leaves with its process drops what other threads posted, taken or not, once, and none of the page's own tasks" {
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var taken: Ordered = .{ .log = &log, .name = 't' };
    var urgent: Ordered = .{ .log = &log, .name = 'u' };
    var posted: Ordered = .{ .log = &log, .name = 'p' };
    var own: Ordered = .{ .log = &log, .name = 'o' };
    {
        var loop = try testLoop();
        defer endTestLoop(&loop);
        _ = loop.taskSink().post(taken.posted());
        _ = loop.taskSink().postUrgent(urgent.posted());
        loop.takePosted();
        loop.takeUrgent();
        _ = loop.taskSink().post(posted.posted());
        loop.eventLoop().queueTask(own.task(null));
        loop.leave();
        try testing.expect(taken.dropped and urgent.dropped and posted.dropped);
        try testing.expect(!own.dropped);
        var late: Ordered = .{ .log = &log, .name = 'l' };
        try testing.expect(!loop.taskSink().post(late.posted()) and late.dropped);
        // What the loop's end behind it would drop again.
        taken.dropped = false;
        urgent.dropped = false;
        posted.dropped = false;
    }
    try testing.expect(own.dropped);
    try testing.expect(!taken.dropped and !urgent.dropped and !posted.dropped);
    try testing.expectEqualStrings("", log.items);
}

/// A loop's posted tasks when it is left while it runs one: whoever ends the program does this from another
/// thread, while the loop's own stands in a script.
const LeftInTask = struct {
    ordered: Ordered,
    loop: *EventLoop,
    killed: *std.atomic.Value(bool),
    behind: *Ordered,
    /// Whether `behind` was dropped by who left the loop: the task that stands may never end.
    told: bool = false,

    fn run(data: ?*anyopaque) void {
        const self: *LeftInTask = @ptrCast(@alignCast(data.?));
        Ordered.run(&self.ordered);
        self.killed.store(true, .release);
        self.loop.leave();
        self.told = self.behind.dropped;
        self.behind.dropped = false;
    }

    fn drop(data: ?*anyopaque) void {
        const self: *LeftInTask = @ptrCast(@alignCast(data.?));
        Ordered.drop(&self.ordered);
    }

    /// What was taken before it was left has run and is not dropped; what comes behind is dropped, once.
    fn check(way: enum { drain, batch }) !void {
        var log: std.ArrayListUnmanaged(u8) = .empty;
        defer log.deinit(testing.allocator);
        var loop = try testLoop();
        defer endTestLoop(&loop);
        var killed: std.atomic.Value(bool) = .init(false);
        loop.agent_killed = &killed;
        var input: Ordered = .{ .log = &log, .name = 'i' };
        var before: Ordered = .{ .log = &log, .name = 'b' };
        var behind: Ordered = .{ .log = &log, .name = 'h' };
        var left: LeftInTask = .{ .ordered = .{ .log = &log, .name = 'l' }, .loop = &loop, .killed = &killed, .behind = &behind };
        _ = loop.taskSink().post(.{ .run = &Ordered.run, .drop = &Ordered.drop, .data = &input, .source = .user_input });
        _ = loop.taskSink().post(before.posted());
        _ = loop.taskSink().post(.{ .run = &run, .drop = &drop, .data = &left, .source = .internal });
        _ = loop.taskSink().post(behind.posted());
        switch (way) {
            .drain => {
                loop.takePosted();
                try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
            },
            .batch => try testing.expect(loop.runPostedWith(TestDocument.classify, noCheckpoint)),
        }
        try testing.expectEqualStrings("ibl", log.items);
        try testing.expect(!input.dropped and !before.dropped and !left.ordered.dropped);
        try testing.expect(left.told and !behind.dropped);
    }
};

test "a loop that is left while a task of its drain runs drops what the drain has not come to, and not what it ran" {
    try LeftInTask.check(.drain);
}

test "a loop that is left while it runs what other threads posted drops what it has not come to, and not what it ran" {
    try LeftInTask.check(.batch);
}

/// The task that a loop's thread stands in comes to its end just while another thread leaves the loop.
const ReturnsMeanwhile = struct {
    loop: *EventLoop,
    stands: std.Io.Event = .unset,
    may_go: std.Io.Event = .unset,
    /// The loop's thread has asked whose the loop is, or it has gone on without that and is through.
    is_back: std.Io.Event = .unset,
    is_left: std.Io.Event = .unset,
    /// What the task queues on its way out.
    late: Behind = .{},
    behind: [3]Behind = @splat(.{}),

    const Behind = struct {
        of: ?*ReturnsMeanwhile = null,
        drops: u32 = 0,
        dropped_by: std.Thread.Id = 0,

        fn run(_: ?*anyopaque) void {}

        fn drop(data: ?*anyopaque) void {
            const self: *Behind = @ptrCast(@alignCast(data.?));
            self.drops += 1;
            self.dropped_by = std.Thread.getCurrentId();
            const of = self.of orelse return;
            // The first one: `leave` is in the middle of its work.
            of.may_go.set(testing.io);
            of.is_back.waitUncancelable(testing.io);
        }
    };

    fn stand(data: ?*anyopaque) void {
        const self: *ReturnsMeanwhile = @ptrCast(@alignCast(data.?));
        self.stands.set(testing.io);
        self.may_go.waitUncancelable(testing.io);
        self.loop.eventLoop().queueTask(.{ .callback = &Behind.run, .context = &self.late, .drop = &Behind.drop, .source = .internal });
    }

    fn ask(context: *anyopaque) void {
        const self: *ReturnsMeanwhile = @ptrCast(@alignCast(context));
        self.is_back.set(testing.io);
        self.is_left.waitUncancelable(testing.io);
    }

    fn leave(self: *ReturnsMeanwhile, killed: *std.atomic.Value(bool), by: *std.Thread.Id) void {
        by.* = std.Thread.getCurrentId();
        self.stands.waitUncancelable(testing.io);
        killed.store(true, .release);
        self.loop.leave();
        self.is_left.set(testing.io);
    }

    fn check(way: enum { drain, batch }) !void {
        var loop = try testLoop();
        defer endTestLoop(&loop);
        var killed: std.atomic.Value(bool) = .init(false);
        loop.agent_killed = &killed;
        var self: ReturnsMeanwhile = .{ .loop = &loop };
        self.behind[0].of = &self;
        loop.owner = .{ .context = &self, .ask = ask };
        _ = loop.taskSink().post(.{ .run = &stand, .drop = &Behind.drop, .data = &self, .source = .internal });
        for (&self.behind) |*one| _ = loop.taskSink().post(.{ .run = &Behind.run, .drop = &Behind.drop, .data = one, .source = .internal });
        var other: std.Thread.Id = 0;
        const thread: std.Thread = try .spawn(.{}, leave, .{ &self, &killed, &other });
        switch (way) {
            .drain => {
                loop.takePosted();
                try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
            },
            .batch => try testing.expect(loop.runPostedWith(TestDocument.classify, noCheckpoint)),
        }
        self.is_back.set(testing.io);
        thread.join();
        // Each once, and by who has the loop.
        for (&self.behind, 0..) |*one, i| {
            errdefer std.debug.print("the task {d} behind: dropped {d} times\n", .{ i, one.drops });
            try testing.expectEqual(1, one.drops);
            try testing.expectEqual(other, one.dropped_by);
        }
        // Nothing is queued behind the kill.
        try testing.expectEqual(1, self.late.drops);
    }
};

test "a task that ends while another thread leaves the loop of a drain leaves the queues to that thread" {
    try ReturnsMeanwhile.check(.drain);
}

test "a task that ends while another thread leaves the loop of a batch leaves the queues to that thread" {
    try ReturnsMeanwhile.check(.batch);
}

test "the steps between tasks stop once one of them kills the agent: the urgent posts behind it stay for the loop's end to drop" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var killed: std.atomic.Value(bool) = .init(false);
    loop.agent_killed = &killed;
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var a: Killer = .{ .ordered = .{ .log = &log, .name = 'a' }, .killed = &killed };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    _ = loop.taskSink().postUrgent(a.posted());
    _ = loop.taskSink().postUrgent(b.posted());
    try testing.expect(loop.runBetweenTasks(noCheckpoint));
    try testing.expectEqualStrings("a", log.items);
    try testing.expect(!b.dropped);
    try testing.expectEqual(@as(usize, 1), loop.between_tasks.items.len);
    // A killed loop runs none of them again.
    try testing.expect(!loop.runBetweenTasks(noCheckpoint));
    try testing.expectEqualStrings("a", log.items);
}

test "a timer callback that kills the agent ends the poll: no urgent post runs at its boundary, and no other due timer fires" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var killed: std.atomic.Value(bool) = .init(false);
    loop.agent_killed = &killed;
    const timers = try TimerManager.init(testing.allocator);
    defer timers.deinit();
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    // The first due timer's callback posts urgent work, then its script
    // reaches the memory limit.
    var urgent: Ordered = .{ .log = &log, .name = 'U' };
    var a: Killer = .{ .ordered = .{ .log = &log, .name = 'a', .posts_urgent = &urgent, .loop = &loop }, .killed = &killed };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    _ = timers.setTimeout(0, &Killer.run, &a);
    _ = timers.setTimeout(0, &Ordered.run, &b);
    const Hook = struct {
        fn run(context: *anyopaque) void {
            const self: *EventLoop = @ptrCast(@alignCast(context));
            self.afterTimerTask(noCheckpoint);
        }
    };
    try testing.expect(timers.pollEach(.{ .context = &loop, .run = Hook.run, .stop = EventLoop.killedAfterTimer }));
    try testing.expectEqualStrings("a", log.items);
    // The urgent post stays in the sink, for the loop's end to drop; b stays
    // armed, for the timers' end.
    try testing.expect(loop.taskSink().hasUrgent());
    try testing.expectEqual(@as(usize, 1), timers.getActiveTimerCount());
}

test "an in-parallel step or an urgent post with no task queued runs at the drain, and is work waiting until then" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var step: Ordered = .{ .log = &log, .name = 'P', .in_parallel = true };
    var urgent: Ordered = .{ .log = &log, .name = 'U' };
    loop.eventLoop().queueTask(step.task(null));
    try testing.expect(loop.runnableQueued());
    try testing.expect(loop.hasPendingWork());
    try testing.expect(loop.taskSink().postUrgent(urgent.posted()));
    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    // The urgent post joined the steps when it was taken: after the step
    // queued before.
    try testing.expectEqualStrings("PU", log.items);
    try testing.expect(!loop.runnableQueued());
    try testing.expect(!loop.hasPendingWork());
}

test "the loop's end drops the in-parallel steps it still holds" {
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var step: Ordered = .{ .log = &log, .name = 'P', .in_parallel = true };
    var urgent: Ordered = .{ .log = &log, .name = 'U' };
    {
        var loop = try testLoop();
        defer endTestLoop(&loop);
        loop.eventLoop().queueTask(step.task(null));
        try testing.expect(loop.taskSink().postUrgent(urgent.posted()));
    }
    try testing.expect(step.dropped);
    try testing.expect(urgent.dropped);
    try testing.expectEqualStrings("", log.items);
}

// ----------------------------------------------------------------------------
// Suspended documents (the back/forward cache): a cached document's tasks
// wait in a group of their own, not in the queue every drain walks.
// ----------------------------------------------------------------------------

/// Queue `tasks` in order.
fn queueAll(loop: *EventLoop, tasks: []const Task) void {
    for (tasks) |task| loop.eventLoop().queueTask(task);
}

test "a suspended document's tasks move to its group in order, consecutive ones included, and active ones run" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var cached: TestDocument = .{ .activity = .inactive };
    var a1: Ordered = .{ .log = &log, .name = '1' };
    var x: Ordered = .{ .log = &log, .name = 'x' };
    var a2: Ordered = .{ .log = &log, .name = '2' };
    var a3: Ordered = .{ .log = &log, .name = '3' };
    var a4: Ordered = .{ .log = &log, .name = '4' };
    var y: Ordered = .{ .log = &log, .name = 'y' };
    var a5: Ordered = .{ .log = &log, .name = '5' };
    queueAll(&loop, &.{ a1.task(&cached), x.task(null), a2.task(&cached), a3.task(&cached), a4.task(&cached), y.task(null), a5.task(&cached) });
    try loop.suspendDocument(&cached, 0, null, 0);

    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    try testing.expectEqualStrings("xy", log.items);
    // Out of the queue every drain walks: nothing waits there.
    try testing.expectEqual(@as(usize, 0), loop.tasks.items.len);
    try testing.expectEqual(@as(usize, 0), loop.waiting);
    // All five in the group, in the order they were queued, none dropped.
    try testing.expectEqual(@as(usize, 1), loop.suspended.items.len);
    const group = loop.suspended.items[0].tasks.items;
    try testing.expectEqual(@as(usize, 5), group.len);
    for (group, [_]*Ordered{ &a1, &a2, &a3, &a4, &a5 }) |task, expected| {
        try testing.expectEqual(@as(?*anyopaque, expected), task.context);
    }
    for ([_]*Ordered{ &a1, &a2, &a3, &a4, &a5 }) |task| try testing.expect(!task.dropped);
    // A suspended group is not work: the loop may wait and idle.
    try testing.expect(!loop.runnableQueued());
    try testing.expect(!loop.hasPendingWork());
}

test "a task naming the suspended document's window joins its group" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var cached: TestDocument = .{ .activity = .inactive };
    var window: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var w: Ordered = .{ .log = &log, .name = 'w' };
    queueAll(&loop, &.{ a.task(&cached), w.task(&window) });
    try loop.suspendDocument(&cached, 0, &window, 0);
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqual(@as(usize, 0), loop.tasks.items.len);
    try testing.expectEqual(@as(usize, 1), loop.suspended.items.len);
    try testing.expectEqual(@as(usize, 2), loop.suspended.items[0].tasks.items.len);
}

test "an inactive task of another document, or of another generation, stays in place" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var cached: TestDocument = .{ .activity = .inactive };
    var other: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    var stale = a.task(&cached);
    stale.document_generation = 7;
    queueAll(&loop, &.{ stale, b.task(&other) });
    try loop.suspendDocument(&cached, 0, null, 0);
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    // Both are the transient kind: left in place, as phase A leaves them.
    try testing.expectEqual(@as(usize, 2), loop.tasks.items.len);
    try testing.expectEqual(@as(usize, 2), loop.waiting);
    try testing.expectEqual(@as(usize, 1), loop.suspended.items.len);
    try testing.expectEqual(@as(usize, 0), loop.suspended.items[0].tasks.items.len);
}

test "a resumed group's tasks run first at the next drain, ahead of the tasks queued since" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var cached: TestDocument = .{ .activity = .inactive };
    var a1: Ordered = .{ .log = &log, .name = '1' };
    var a2: Ordered = .{ .log = &log, .name = '2' };
    var a3: Ordered = .{ .log = &log, .name = '3' };
    var z: Ordered = .{ .log = &log, .name = 'z' };
    queueAll(&loop, &.{ a1.task(&cached), a2.task(&cached) });
    try loop.suspendDocument(&cached, 0, null, 0);
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    // Queued while its document is cached: behind the older ones, in its group.
    queueAll(&loop, &.{a3.task(&cached)});
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqual(@as(usize, 1), loop.suspended.items.len);
    try testing.expectEqual(@as(usize, 3), loop.suspended.items[0].tasks.items.len);
    // Another document's task, queued while it was cached.
    queueAll(&loop, &.{z.task(null)});

    cached.activity = .fully_active;
    loop.resumeDocument(&cached, 0);
    try testing.expect(loop.runnableQueued());
    try testing.expect(loop.hasPendingWork());
    try testing.expect(loop.drainTasks(TestDocument.classify, noCheckpoint));
    try testing.expectEqualStrings("123z", log.items);
    try testing.expectEqual(@as(usize, 0), loop.suspended.items.len);
    try testing.expectEqual(@as(usize, 0), loop.tasks.items.len);
}

test "a document resumed by a task of the drain waits for the next drain" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var cached: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    queueAll(&loop, &.{a.task(&cached)});
    try loop.suspendDocument(&cached, 0, null, 0);
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);

    // A traversal task restores it, mid-drain, between two other tasks.
    const Restore = struct {
        loop: *EventLoop,
        document: *TestDocument,
        log: *std.ArrayListUnmanaged(u8),
        fn run(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            self.document.activity = .fully_active;
            self.loop.resumeDocument(self.document, 0);
            self.log.append(testing.allocator, 'r') catch {};
        }
    };
    var restore: Restore = .{ .loop = &loop, .document = &cached, .log = &log };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    queueAll(&loop, &.{ .{ .callback = &Restore.run, .context = &restore, .source = .internal }, b.task(null) });
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqualStrings("rb", log.items);
    // Still in its group until the next drain begins: work, though.
    try testing.expectEqual(@as(usize, 1), loop.suspended.items.len);
    try testing.expect(loop.runnableQueued());
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqualStrings("rba", log.items);
    try testing.expectEqual(@as(usize, 0), loop.suspended.items.len);
}

test "suspending a document again before its group was put back keeps the group" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var cached: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    queueAll(&loop, &.{a.task(&cached)});
    try loop.suspendDocument(&cached, 0, null, 0);
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    loop.resumeDocument(&cached, 0);
    try loop.suspendDocument(&cached, 0, null, 0);
    try testing.expect(!loop.runnableQueued());
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqualStrings("", log.items);
    try testing.expectEqual(@as(usize, 1), loop.suspended.items.len);
    try testing.expectEqual(@as(usize, 1), loop.suspended.items[0].tasks.items.len);
}

test "discarding a suspended document drops its tasks without running them" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var cached: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    queueAll(&loop, &.{ a.task(&cached), b.task(&cached) });
    try loop.suspendDocument(&cached, 0, null, 0);
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    loop.discardDocument(&cached, 0);
    try testing.expect(a.dropped and b.dropped);
    try testing.expectEqualStrings("", log.items);
    try testing.expectEqual(@as(usize, 0), loop.suspended.items.len);
    // Discarding one with no group is nothing.
    loop.discardDocument(&cached, 0);
}

test "the loop's end drops a suspended group's tasks" {
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var cached: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    {
        var loop = try testLoop();
        defer endTestLoop(&loop);
        queueAll(&loop, &.{a.task(&cached)});
        try loop.suspendDocument(&cached, 0, null, 0);
        _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
        try testing.expect(!a.dropped);
    }
    try testing.expect(a.dropped);
    try testing.expectEqualStrings("", log.items);
}

test "an idle period starts while only waiting tasks are queued" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var document: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    loop.eventLoop().queueTask(a.task(&document));
    var w: TestWindow = .{};
    loop.requestIdlePeriod(&w.realm, &TestWindow.start);
    // Queued, not yet drained: maybe runnable, so not idle.
    try testing.expect(!loop.startIdlePeriod(1_000 * std.time.ns_per_ms));
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    // "has no runnable task": idle.
    try testing.expect(loop.startIdlePeriod(1_000 * std.time.ns_per_ms));
    try testing.expectEqual(@as(usize, 1), w.starts);
}

/// Posts one task to `sink` from a thread of its own.
const Poster = struct {
    sink: *runtime.TaskSink,
    tally: *Tally,

    fn run(self: *Poster) void {
        defer self.sink.release();
        _ = self.sink.post(.{ .run = &Tally.run, .drop = &Tally.drop, .data = self.tally, .source = .internal });
    }
};

test "a task another thread posted joins the task queue at the next turn" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var tally: Tally = .{};
    var poster: Poster = .{ .sink = loop.taskSink().retain(), .tally = &tally };
    const thread = try std.Thread.spawn(.{}, Poster.run, .{&poster});
    thread.join();

    // Posted and not taken: work is waiting.
    try testing.expect(loop.hasPendingWork());
    loop.takePosted();
    try testing.expectEqual(@as(usize, 1), loop.tasks.items.len);
    const task = loop.tasks.orderedRemove(0);
    task.callback(task.context);
    try testing.expectEqual(@as(u32, 1), tally.ran);
    try testing.expect(!loop.hasPendingWork());
}

/// A posted task naming `document` as its global (runtime.CrossThreadTask
/// .global), from the drain tests' documents.
fn postNaming(loop: *EventLoop, ordered: *Ordered, document: ?*TestDocument) !void {
    try testing.expect(loop.taskSink().post(.{ .run = &Ordered.run, .drop = &Ordered.drop, .data = ordered, .source = .internal, .global = document, .global_generation = 0 }));
}

test "a posted global task names its Window as the task's document when it is taken" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var document: TestDocument = .{ .activity = .inactive };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    try postNaming(&loop, &a, &document);
    try postNaming(&loop, &b, null);
    loop.takePosted();
    try testing.expectEqual(@as(usize, 2), loop.tasks.items.len);
    try testing.expectEqual(@as(?*anyopaque, &document), loop.tasks.items[0].document);
    try testing.expectEqual(@as(?*anyopaque, null), loop.tasks.items[1].document);
    // The drain classifies it as any task: kept while inactive, the
    // global-less one runs.
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqualStrings("b", log.items);
    document.activity = .fully_active;
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqualStrings("ba", log.items);
}

test "runPosted runs a fully active posted task in its place, keeps an inactive one queued and drops a gone one" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var active: TestDocument = .{};
    var cached: TestDocument = .{ .activity = .inactive };
    var gone: TestDocument = .{ .activity = .gone };
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    var c: Ordered = .{ .log = &log, .name = 'c' };
    var d: Ordered = .{ .log = &log, .name = 'd' };
    try postNaming(&loop, &a, &active);
    try postNaming(&loop, &b, &cached);
    try postNaming(&loop, &c, &gone);
    try postNaming(&loop, &d, null);
    try testing.expect(loop.runPostedWith(TestDocument.classify, noCheckpoint));
    // In posting order, the inactive one left out and the gone one dropped.
    try testing.expectEqualStrings("ad", log.items);
    try testing.expect(c.dropped);
    try testing.expect(!b.dropped);
    // The inactive one waits in the task queue, naming its document.
    try testing.expectEqual(@as(usize, 1), loop.tasks.items.len);
    try testing.expectEqual(@as(?*anyopaque, &cached), loop.tasks.items[0].document);
    cached.activity = .fully_active;
    _ = loop.drainTasks(TestDocument.classify, noCheckpoint);
    try testing.expectEqualStrings("adb", log.items);
}

test "a loop that owns a running worker is not idle, and its end drops what was posted" {
    var tally: Tally = .{};
    {
        var loop = try testLoop();
        defer endTestLoop(&loop);
        const sink = loop.taskSink();
        sink.addSource();
        try testing.expect(loop.hasPendingWork());
        sink.removeSource();
        try testing.expect(!loop.hasPendingWork());
        // Posted in the loop's last turn: never taken.
        try testing.expect(sink.post(.{ .run = &Tally.run, .drop = &Tally.drop, .data = &tally, .source = .internal }));
    }
    try testing.expectEqual(@as(u32, 1), tally.dropped);
    try testing.expectEqual(@as(u32, 0), tally.ran);
}

/// A host microtask still queued when its loop ends.
const LateMicrotask = struct {
    ran: bool = false,
    dropped: u32 = 0,
    failed: bool = false,
    leaked: bool = false,

    fn markRan(data: ?*anyopaque) void {
        const self: *LateMicrotask = @ptrCast(@alignCast(data.?));
        self.ran = true;
    }

    fn markDropped(data: ?*anyopaque) void {
        const self: *LateMicrotask = @ptrCast(@alignCast(data.?));
        self.dropped += 1;
    }

    /// On a thread of its own: its agent is that thread's host agent, and
    /// its end takes down only that thread's engine state.
    fn body(self: *LateMicrotask) void {
        var counted: @import("root").poisoning.DebugAllocator(.{}) = .init;
        {
            // The agent's allocator is the test's own leak-checking one: the
            // agent's end frees what it made, too.
            const agent = engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &.{}, .allocator = counted.allocator() }) catch {
                self.failed = true;
                return;
            };
            var loop = EventLoop.init(agent, counted.allocator()) catch {
                engine.destroyAgent(agent);
                self.failed = true;
                return;
            };
            loop.eventLoop().queueMicrotask(.{ .callback = markRan, .context = self, .drop = markDropped });
            // The loop ends before its agent (Browser.deinit's order); the
            // agent's end runs its microtask queue.
            loop.deinit();
            engine.destroyAgent(agent);
        }
        self.leaked = counted.deinit() == .leak;
    }
};

test "a microtask still queued at the loop's end is told once that it will not run, and is freed when the agent runs it" {
    try @import("process.zig").Process.ensureStarted(.{});
    var probe: LateMicrotask = .{};
    const thread = try std.Thread.spawn(.{}, LateMicrotask.body, .{&probe});
    thread.join();
    try testing.expect(!probe.failed);
    try testing.expect(!probe.ran);
    try testing.expectEqual(@as(u32, 1), probe.dropped);
    try testing.expect(!probe.leaked);
}

/// A tree of `nodes` nodes a deferred teardown frees a budget at a time.
const QueuedTree = struct {
    nodes: usize,
    freed: usize = 0,
    /// Another thread's word to the loop, which comes once so many are freed.
    word: ?struct { at: usize, to: *runtime.TaskSink } = null,

    fn run(item: *runtime.gc.DeferredTeardown.Item, budget: usize) runtime.gc.DeferredTeardown.Progress {
        const self: *QueuedTree = @ptrCast(@alignCast(item.data.?));
        const n = @min(budget, self.nodes - self.freed);
        self.freed += n;
        if (self.word) |word| if (self.freed >= word.at) {
            self.word = null;
            word.to.notify();
        };
        return .{ .freed = n, .done = self.freed == self.nodes };
    }

    const steps: runtime.gc.DeferredTeardown.Steps = .{ .run = run };
    /// Of a page that was left.
    const left_steps: runtime.gc.DeferredTeardown.Steps = .{ .run = run, .at_return = false, .left = true };

    fn queue(self: *QueuedTree, q: *runtime.gc.DeferredTeardown, instance: *runtime.Instance) !void {
        return self.queueWith(q, instance, &steps);
    }

    fn queueWith(self: *QueuedTree, q: *runtime.gc.DeferredTeardown, instance: *runtime.Instance, its: *const runtime.gc.DeferredTeardown.Steps) !void {
        try testing.expect(q.push(.{ .instance = instance, .generation = 1, .owner = null, .steps = its, .data = self, .weight = self.nodes }));
    }
};

test "bst598: a page that was left goes while nobody waits for the loop, and anybody's word ends the turn" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var q = runtime.gc.DeferredTeardown.init(testing.allocator);
    defer q.deinit();
    loop.deferred_teardown = &q;
    var instance: runtime.Instance = undefined;
    const DeferredTeardown = runtime.gc.DeferredTeardown;
    var page: QueuedTree = .{ .nodes = 100 * DeferredTeardown.slice_budget };
    try page.queueWith(&q, &instance, &QueuedTree.left_steps);
    // The loop goes on turning for it.
    try testing.expect(loop.hasPendingWork());

    // A task waits: what is due and no more, and the slice of what the pages dropped themselves as ever.
    try loop.tasks.append(testing.allocator, .{ .callback = &noop, .context = null, .source = .internal });
    var own: QueuedTree = .{ .nodes = 2 * DeferredTeardown.slice_budget };
    try own.queue(&q, &instance);
    try testing.expect(loop.runDeferredTeardown(loop.sink.wakeWord()));
    try testing.expectEqual(DeferredTeardown.left_least, page.freed);
    try testing.expectEqual(DeferredTeardown.slice_budget, own.freed);
    _ = loop.tasks.orderedRemove(0);

    // Nobody waits, until another thread wakes the loop while a slice is under way: the turn ends with that slice.
    const at = page.nodes / 2;
    page.word = .{ .at = at, .to = loop.sink };
    while (page.word != null) {
        const before = page.freed;
        try testing.expect(loop.runDeferredTeardown(loop.sink.wakeWord()));
        try testing.expect(page.freed > before);
    }
    try testing.expect(page.freed < at + DeferredTeardown.left_slice);
    // One that came before the turn looked at anything is what the turn has answered. One since is not.
    const seen = loop.sink.wakeWord();
    loop.sink.notify();
    const before = page.freed;
    try testing.expect(loop.runDeferredTeardown(seen));
    try testing.expectEqual(before + DeferredTeardown.left_least, page.freed);

    var turns: usize = 0;
    while (loop.deferredPending()) : (turns += 1) {
        try testing.expect(turns < 1000);
        try testing.expect(loop.runDeferredTeardown(loop.sink.wakeWord()));
    }
    try testing.expectEqual(page.nodes, page.freed);
    try testing.expect(!loop.hasPendingWork());
}

test "the deferred teardown runs between tasks: slices while nothing waits, one when a task does, down to the mark regardless" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var q = runtime.gc.DeferredTeardown.init(testing.allocator);
    defer q.deinit();
    loop.deferred_teardown = &q;
    var instance: runtime.Instance = undefined;

    // Nothing queued: nothing to do, and no reason to keep turning.
    try testing.expect(!loop.runDeferredTeardown(loop.sink.wakeWord()));
    try testing.expect(!loop.hasPendingWork());

    // A task waiting, and more queued than a turn leaves: down to the
    // turn's mark first, whatever waits.
    const DeferredTeardown = runtime.gc.DeferredTeardown;
    var big: QueuedTree = .{ .nodes = DeferredTeardown.loop_low_water + 10 * DeferredTeardown.slice_budget };
    try big.queue(&q, &instance);
    try testing.expect(loop.hasPendingWork());
    try loop.tasks.append(testing.allocator, .{ .callback = &noop, .context = null, .source = .internal });
    try testing.expect(loop.runDeferredTeardown(loop.sink.wakeWord()));
    try testing.expect(q.pendingNodes() <= DeferredTeardown.loop_low_water);
    try testing.expect(q.pendingNodes() > DeferredTeardown.loop_low_water - DeferredTeardown.slice_budget);

    // At the mark, with a task waiting: one slice, then the task's turn.
    const at_mark = big.freed;
    try testing.expect(loop.runDeferredTeardown(loop.sink.wakeWord()));
    try testing.expectEqual(at_mark + DeferredTeardown.slice_budget, big.freed);
    _ = loop.tasks.orderedRemove(0);

    // Nothing waiting: slices until the queue is empty or the turn's share
    // is spent; every turn makes progress until it is empty.
    var turns: usize = 0;
    while (loop.deferredPending()) : (turns += 1) {
        const before = big.freed;
        try testing.expect(loop.runDeferredTeardown(loop.sink.wakeWord()));
        try testing.expect(big.freed > before);
        try testing.expect(turns < 1000);
    }
    try testing.expectEqual(big.nodes, big.freed);
    try testing.expect(!loop.hasPendingWork());
}

test "CPU throttling clamps <= 1.0 and NaN, accumulates sub-ms debt without sleeping, and clears debt on disable" {
    var loop = try testLoop();
    defer endTestLoop(&loop);

    try testing.expectEqual(@as(f64, 1.0), loop.cpuThrottlingRate());
    try testing.expectEqual(@as(i64, 0), loop.cpu_throttle_debt_ns);

    // Rate <= 1 or NaN stays 1.0 and does not accumulate debt.
    loop.setCpuThrottlingRate(0.5);
    try testing.expectEqual(@as(f64, 1.0), loop.cpuThrottlingRate());
    loop.setCpuThrottlingRate(std.math.nan(f64));
    try testing.expectEqual(@as(f64, 1.0), loop.cpuThrottlingRate());
    loop.throttleAfterWork(5 * std.time.ns_per_ms);
    try testing.expectEqual(@as(i64, 0), loop.cpu_throttle_debt_ns);

    // Sub-threshold work accumulates debt without sleeping yet.
    loop.setCpuThrottlingRate(4.0);
    loop.throttleAfterWork(100 * std.time.ns_per_us); // +300 us debt
    try testing.expectEqual(@as(i64, 300 * std.time.ns_per_us), loop.cpu_throttle_debt_ns);

    // Disabling resets rate to 1.0 and clears residual debt.
    loop.setCpuThrottlingRate(1.0);
    try testing.expectEqual(@as(f64, 1.0), loop.cpuThrottlingRate());
    try testing.expectEqual(@as(i64, 0), loop.cpu_throttle_debt_ns);
}

/// A task of a page's own scheduler that records when it ran.
const Scheduled = struct {
    entry: runtime.ScheduledTask = .{ .run = ran, .drop = dropped },
    log: *std.ArrayListUnmanaged(u8),
    name: u8,
    loop: *EventLoop,
    /// What it schedules, and what it queues, when it runs.
    then: ?*Scheduled = null,
    then_priority: runtime.ScheduledPriority = .user_blocking,
    queues: ?*Ordered = null,
    posts: ?*Ordered = null,

    fn ran(entry: *runtime.ScheduledTask) void {
        const self: *Scheduled = @fieldParentPtr("entry", entry);
        self.log.append(testing.allocator, self.name) catch {};
        if (self.then) |next| next.schedule(self.then_priority) catch {};
        if (self.queues) |next| self.loop.eventLoop().queueTask(next.task(null));
        if (self.posts) |next| _ = self.loop.taskSink().post(next.posted());
    }

    fn dropped(entry: *runtime.ScheduledTask) void {
        const self: *Scheduled = @fieldParentPtr("entry", entry);
        self.log.append(testing.allocator, '-') catch {};
        self.log.append(testing.allocator, self.name) catch {};
    }

    fn schedule(self: *Scheduled, priority: runtime.ScheduledPriority) error{OutOfMemory}!void {
        return self.loop.eventLoop().scheduledTasks().?.queue(&self.entry, priority);
    }
};

test "a page's scheduler: what it raised goes first, a user-visible task in its place, a background one with nothing else left" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    var c: Ordered = .{ .log = &log, .name = 'c' };
    var d: Ordered = .{ .log = &log, .name = 'd' };
    var tasks: [8]Scheduled = undefined;
    for (&tasks, "1234567g") |*task, name| task.* = .{ .log = &log, .name = name, .loop = &loop };

    try tasks[0].schedule(.user_visible);
    queueAll(&loop, &.{a.task(null)});
    try tasks[1].schedule(.user_visible);
    try tasks[2].schedule(.user_blocking);
    try tasks[7].schedule(.background);
    queueAll(&loop, &.{b.task(null)});
    try tasks[3].schedule(.user_visible_continuation);
    try tasks[4].schedule(.user_blocking);
    try tasks[5].schedule(.user_blocking_continuation);
    queueAll(&loop, &.{c.task(null)});
    try tasks[6].schedule(.user_visible);
    try testing.expect(loop.runnableQueued());
    // A frame's task that goes to its moment, between a and b, moves nobody out of his place.
    loop.render_mark = 1;
    loop.render_mark_due_ns = 5;
    var frame: Ordered = .{ .log = &log, .name = 'F' };
    loop.last_frame_end_ns = loop.nowNs();
    loop.queueRenderingTask(.{ .callback = Ordered.run, .context = &frame, .source = .rendering }, 5);
    // Input that comes while a frame is on its way waits for the page's tasks, but not for those that the page raised.
    var input: Ordered = .{ .log = &log, .name = 'i' };
    queueAll(&loop, &.{.{ .callback = Ordered.run, .context = &input, .source = .user_input }});

    // And the frame first of the page's tasks, for what was raised may not hold it back either.
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("iF63541a2bc7", log.items);
    // One in the background: not in front of another task, nor of a turn that has one.
    log.clearRetainingCapacity();
    try testing.expect(loop.runnableQueued());
    queueAll(&loop, &.{d.task(null)});
    try testing.expect(!loop.runBehind(&TestDocument.classify, &noCheckpoint));
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expect(loop.runBehind(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("dg", log.items);
    try testing.expect(!loop.runnableQueued());
    try testing.expect(!loop.runBehind(&TestDocument.classify, &noCheckpoint));
}

test "a page's scheduler: a chain of raised tasks goes on in front of the others, until somebody has to be let by" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var b: Ordered = .{ .log = &log, .name = 'b' };
    var p: Ordered = .{ .log = &log, .name = 'p' };
    var chain: [6]Scheduled = undefined;
    for (&chain, "123456", 1..) |*task, name, next| task.* = .{ .log = &log, .name = name, .loop = &loop, .then = if (next < chain.len) &chain[next] else null };

    // To its end, though b is queued before the second one; a user-visible one that it schedules has its place behind that.
    chain[0].queues = &b;
    chain[4].then_priority = .user_visible;
    queueAll(&loop, &.{a.task(null)});
    try chain[0].schedule(.user_blocking);
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("12345a", log.items);
    try testing.expect(!loop.turn_over);
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("12345ab6", log.items);

    // As many as a turn runs of them: it is over then, and none of the page's others went in front of the rest.
    log.clearRetainingCapacity();
    chain[0].queues = null;
    chain[4].then_priority = .user_blocking;
    loop.turn_left = 3;
    queueAll(&loop, &.{a.task(null)});
    try chain[0].schedule(.user_blocking);
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("123", log.items);
    try testing.expect(loop.turn_over);
    loop.turn_over = false;
    loop.turn_left = EventLoop.turn_most;
    // What another thread posts ends the turn too: it may be input, which goes in front of them.
    chain[4].posts = &p;
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("12345", log.items);
    try testing.expect(loop.turn_over);
    loop.turn_over = false;
    loop.takePosted();
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("123456ap", log.items);

    // So it does behind the first of those that waited when the turn began: many at once are no other than a chain.
    log.clearRetainingCapacity();
    loop.turn_left = EventLoop.turn_most;
    for (&chain) |*task| {
        task.then = null;
        task.posts = null;
        try task.schedule(.user_blocking);
    }
    try testing.expect(loop.taskSink().post(p.posted()));
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("1", log.items);
    try testing.expect(loop.turn_over);
    loop.turn_over = false;
    loop.takePosted();
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("123456p", log.items);
}

test "a page's scheduler: raised tasks at the ends of a timer's task and of a posted one, which wait when the turn is over" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var first: Ordered = .{ .log = &log, .name = 'p' };
    var second: Ordered = .{ .log = &log, .name = 'q' };
    var tasks: [4]Scheduled = undefined;
    for (&tasks, "1234") |*task, name| task.* = .{ .log = &log, .name = name, .loop = &loop };
    tasks[0].then = &tasks[1];
    tasks[2].then = &tasks[3];

    try tasks[0].schedule(.user_blocking);
    loop.afterTimerTask(&noCheckpoint);
    try testing.expectEqualStrings("12", log.items);
    try testing.expect(!EventLoop.killedAfterTimer(&loop));

    // Posted tasks: what was raised goes in front of the next, and of the rest in the turn that comes.
    log.clearRetainingCapacity();
    loop.turn_left = 1;
    try testing.expect(loop.taskSink().post(first.posted()));
    try testing.expect(loop.taskSink().post(second.posted()));
    try tasks[2].schedule(.user_visible_continuation);
    try testing.expect(loop.runPostedWith(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("3", log.items);
    try testing.expect(loop.turn_over and EventLoop.killedAfterTimer(&loop));
    loop.turn_over = false;
    loop.turn_left = EventLoop.turn_most;
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("34pq", log.items);
}

test "a page's scheduler: a task waits with its document, and goes with it" {
    var loop = try testLoop();
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    var cached: TestDocument = .{ .activity = .inactive };
    var going: TestDocument = .{};
    var a: Ordered = .{ .log = &log, .name = 'a' };
    var tasks: [6]Scheduled = undefined;
    for (&tasks, "123456") |*task, name| task.* = .{ .log = &log, .name = name, .loop = &loop };
    for (tasks[0..3]) |*task| task.entry.document = &cached;
    for (tasks[3..6]) |*task| task.entry.document = &going;

    try tasks[0].schedule(.user_blocking);
    try tasks[1].schedule(.user_visible);
    try tasks[2].schedule(.background);
    queueAll(&loop, &.{a.task(null)});
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expect(!loop.runBehind(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("a", log.items);
    // They are no work that waits, and have the places that they had once the document is back.
    try testing.expect(!loop.runnableQueued());
    cached.activity = .fully_active;
    queueAll(&loop, &.{a.task(null)});
    try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
    try testing.expect(loop.runBehind(&TestDocument.classify, &noCheckpoint));
    try testing.expectEqualStrings("a12a3", log.items);

    // One whose document has gone is dropped where it comes up, those of one that is destroyed at once, and the rest with the loop.
    log.clearRetainingCapacity();
    try tasks[3].schedule(.user_blocking);
    going.activity = .gone;
    _ = loop.drainTasks(&TestDocument.classify, &noCheckpoint);
    try testing.expectEqualStrings("-4", log.items);
    try tasks[4].schedule(.background);
    loop.discardDocumentTasks(&going, 0);
    try testing.expectEqualStrings("-4-5", log.items);
    going.activity = .fully_active;
    try tasks[5].schedule(.background);
    endTestLoop(&loop);
    try testing.expectEqualStrings("-4-5-6", log.items);
}

test "a page's scheduler: what runs between tasks takes the last task in front with its document, and the drain is over" {
    var loop = try testLoop();
    defer endTestLoop(&loop);
    var log: std.ArrayListUnmanaged(u8) = .empty;
    defer log.deinit(testing.allocator);
    // A client closes the page: its document ends between two tasks.
    const Closing = struct {
        loop: *EventLoop,
        document: TestDocument = .{},

        fn run(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            self.loop.discardDocumentTasks(&self.document, 0);
        }
    };
    var closing: Closing = .{ .loop = &loop };
    for ([_]runtime.ScheduledPriority{ .user_blocking, .user_visible }, "12") |priority, name| {
        var waiting: Scheduled = .{ .log = &log, .name = name, .loop = &loop };
        waiting.entry.document = &closing.document;
        try waiting.schedule(priority);
        loop.eventLoop().queueTask(.{ .callback = &Closing.run, .context = &closing, .source = .internal, .in_parallel = true });
        try testing.expect(loop.drainTasks(&TestDocument.classify, &noCheckpoint));
        try testing.expect(!loop.runnableQueued());
    }
    try testing.expectEqualStrings("-1-2", log.items);
}
