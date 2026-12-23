# Testing: A generic hardware counter reads zero on the other kind of core

**Date**: 2026-12-22
**Lesson**: On a machine with more than one kind of core, `perf_event_open` with a generic hardware event (`PERF_TYPE_HARDWARE`, instructions) opens a counter of ONE kind. On the other kind's cores it counts nothing, returns success, and says nothing.

**Why**: each kind of core has a counter device of its own (`/sys/bus/event_source/devices/*/cpus` lists its CPUs). The kernel gives the generic event to one of them unless the config's upper 32 bits name a device's type (arm64 and x86 hybrids: `PERF_PMU_TYPE_SHIFT`).

**What Happened**: on an arm64 machine of ten big and ten little cores, `tests/infra/instruction_count_test.zig` failed now and then with a count of zero, or a count too small (GitHub #833). The test was right: the thread had run on the other kind. Every count taken there, `gc_bench`'s and `perf_bench`'s too, held only the time on one kind of core.

**Fix**: open the event once for each kind and add them up. Add the RUNNING times up as well: a thread is on one core at a time, so each counter rests while the thread is elsewhere, and scaling each by enabled over running time (the rule for a multiplexed counter) doubles a count that was whole. The test binds one spin to a CPU of each kind and then moves one spin between them (tools/perf_bench/perf_event_linux.zig).

**Takeaway**: **A count of zero, or one that depends on where the thread ran, is the counter's reach before it is the code's: list the kinds of core, and count on each.**
