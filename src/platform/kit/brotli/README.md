# Brotli

The decoder is Crane's own, in Zig: `decode.zig` and its constant tables,
`tables.zig`. Everything of the web that is packed with Brotli goes through it
(a response's `br`, a WOFF2 font, a server's certificates, `DecompressionStream`),
with Zig's checks on, as in all of Crane. It has none of Google's code and says
of every input what Google's decoder says: `compare_test.zig`. The encoder, and
the 122,784 bytes of the dictionary, are Google's library:

Upstream: https://github.com/google/brotli
Version: **v1.2.1**, commit **db24a98aed38a16de78cc05ca15cdd8dc2a0d92d**.
Licence: MIT (unmodified upstream text in LICENSE).

Following Crane's nghttp2 vendoring, build.zig.zon pins the source package by
content hash. brotli_build.zig compiles only c/common and c/enc, and c/dec for
`compare_test.zig` alone: no program has it. No tools or test corpus is copied into
this repository. Source is unchanged. The header and library always come from the
same package.

The testing, Darwin (including iOS) and Linux platforms use this implementation.
The streaming interface exposes consumed and produced bytes, complete/error
status, and allocator callbacks. This gives identical error and trailing-data
semantics and observable allocation failures on every platform, without a new
minimum OS deployment requirement. System-library selection can replace the
implementation when the same contract is verified.

RFC 7932 only: large-window mode and custom dictionaries remain disabled.
Compression §3 rejects non-RFC7932 blocks; the tentative large-window test
tracks the still-open https://github.com/whatwg/compression/issues/84.

The encoder is built with `BROTLI_ENCODER_CLEANUP_ON_OOM=1`: upstream otherwise
terminates the process on allocation failure. Allocation-failure tests cover
both encoder and decoder with the caller-provided allocator.
