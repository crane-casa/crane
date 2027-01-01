# Workflow: A build step that reads the tree keeps the others waiting

**Date**: 2027-01-01
**Lesson**: A run step of `zig build` with `has_side_effects` and nothing said about its output holds the build's own output for as long as it runs, so such steps run one after another, whatever `-j` says.

**Why**: The build has to run a program each time when it reads what the build does not track, and `has_side_effects = true` says that. But a run step that says nothing of its output (`stdio` is `.infer_from_args`) and has side effects gives its program the build's own standard output and error, and holds the lock of both until the program ends (lib/zig/compiler/Maker/Step/Run.zig, `spawnChildAndCollect`).

**What Happened**: `zig build lints` had grown to forty programs, each of which reads the tree on one processor for up to 19 seconds. `crane-check lints -j4` with nothing changed took 130 seconds, and every proof of a change runs it. The share of each lint was small and had been looked at each time that one was added; that they never ran two at a time was seen only when the processes of one build were drawn by their time of begin.

**Fix**: `lintsSideBySide` in build.zig runs every such step under `lints` by tools/quietly.zig and asks for its exit code alone (`expectExitCode(0)`), so that its output is a pipe. What a lint says is shown if it fails. A new lint needs nothing for it.

**Takeaway**: **Draw what ran when before you make a step cheaper: a build whose steps are in one row gains nothing from more jobs. A step that reads the tree says what becomes of its output.**
