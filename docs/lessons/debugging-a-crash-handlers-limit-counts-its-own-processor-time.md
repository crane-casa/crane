# Debugging: A crash handler's limit counts its own processor time, or a busy machine cuts the report

**Date**: 2026-12-30
**Lesson**: A limit of a crash handler in seconds of the wall clock ends reports on a machine whose processors are all busy. Let the alarm come several times within the limit, read the handler thread's processor time at each, and end only a thread that has used up its time or that several alarms in a row found standing still.

**Why**: Naming the frames of a trace is work: the debug information of the program and of the system's libraries is read and unpacked. A small program needed 0.1 s of a processor for it, four tenths of that for unpacking the C library's. A thread that has to share its processor waits for the rest of the time, and the wall clock counts that.

**What Happened**: Two tests of the crash handler failed now and then in whole runs on arm64 Linux: the report stopped at "Stack trace:" (GitHub #2155). The fixture's limit was one second. Beside 100 busy programs on 20 processors 7 of 20 reports were cut, each after less than 0.1 s of its own work. With the limit in processor time 80 of 80 were whole, the slowest 2.2 s after its start.

**Fix**:
1. One alarm at a time (setitimer without an interval), the next one set by the handler of the last. A thread that gets no processor gets no alarms either, so they cannot pile up.
2. The crashing thread's time, not the process's: the other threads of a browser go on. Linux has a clock for each thread (`pthread_getcpuclockid`, asked before the first alarm), macOS `thread_info`; both may be asked from a signal handler on another thread.
3. The alarm's handler takes some microseconds itself: less than a millisecond between two alarms is standing still.
4. SA_RESTART, and errno put back: the report goes on where the alarm met it.
5. The same for a wait on others: the lock on the crash log was waited for five seconds, and of eight crashes at once on a busy machine the last wrote into another's entry. The wait ends when the log has not grown for that long.
6. Test it with no load and no clock: the fixture raises the alarm itself, before the report has done anything.

**Takeaway**: **What a handler may use up is its own time on a processor. The time that goes by says how busy the machine is.**
