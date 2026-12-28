# Architecture: What a client can make over and over ends when the client says so

**Date**: 2026-12-27
**Lesson**: "Freed when the server stops" is a leak where a client decides how many there are. Count threads and files as well as bytes, over some hundred rounds of what clients do every day.

**Why**: A browser context's record, its Profile and its two threads were let go of in one function, `Server.freeContext`, which only the server's stop called. No tool named it: at the end everything was freed, so neither the allocator's check nor `leaks` found anything, and a test makes two contexts, not two thousand.

**What Happened**: Playwright and Puppeteer make a context for each test, and an agent's daemon one for each task. After 2,013 of them the browser had 4,044 threads and 6,068 open files on macOS and answered `Target.createBrowserContext` and `Target.createTarget` with "Out of memory" for good (GitHub #1885). A page that was open went on, so the browser looked well. The probe that found it does one thing hundreds of times and prints memory, threads and files after each hundred (wpt-results/lanes/cmds1/evidence/hunt/soak.py); of nine such things, contexts alone grew.

**Fix**: The context ends in two steps. The devtools thread takes from it what clients see: its targets, its sessions, its downloads. Then a thread of its own waits for the context's Browsers, ends the Profile that no Browser reads any more, and hands the records back to be freed (`Ending` in src/devtools/server.zig). The same change took a wait off the thread that answers every client: a page inside one call that nothing stops had held all of them (GitHub #1880).

**Takeaway**: **For each thing a client can make, name the message that ends it, and test that after some rounds the process has as many threads, files and bytes as before. What ends with the program ends too late.**
