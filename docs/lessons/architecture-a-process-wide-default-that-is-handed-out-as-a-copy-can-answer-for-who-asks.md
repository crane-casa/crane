# Architecture: A process-wide default that is handed out as a copy can answer for who asks

**Date**: 2026-12-24
**Status** (2026-12-26, lane cmds1): a plain value is no wall either, where each instance keeps a copy of it that can be written: V8 has a setter for one isolate's locale ([lesson](architecture-a-value-that-each-instance-keeps-a-copy-of-is-set-at-the-copy.md)). What this lesson describes is for a value that every reader fetches anew. The file is v8_wrapper.cpp still; system_time_zone.zig is tab_region.zig now.
**Lesson**: ICU has one default time zone for the process, and V8 reads it for every isolate. It gives it out as `DEFAULT_ZONE->clone()`, so a default whose `clone()` looks at who is asking is one for each isolate, with neither library changed.

**Why**: A library's process-wide default looks like a wall: "set it, and every instance has it", which is how Blink uses this one, with a process for each client's pages. What matters is how the default leaves the library. Where it is a value - a locale's name, a flag - the wall is there. Where it is an object of a class that the embedder may extend, and it is copied or called for every reader, the object is the hook that the API does not offer. ICU's `TimeZone` is such a class, `adoptDefault` takes any of them, and V8 asks on the isolate's own thread with the isolate entered.

**What Happened**: Emulation.setTimezoneOverride (GitHub #718) needs a time zone for one tab of one Browser, in a process with many Browsers whose agents have many tabs. The first readings gave three ways, each bad: ICU's default for the whole process, which every other Browser would have had; a patch of V8, whose sources Crane never patches; a `Date` and an `Intl` of the page's own, which no browser has. `icu::TimeZone::createDefault()` is one line under a mutex, a clone.

**Fix**:
1. Read where the default leaves the library, not where it is set (ICU i18n/timezone.cpp `createDefault`; every caller in V8's archive by `nm`: four of them).
2. Give the library an object that answers for the current isolate's record, and otherwise for what the library had (v8_wrapper.cpp `SystemTimeZone`). It runs under the library's lock: it takes none of its own and does not ask for the default.
3. What the reader keeps is still by instance: V8's Date has a cache for each isolate, which one call empties. So one isolate has one answer at a time, and who shares an isolate - tabs - changes it as V8 enters each one's calls (`AddBeforeCallEnteredCallback`, there only while a tab has one).
4. Count that an instance which asked for nothing is never asked (tests/v8/cmds1_system_time_zone_test.zig).

**Takeaway**: **Before a process-wide default is called a limit, read the line that hands it out: a copy or a virtual call for each reader is a hook, and the reader's own thread and instance say who asks.**
