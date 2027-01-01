# The training pages of the counted profile

The release's optimizer is told how often each block of Crane's own code runs while pages do what pages do ([docs/releasing.md](../../docs/releasing.md), "The counted profile"; GitHub #790). These are the pages that it is counted on. `zig build record-profile` runs them ([tools/release/training.zig](../../tools/release/training.zig)).

| Group | What runs |
|---|---|
| `own` | The pages in this directory, and three long documents that the recorder writes, read as HTML and as Markdown |
| `agent` | A session over MCP on each document: open, look, read, ask, fill, click |
| `todomvc` | The TodoMVC apps of the framework matrix, each driven through TodoMVC's own specification |
| `wpt` | The web platform tests that [wpt.txt](wpt.txt) names |
| `start` | On Linux: the program with nothing in it, with a first small page from a server and from the disk, and with a client; a quarter of another group's share |

Each of the first four counts for as much as any other, and in a group each process for as much as any other, however long it runs.

On Linux each page of `own` is opened once more, and so is each session of `agent`, to see which functions run at all. Before them the program is started with nothing, with a first small page that the recorder writes, from a server and from the disk, and with a client that opens a page, goes to that one, reads and clicks in it, and closes it. The release program has what ran in front of the rest of its code, in that order, and of what the pages ran first what most of them did (GitHub #1704, #1868).

## Rules

- **No page of `tests/perf` is here, and none is copied.** Crane's published figures are measured there, and they have to be what a page gets that nobody trained on.
- **Write a page the way an application is written.** What counts is which way a branch goes most of the time, and which function calls which. A page that tests an edge says that the edge is the common case.
- **Every area that a page can use has something here.** What no page runs is compiled as if there were no profile: right, and slower than it could be.
- **A page finds out whether it works.** Each step checks a result that would be wrong if the step had done nothing. A step that fails is named, and fails the recording.
- **It ends by itself, in a second or two.** It needs no network but the files beside it, and no input from outside.

A page declares its steps with `step(name, run)` ([_page.js](_page.js)). They run in order after the load event, all of them twelve times over (`run` is told which time it is, from 0; a page whose steps are long sets `rounds` to less), so that what the page is about weighs more than its start; then the page gets an element `#done`, with the class `fine`, or `failed` and what failed.

`photo.webp`, `drawing.webp`, `photo.avif` and `drawing.avif` are four of the decoders' fixtures: `lossy-129x70` and `lossless-alpha` of [the WebP ones](../platform/fixtures/webp/README.md), `tiles` and `alpha-10` of [the AVIF ones](../platform/fixtures/avif/README.md), whose lists say how each was made.
