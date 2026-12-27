# Workflow: A step's log names what ran: ask the configured graph what it made

**Date**: 2026-12-26
**Lesson**: A build step that is asked for one test may compile a hundred programs, and no log says so. `zig build <step> --print-configuration` compiles nothing and holds the whole list, in seconds.

**Why**: The log of a test run has a line for each program that ran, and one number for all the rest ("430/430 steps succeeded"). A program that is made and not run, or run and not asked for, shows only as memory and time on the machine, and those are put down to the program that was asked for. What a step reaches grows by itself: each suite, tool and library that is hung on a step comes along with everything that takes its list from that step.

**What Happened**: GitHub #1453 asked where the memory of Crane's builds goes. The answer to `zig build test-launch -Dtest-file=<one file>` was 165 test programs, four of them with the whole engine in it, and to `-Dspec=html` 102, of which 99 were the tests of the build's own tools. `test-launch` took the suites that `test` reaches, and `test` runs the tools' tests whatever the options say. The same list had a hole at the other end: `test` does not reach `tests/browser`, so `test-launch -Dtest-file=tests/browser/<file>` passed, named 99 suites in its log, and had not run the file. Two more came out of asking the same question of `-Dstrip-tests` (the C library that `tests/c_abi` links kept its debug information: 20 GB on arm64 Linux in place of 11) and of `-Dsanitize-thread` (the program that writes the engine's startup file was compiled with the thread checker, 19 GB and 20 minutes, to run for a fifth of a second and write the same bytes).

**Fix**:
1. Ask before you compile: `zig build <step> --print-configuration -j2 <options> > tmp/steps.zon`. `top_level_steps` has the number of the step, `steps[n].deps` the numbers of what it needs; follow them and count the ones whose kind is `.compile`. ([What the text does not hold](workflow-zig-017s-printed-configuration-is-the-steps-not-the-graph.md): the modules of each compile.)
2. Decide what belongs to a selection in one function with tests of its own (`tools/test_suites.zig` `launched`), not in the order in which `build.zig` hangs its steps.
3. Keep the count as a check that runs with every configuration and fails with the names: build.zig `checkLaunched`, `checkStripped`, `checkThreadChecked`. Each walks what a step reaches and adds a failing step for every program too many, so that the next suite, tool or library cannot bring them back.
4. The file that a program writes may be the same whether or not the program was compiled with a checker. Prove it once by its bytes on each system, and keep the proof where it costs little: a test in the checked program itself (tests/v8/snapshot_made_here_test.zig).

**Takeaway**: **Count what a step makes from the configured graph before you buy memory for it, and leave the count behind as a check that names the program too many.**
