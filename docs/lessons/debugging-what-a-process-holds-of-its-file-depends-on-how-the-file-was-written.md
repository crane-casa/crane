# Debugging: What a process holds of its file depends on how the file was written

**Date**: 2026-12-26
**Lesson**: The resident size of a program counts the pages of its file that are mapped, and how many are mapped at a touch depends on how that file came into memory. Write the file as an installer does, or drop it from memory and read it from the disk, before you compare two programs or two days.

**Why**: Since Linux 6.16 ext4 keeps a file in memory in pieces, as large as the writes or the reads that brought it there, up to 2 MB. At the first touch of a program's code the kernel maps the whole piece that is there, and 64 KB at the least.

**What Happened**: One program, idle, on one host (Linux 7.0, ext4) within a few minutes. How much of its code it held, in MB:

| How its file came into memory | Code | The whole process |
|---|---:|---:|
| read from the disk by its own start | 27 | 42 |
| written 10 KB at a time, as `tar` does; or by `cp` | 34 | 48 |
| written 128 KB at a time, or read through 8 MB at a time | 44 | 60 |
| read through by `cat` before the start | 56 | 73 |
| written 8 MB at a time, or by `objcopy` | 88 | 111 |

Every line of it is right, and two builds measured in two of these states differ by more than any change to the program does. The comment that came with the program's large alignment (`-z max-page-size=2097152`, GitHub #790), which lets the kernel map such pieces, said that it costs no memory. Nobody had looked at an idle process whose file had just been written.

**Fix**: The comment says so now ([`platform_build.zig`](../../src/platform/adapters/linux/platform_build.zig)). A program's memory is measured after its file was dropped from memory, which `dd if=<file> iflag=nocache count=0` does without root, by the first start that reads it back; `fincore <file>` says how much of it is there.

**Takeaway**: **A process's resident size is also a fact about the page cache.** Say which state of it you measured, and measure both programs in the same one.
