# Testing: Six PMU events on one thread multiplex when the NMI watchdog holds a register - pin the gate's counters

**Date**: 2026-12-20
**Lesson**: A core with N hardware counter registers counts N events on a thread only when the kernel keeps none of them for itself. On AMD the NMI hard-lockup watchdog holds one, so a thread that carries as many events as the core has registers is multiplexed, and a brief thread may never run the last event at all. Pin the events a gate reads, record each reading's running-over-enabled share, and turn the watchdog off on the timing hosts.

**Why**: `perf_event_open(2)` schedules a task's flexible events onto the PMU in order. When there are fewer free registers than events, it rotates them on the tick and `read()` returns `time_running < time_enabled`; perf's scaled estimate (count x enabled / running) stands in for the true count. An event that never got a register reads 0. With `inherit`, every counter the launcher opens is copied into each thread, so the engine's main thread carries the inherited ones plus its own.

**What Happened**: Lane perfm692 (GitHub #692) raised a Linux launch's counters from three hardware events to six: the launch's instructions, cycles, branch misses and L1D misses (inherited), and the main thread's instructions and cycles. On linux-2 (AMD Ryzen AI MAX+ 395, Zen 5: six general-purpose counters) `kernel.nmi_watchdog` was 1. perf_event_linux's spawn test, whose outer shell's main thread only forks and waits, failed its `main_cycles > 0` check by name: the sixth event never got a register on so brief a thread. On the engine's long-lived main thread the same crowding would have multiplexed every event there, the instruction gate's included. A second run of the same test passed, so the failure was not one a single green run rules out.

**Fix**:
1. `attr.pinned = 1` on instructions and cycles (tools/perf_bench/perf_event_linux.zig `attrFor`). Pinned events are scheduled before flexible ones and never rotated, so the gate's figure and the speed tripwire's are exact whatever else the PMU carries. The misses take the registers left.
2. Each record carries `pmu_running_share`: the hardware counters' summed running time over their enabled time. A share of 1 says no event was multiplexed.
3. The timing hosts run `kernel.nmi_watchdog=0` (`tmp/perfm692-host-perf.sh`, `/etc/sysctl.d/60-crane-perf.conf`). This frees the sixth register, so the misses count exactly too. `perf stat` prints the same hint when it multiplexes.

**Takeaway**: **Count the registers the kernel leaves you, not the ones the core has: pin every event a gate reads, and keep the running-over-enabled share in the record, so a multiplexed figure says so instead of passing as a count.**
