# Debugging: Let each way out that does everything say its line

**Date**: 2026-12-25
**Lesson**: Where a piece of code works out the few things that a change reaches, and gives up in 28 places by `return false`, have each of these places say its line in a probe build, and play the real page once.

**Why**: The profile shows that all was done again, and how much that costs. It does not show which of the reasons to give up it was, since they all return the same `false` to the same caller. Reading the page's changes before each expensive step (see `debugging-log-what-a-page-changed-before-each-long-read-of-a-size.md`) names the change, but a change of a page has many parts.

**What Happened**: rottentomatoes.com's page was styled again and laid out whole ten times while it loaded (GitHub #1121). I had found frames (#1319) and `@keyframes` (#1318) by trying each change of the page by itself, and most of the ten were still there. A probe then replaced `return false` by `return no(@src().line)` in the function that scopes a change of the style sheets, and printed what moved in the layout's revision. One load named every one: `invalidateRuleSubjects` twice, where the subject of a rule names nothing (`#onetrust-banner-sdk *`, the sheet of nearly every cookie banner: #1336), a sheet with keyframes that some style names, and 4,028 times "every element's images may be others" for the end of a style element's load (#1332). None of them had been on my list of suspects.

**Fix**:

```zig
fn no(line: u32) bool {
    std.debug.print("PROBE not scoped: line {d}\n", .{line});
    return false;
}
// in the probe branch alone, by a script over the lines of the function:
if (features.rule_subjects.whole) return no(@src().line);
```

Count the lines of the log before anything is changed. The place that says it most often is not always the dear one: put the costs of the profile beside it.

**Takeaway**: **When a program has done everything again, ask it which line decided so before you try the changes one by one.**
