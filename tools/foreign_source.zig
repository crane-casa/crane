//! `foreign_source <address>` or `foreign_source <project> <path> [<commit, tag or branch>]`:
//! a file of another project, where its own head has a licence that MIT can carry, and of
//! any other its licence alone (GitHub #2220).
//!
//! Crane may follow a file under BSD, MIT, Apache-2.0 and their like, with its notice, and
//! none under LGPL, MPL, GPL or AGPL. Whoever writes with such a file open translates it: on
//! December 29, 2026, fourteen pieces of Crane were found that did. So nobody who writes
//! Crane opens one, and this is the one way to open a file of another project.
//!
//! - What decides is the licence in the FILE's own head, never its project's name. A file
//!   with a second head under one of the four ("portions of this code are based on ...") is
//!   refused, and so is one that says nothing, unless its project is in `whole` below.
//! - The file goes to standard output, and what a comment has to name (file, commit, licence,
//!   copyright line) to standard error.
//! - tmp/foreign-sources/opened.tsv of the main checkout gets a line for each file that was
//!   asked for, shown or refused: a hand-in's "Sources read" is made from it.
//!
//! Exit status: 0 shown, 1 it could not be had, 2 a wrong argument, 3 refused.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// Where a file is: the repository on GitHub that has it, or a copy of it.
pub const Place = struct {
    /// "owner/name".
    repository: []const u8,
    /// A commit, a tag or a branch.
    at: []const u8 = "main",
    path: []const u8,
};

/// What the projects are called in Crane's comments.
const projects = [_]struct { []const u8, []const u8 }{
    .{ "chromium", "chromium/chromium" },
    .{ "blink", "chromium/chromium" },
    .{ "v8", "v8/v8" },
    .{ "webkit", "WebKit/WebKit" },
    .{ "gecko", "mozilla-firefox/firefox" },
    .{ "firefox", "mozilla-firefox/firefox" },
    .{ "servo", "servo/servo" },
    .{ "stylo", "servo/stylo" },
    .{ "skia", "google/skia" },
    .{ "angle", "google/angle" },
    .{ "harfbuzz", "harfbuzz/harfbuzz" },
    .{ "freetype", "freetype/freetype" },
    .{ "ots", "khaledhosny/ots" },
    .{ "ladybird", "LadybirdBrowser/ladybird" },
    .{ "devtools-frontend", "ChromeDevTools/devtools-frontend" },
};

/// Projects whose LICENSE holds for every file of theirs, which have no heads of their own:
/// each with its licence, which somebody has read there.
const whole = [_]struct { []const u8, []const u8 }{
    .{ "context-dot-dev/blood-browser", "MIT" },
};

/// The place that an address of a source browser, or of a raw file, names; null for any other.
pub fn placeOf(address: []const u8) ?Place {
    _ = address;
    return null;
}

pub const Verdict = union(enum) {
    /// Its licence's name in SPDX's list.
    open: []const u8,
    /// Why not.
    closed: []const u8,
};

/// What the file `text` of `repository` says of its licence.
pub fn verdictOf(arena: Allocator, repository: []const u8, text: []const u8) !Verdict {
    _ = .{ arena, repository, text };
    return .{ .open = "" };
}

/// Gives the file `text` to `out` if it is open, and to `about` what a comment has to say of it, or why
/// it is refused, with the lines of its head that speak of its licence. Whether it was shown.
pub fn answer(arena: Allocator, place: Place, text: []const u8, out: *Io.Writer, about: *Io.Writer) !bool {
    _ = .{ arena, place, about };
    try out.writeAll(text);
    return true;
}

fn say(comptime format: []const u8, args: anytype) void {
    std.debug.print("foreign_source: " ++ format ++ "\n", args);
}

const testing = std.testing;

fn expectPlace(address: []const u8, repository: []const u8, at: []const u8, path: []const u8) !void {
    const place = placeOf(address) orelse {
        std.debug.print("no place in {s}\n", .{address});
        return error.TestUnexpectedResult;
    };
    try testing.expectEqualStrings(repository, place.repository);
    try testing.expectEqualStrings(at, place.at);
    try testing.expectEqualStrings(path, place.path);
}

test "the addresses of a file name its place" {
    try expectPlace("https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebCore/dom/Node.cpp", "WebKit/WebKit", "main", "Source/WebCore/dom/Node.cpp");
    try expectPlace("https://raw.githubusercontent.com/chromium/chromium/refs/tags/160.0.8195.19/net/http/http_util.cc", "chromium/chromium", "160.0.8195.19", "net/http/http_util.cc");
    try expectPlace("https://github.com/servo/servo/blob/a1b2c3/components/script/dom/node.rs#L20-L40", "servo/servo", "a1b2c3", "components/script/dom/node.rs");
    try expectPlace("https://chromium.googlesource.com/chromium/src/+/refs/heads/main/net/base/mime_util.cc?format=TEXT", "chromium/chromium", "main", "net/base/mime_util.cc");
    try expectPlace("https://chromium.googlesource.com/v8/v8/+/13.1.99/src/json/json-parser.cc", "v8/v8", "13.1.99", "src/json/json-parser.cc");
    try expectPlace("https://source.chromium.org/chromium/chromium/src/+/main:net/base/mime_util.cc;l=30?q=x", "chromium/chromium", "main", "net/base/mime_util.cc");
    try expectPlace("https://searchfox.org/mozilla-central/source/dom/base/nsRange.cpp#100", "mozilla-firefox/firefox", "main", "dom/base/nsRange.cpp");
    for ([_][]const u8{ "https://github.com/servo/servo", "https://github.com/servo/servo/issues/12", "https://example.com/a/b/c/d.cc", "chromium", "" }) |none| try testing.expectEqual(null, placeOf(none));
}

fn expectVerdict(repository: []const u8, text: []const u8, open: ?[]const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    switch (try verdictOf(arena_state.allocator(), repository, text)) {
        .open => |licence| {
            if (open == null) std.debug.print("shown as {s}: {s}\n", .{ licence, text });
            try testing.expectEqualStrings(open orelse return error.TestUnexpectedResult, licence);
        },
        .closed => |why| if (open != null) {
            std.debug.print("refused, \"{s}\": {s}\n", .{ why, text });
            return error.TestUnexpectedResult;
        },
    }
}

const chromium_head = "// Copyright 2014 The Chromium Authors\n// Use of this source code is governed by a BSD-style license that can be\n// found in the LICENSE file.\n#include \"a.h\"\n";

test "a file under a licence that MIT can carry is shown" {
    try expectVerdict("chromium/chromium", chromium_head, "BSD-3-Clause");
    try expectVerdict("chromium/chromium",
        \\/*
        \\ * Copyright (C) 2008 Apple Inc. All rights reserved.
        \\ *
        \\ * Redistribution and use in source and binary forms, with or without
        \\ * modification, are permitted provided that the following conditions
        \\ * are met:
        \\ * 1. Redistributions of source code must retain the above copyright
        \\ */
    , "BSD-2-Clause");
    try expectVerdict("chromium/chromium",
        \\// Redistribution and use in source and binary forms, with or without
        \\// modification, are permitted provided that the following conditions are
        \\//    * Neither the name of Google Inc. nor the names of its
        \\// contributors may be used to endorse
    , "BSD-3-Clause");
    try expectVerdict("google/woff2", "/* Copyright 2014 Google Inc. All Rights Reserved.\n\n   Distributed under MIT license.\n   See file LICENSE */\n", "MIT");
    try expectVerdict("a/b", "// Permission is hereby granted, free of charge, to any person\n// obtaining a copy", "MIT");
    try expectVerdict("raphlinus/font-rs", "// Licensed under the Apache License, Version 2.0 (the \"License\");\n", "Apache-2.0");
    try expectVerdict("harfbuzz/harfbuzz", "/*\n * This is part of HarfBuzz, a text shaping library.\n *\n * Permission is hereby granted, without written agreement and without\n * license or royalty fees, to use, copy, modify, and distribute this\n */", "MIT-Modern-Variant");
    try expectVerdict("freetype/freetype", " * This file is part of the FreeType project, and may only be used,\n * modified, and distributed under the terms of the FreeType project\n * license, LICENSE.TXT.", "FTL");
    try expectVerdict("a/b", "# SPDX-License-Identifier: (GPL-2.0-only OR BSD-2-Clause)\n", "BSD-2-Clause");
    try expectVerdict("LadybirdBrowser/ladybird", "/*\n * Copyright (c) 2018-2020, A\n *\n * SPDX-License-Identifier: BSD-2-Clause\n */\n", "BSD-2-Clause");
}

test "a file under LGPL, MPL, GPL or AGPL, one with such a second head and one that says nothing are refused" {
    try expectVerdict("mozilla-firefox/firefox", "/* This Source Code Form is subject to the terms of the Mozilla Public\n * License, v. 2.0. If a copy of the MPL was not distributed with this\n * file, You can obtain one at http://mozilla.org/MPL/2.0/. */\n", null);
    try expectVerdict("chromium/chromium", "/*\n * This library is free software; you can redistribute it and/or\n * modify it under the terms of the GNU Library General Public\n * License as published by\n */", null);
    try expectVerdict("a/b", "// This program is free software: you can redistribute it and/or modify it\n// under the terms of the GNU Affero General Public License\n", null);
    try expectVerdict("a/b", "// SPDX-License-Identifier: LGPL-2.1-or-later\n", null);
    try expectVerdict("a/b", "// SPDX-License-Identifier: MIT AND MPL-2.0\n", null);
    // Chromium's cookies: its own head, and Mozilla's below it.
    try expectVerdict("chromium/chromium", chromium_head ++ "\n// Portions of this code based on Mozilla:\n//   (netwerk/cookie/src/nsCookieService.cpp)\n/* ***** BEGIN LICENSE BLOCK *****\n * Version: MPL 1.1/GPL 2.0/LGPL 2.1\n", null);
    try expectVerdict("a/b", "const a = 1;\n", null);
    try expectVerdict("context-dot-dev/blood-browser", "const a = 1;\n", "MIT");
    try expectVerdict("context-dot-dev/blood-browser", "// Mozilla Public License\nconst a = 1;\n", null);
}

test "of a refused file nobody sees more than its licence" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const place: Place = .{ .repository = "mozilla-firefox/firefox", .at = "0123456789abcdef", .path = "dom/x.cpp" };
    var out: Io.Writer.Allocating = .init(arena);
    var about: Io.Writer.Allocating = .init(arena);
    const secret = "int secretStep() { return 42; }  // GNU style\n";
    try testing.expect(!try answer(arena, place, "// This Source Code Form is subject to the terms of the Mozilla Public License\n// What this file does: secretStep\n" ++ secret, &out.writer, &about.writer));
    try testing.expectEqualStrings("", out.written());
    try testing.expect(std.mem.find(u8, about.written(), "Mozilla Public License") != null);
    try testing.expect(std.mem.find(u8, about.written(), "secretStep") == null);

    var shown: Io.Writer.Allocating = .init(arena);
    var named: Io.Writer.Allocating = .init(arena);
    const open: Place = .{ .repository = "chromium/chromium", .at = "0123456789abcdef", .path = "net/a.cc" };
    try testing.expect(try answer(arena, open, chromium_head, &shown.writer, &named.writer));
    try testing.expectEqualStrings(chromium_head, shown.written());
    for ([_][]const u8{ "net/a.cc", "0123456789ab", "BSD-3-Clause", "Copyright 2014 The Chromium Authors" }) |part| try testing.expect(std.mem.find(u8, named.written(), part) != null);
}
