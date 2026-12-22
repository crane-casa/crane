# Workflow: On macOS a low-priority build is a slower build, also on an idle machine

**Date**: 2026-12-22
**Lesson**: Give a build `nice`, not a lower QoS class: `taskpolicy -c utility` caps its speed even when nothing else runs.

**Why**: On Linux `nice` only decides who goes first. On Apple silicon a QoS class also decides how fast the core runs and which kind of core a thread gets. A thread in the utility class stays slow while performance cores sit idle.

**What Happened**: Since October every pool build on macOS ran under `taskpolicy -c utility`, so that it would yield to WPT runs. A macOS release build went from 16 minutes to 35 to 55, and the macOS gate became the slowest part of every merge train. It was put down to load. The same compile, on the same loaded machine, one after the other: 27.1 s in the utility class and 19.9 s in the default one (M4 Pro), 34.7 s and 17.1 s (M5 Pro). With `nice -n 5` in the default class it took 19.2 s and 17.7 s.

**Fix**: `nice -n 5` for every build. The utility class only for a build that starts while a WPT run holds the machine.

**Takeaway**: **When a machine is slow and its cores are idle, run one compile at two priorities before you blame the load.**
