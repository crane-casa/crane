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
    const after = std.mem.find(u8, address, "://") orelse return null;
    const slash = std.mem.findScalarPos(u8, address, after + 3, '/') orelse return null;
    const host = address[after + 3 .. slash];
    // (What stands behind the path: a line, a search, a form.)
    const rest = address[slash + 1 ..][0 .. std.mem.findAny(u8, address[slash + 1 ..], "?#;") orelse address.len - slash - 1];
    if (std.mem.eql(u8, host, "raw.githubusercontent.com") or std.mem.eql(u8, host, "github.com")) {
        const owner = std.mem.findScalar(u8, rest, '/') orelse return null;
        const name = std.mem.findScalarPos(u8, rest, owner + 1, '/') orelse return null;
        var tail = rest[name + 1 ..];
        if (std.mem.eql(u8, host, "github.com")) {
            tail = for ([_][]const u8{ "blob/", "raw/" }) |word| {
                if (std.mem.startsWith(u8, tail, word)) break tail[word.len..];
            } else return null;
        }
        return atAndPath(rest[0..name], tail);
    }
    if (std.mem.eql(u8, host, "chromium.googlesource.com")) {
        const plus = std.mem.find(u8, rest, "/+/") orelse return null;
        const repository = for (googlesource) |one| {
            if (std.mem.eql(u8, one[0], rest[0..plus])) break one[1];
        } else return null;
        return atAndPath(repository, rest[plus + 3 ..]);
    }
    if (std.mem.eql(u8, host, "source.chromium.org")) {
        const start = "chromium/chromium/src/+/";
        if (!std.mem.startsWith(u8, rest, start)) return null;
        const colon = std.mem.findScalarPos(u8, rest, start.len, ':') orelse return null;
        return .{ .repository = "chromium/chromium", .at = shortRef(rest[start.len..colon]), .path = rest[colon + 1 ..] };
    }
    if (std.mem.eql(u8, host, "searchfox.org")) {
        const source = std.mem.find(u8, rest, "/source/") orelse return null;
        return .{ .repository = "mozilla-firefox/firefox", .path = rest[source + "/source/".len ..] };
    }
    return null;
}

/// What chromium.googlesource.com calls them, and GitHub.
const googlesource = [_]struct { []const u8, []const u8 }{
    .{ "chromium/src", "chromium/chromium" },
    .{ "v8/v8", "v8/v8" },
    .{ "angle/angle", "google/angle" },
    .{ "devtools/devtools-frontend", "ChromeDevTools/devtools-frontend" },
};

/// `rest`: a commit, a tag or a branch, and a path in it.
fn atAndPath(repository: []const u8, rest: []const u8) ?Place {
    const tail = shortRef(rest);
    const slash = std.mem.findScalar(u8, tail, '/') orelse return null;
    if (slash + 1 == tail.len) return null;
    return .{ .repository = repository, .at = tail[0..slash], .path = tail[slash + 1 ..] };
}

fn shortRef(ref: []const u8) []const u8 {
    for ([_][]const u8{ "refs/heads/", "refs/tags/" }) |start| if (std.mem.startsWith(u8, ref, start)) return ref[start.len..];
    return ref;
}

/// The place that `foreign_source <project> <path> [<at>]` names.
fn placeIn(project: []const u8, path: []const u8, at: ?[]const u8) ?Place {
    const repository = for (projects) |one| {
        if (std.ascii.eqlIgnoreCase(one[0], project)) break one[1];
    } else if (std.mem.countScalar(u8, project, '/') == 1) project else return null;
    return .{ .repository = repository, .at = if (at) |a| shortRef(a) else "main", .path = path };
}

pub const Verdict = union(enum) {
    /// Its licence's name in SPDX's list.
    open: []const u8,
    /// Why not.
    closed: []const u8,
};

/// Words of the licences that MIT cannot carry. They count wherever they stand in the file: a second
/// head stands below the first.
const closing = [_][]const u8{
    "mozilla public license", "mozilla.org/mpl", "gnu lesser general public",     "gnu library general public",
    "gnu general public",     "gnu affero",      "lesser general public license", "version: mpl",
    "mpl 1.1",                "mpl/2.0",
};

/// Words of those that it can, in lower case and with one space between two; the first that is found names it.
const opening = [_]struct { []const u8, []const u8 }{
    .{ "governed by a bsd-style license", "BSD-3-Clause" },
    .{ "licensed under the apache license, version 2.0", "Apache-2.0" },
    .{ "under the apache license v2.0 with llvm exceptions", "Apache-2.0 WITH LLVM-exception" },
    .{ "permission is hereby granted, without written agreement and without license or royalty fees", "MIT-Modern-Variant" },
    .{ "permission is hereby granted, free of charge", "MIT" },
    .{ "distributed under mit license", "MIT" },
    .{ "under the mit license", "MIT" },
    .{ "governed by an mit-style license", "MIT" },
    .{ "permission to use, copy, modify, and/or distribute this software for any purpose", "ISC" },
    .{ "permission to use, copy, modify, and distribute this software for any purpose", "ISC" },
    .{ "this software is provided 'as-is', without any express or implied warranty", "Zlib" },
    .{ "under the terms of the freetype project license", "FTL" },
    .{ "unicode, inc. license agreement", "Unicode-3.0" },
    .{ "unicode license v3", "Unicode-3.0" },
    .{ "boost software license", "BSL-1.0" },
    .{ "cc0 1.0 universal", "CC0-1.0" },
    .{ "released into the public domain", "Unlicense" },
};

/// Those that MIT can carry, by their names in SPDX's list.
const carried = [_][]const u8{
    "BSD-2-Clause", "BSD-3-Clause", "MIT", "MIT-0", "Apache-2.0", "ISC", "Zlib", "FTL", "Unicode-3.0", "Unicode-DFS-2016", "CC0-1.0", "0BSD", "BSL-1.0", "Unlicense", "MIT-Modern-Variant",
};

/// How much of a file is its head.
const head_len = 12 * 1024;

/// What the file `text` of `repository` says of its licence.
pub fn verdictOf(arena: Allocator, repository: []const u8, text: []const u8) !Verdict {
    const words = try plain(arena, text);
    const head = words[0..@min(head_len, words.len)];
    for (closing) |phrase| if (std.mem.find(u8, words, phrase) != null) return .{ .closed = "LGPL, MPL, GPL or AGPL stands in it" };
    // "SPDX-License-Identifier: A OR B" is a choice, and "A AND B" is both.
    if (std.mem.find(u8, head, "spdx-license-identifier:")) |at| {
        const spdx = std.mem.trim(u8, wordsOfLicence(head[at + "spdx-license-identifier:".len ..]), " ()");
        if (std.mem.find(u8, spdx, " and ") != null) return .{ .closed = "more than one licence holds for it at once" };
        var choices = std.mem.splitSequence(u8, spdx, " or ");
        while (choices.next()) |choice| for (carried) |name| {
            if (std.ascii.eqlIgnoreCase(name, std.mem.trim(u8, choice, " ()"))) return .{ .open = name };
        };
        return .{ .closed = "its licence is none that MIT can carry" };
    }
    for (opening) |one| if (std.mem.find(u8, head, one[0]) != null) return .{ .open = one[1] };
    if (isGivenAway(words)) return .{ .open = "CC0-1.0" };
    if (std.mem.find(u8, head, "redistribution and use in source and binary forms") != null) {
        if (std.mem.find(u8, head, "advertising materials") != null) return .{ .closed = "a BSD licence that asks for a line in every advertisement" };
        return .{ .open = if (std.mem.find(u8, head, "neither the name") != null) "BSD-3-Clause" else "BSD-2-Clause" };
    }
    for (whole) |one| if (std.mem.eql(u8, one[0], repository)) return .{ .open = one[1] };
    return .{ .closed = "its head has no licence that this program knows" };
}

/// Whether a file with these words begins with the short form of CC0 1.0, which Mozilla's people write: the dedication, and at once the address of the deed
/// that says what it means ([ruling sources-6]). Words of the public domain anywhere else may be of a part of the file, or of another one.
fn isGivenAway(words: []const u8) bool {
    const dedication = "any copyright is dedicated to the public domain. ";
    if (!std.mem.startsWith(u8, words, dedication)) return false;
    const deed = words[dedication.len..];
    return for ([_][]const u8{ "https://", "http://" }) |scheme| {
        if (std.mem.startsWith(u8, deed, scheme) and std.mem.startsWith(u8, deed[scheme.len..], "creativecommons.org/publicdomain/zero/1.0/")) break true;
    } else false;
}

/// As far as an SPDX expression goes: the names, "and", "or", "with" and brackets.
fn wordsOfLicence(text: []const u8) []const u8 {
    var end: usize = 0;
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    var joined = true;
    while (words.next()) |word| {
        const joins = std.mem.eql(u8, word, "or") or std.mem.eql(u8, word, "and") or std.mem.eql(u8, word, "with");
        if (!joins and !joined) break;
        joined = joins;
        end = words.index;
    }
    return text[0..end];
}

/// `text` in lower case, without the marks of a comment and with one space between two words.
fn plain(arena: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(arena, text.len + 1);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, std.mem.trimStart(u8, line, " \t/*#;!<->"), " \t\r");
        while (words.next()) |word| {
            if (std.mem.eql(u8, word, "*/") or std.mem.eql(u8, word, "-->")) continue;
            if (out.items.len > 0) try out.append(arena, ' ');
            for (word) |c| try out.append(arena, std.ascii.toLower(c));
        }
    }
    return out.items;
}

/// Gives the file `text` to `out` if it is open, and to `about` what a comment has to say of it, or why
/// it is refused, with the lines of its head that speak of its licence. Whether it was shown.
pub fn answer(arena: Allocator, place: Place, text: []const u8, out: *Io.Writer, about: *Io.Writer) !bool {
    const verdict = try verdictOf(arena, place.repository, text);
    const at = place.at[0..@min(12, place.at.len)];
    switch (verdict) {
        .open => |licence| {
            try about.print("{s} {s} at {s}: {s}\n", .{ place.repository, place.path, at, licence });
            try licenceLines(about, text, &.{"copyright"});
            try about.writeAll("Whoever follows it says so in a comment (file, commit, licence, \"THIRD_PARTY_NOTICES.md\") and gives it its entry there in the same change.\n");
            try out.writeAll(text);
            return true;
        },
        .closed => |why| {
            try about.print("{s} {s} at {s}: REFUSED, {s}\n", .{ place.repository, place.path, at, why });
            try licenceLines(about, text, &.{ "copyright", "license", "licence", "mozilla.org/MPL" });
            try about.writeAll("What it does is asked of the browser from outside: a probe, web-platform-tests, its documentation, its bug tracker. If it is wrong that this is refused, ask \"main\".\n");
            return false;
        },
    }
}

/// The lines of the comment that `text` begins with that have one of `words`, a dozen at most. Never a line of
/// the program behind it.
fn licenceLines(w: *Io.Writer, text: []const u8, words: []const []const u8) !void {
    var lines = std.mem.splitScalar(u8, text[0..@min(head_len, text.len)], '\n');
    var in_block = false;
    var left: usize = 12;
    while (lines.next()) |whole_line| {
        const line = std.mem.trim(u8, whole_line, " \t\r");
        if (line.len == 0) continue;
        const is_comment = in_block or for ([_][]const u8{ "//", "/*", "<!--", ";", "# ", "#!", "--" }) |mark| {
            if (std.mem.startsWith(u8, line, mark)) break true;
        } else std.mem.eql(u8, line, "#");
        if (!is_comment) return;
        if (std.mem.lastIndexOf(u8, line, "/*") orelse std.mem.lastIndexOf(u8, line, "<!--")) |open| {
            in_block = std.mem.findPos(u8, line, open, "*/") == null and std.mem.findPos(u8, line, open, "-->") == null;
        } else if (std.mem.find(u8, line, "*/") != null or std.mem.find(u8, line, "-->") != null) in_block = false;
        for (words) |word| if (std.ascii.findIgnoreCase(line, word) != null) {
            if (left == 0) return;
            left -= 1;
            try w.print("  {s}\n", .{std.mem.trim(u8, line[0..@min(200, line.len)], " /*#")});
            break;
        };
    }
}

/// What a program that is asked with `argv` says; null where it is not there or ends with a fault.
fn asked(arena: Allocator, io: Io, argv: []const []const u8) ?[]const u8 {
    const r = std.process.run(arena, io, .{ .argv = argv }) catch return null;
    return if (r.term.success()) r.stdout else null;
}

/// The whole number of the commit that `place` names, or null where GitHub does not say.
fn commitOf(arena: Allocator, io: Io, place: Place) !?[]const u8 {
    if (isCommit(place.at)) return place.at;
    const path = try std.fmt.allocPrint(arena, "repos/{s}/commits/{s}", .{ place.repository, place.at });
    const form = "Accept: application/vnd.github.sha";
    const said = asked(arena, io, &.{ "gh", "api", "-H", form, path }) orelse asked(arena, io, &.{ "curl", "-sSf", "--max-time", "30", "-H", form, try std.fmt.allocPrint(arena, "https://api.github.com/{s}", .{path}) }) orelse return null;
    const sha = std.mem.trim(u8, said, " \n");
    return if (isCommit(sha)) sha else null;
}

fn isCommit(text: []const u8) bool {
    if (text.len != 40) return false;
    for (text) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

/// A line in the list of what was asked for, in the main checkout of this repository.
fn note(arena: Allocator, io: Io, place: Place, licence: []const u8) !void {
    const git = std.mem.trim(u8, asked(arena, io, &.{ "git", "rev-parse", "--path-format=absolute", "--git-common-dir" }) orelse return error.NotInTheRepository, "\n");
    const root = std.fs.path.dirname(git) orelse return error.NotInTheRepository;
    const directory = try std.fs.path.join(arena, &.{ root, "tmp", "foreign-sources" });
    try Io.Dir.cwd().createDirPath(io, directory);
    const time = std.mem.trim(u8, asked(arena, io, &.{ "env", "TZ=America/New_York", "date", "+%Y-%m-%d %-I:%M %p ET" }) orelse "?", "\n");
    const here = std.mem.trim(u8, asked(arena, io, &.{ "git", "rev-parse", "--show-toplevel" }) orelse "?", "\n");
    const line = try std.fmt.allocPrint(arena, "{s}\t{s}\t{s}\t{s}\t{s}\t{s}\n", .{ time, licence, place.repository, place.at, place.path, std.fs.path.basename(here) });
    var file = try Io.Dir.cwd().createFile(io, try std.fs.path.join(arena, &.{ directory, "opened.tsv" }), .{ .truncate = false });
    defer file.close(io);
    try file.lock(io, .exclusive);
    try file.writePositionalAll(io, line, try file.length(io));
}

pub fn main(init: std.process.Init) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;
    const args = (try init.minimal.args.toSlice(arena))[1..];
    var place = (switch (args.len) {
        1 => placeOf(args[0]),
        2, 3 => placeIn(args[0], args[1], if (args.len == 3) args[2] else null),
        else => null,
    }) orelse {
        say("usage: foreign_source <address of a file in a source browser>, or foreign_source <project, or owner/name on GitHub> <path> [<commit, tag or branch>]", .{});
        return 2;
    };
    place.at = try commitOf(arena, io, place) orelse place.at;
    const text = asked(arena, io, &.{ "curl", "-sSfL", "--max-time", "60", try std.fmt.allocPrint(arena, "https://raw.githubusercontent.com/{s}/{s}/{s}", .{ place.repository, place.at, place.path }) }) orelse {
        say("{s} has no {s} at {s}", .{ place.repository, place.path, place.at });
        return 1;
    };
    var out_buffer: [4096]u8 = undefined;
    var out = Io.File.stdout().writerStreaming(io, &out_buffer);
    var about_buffer: [4096]u8 = undefined;
    var about = Io.File.stderr().writerStreaming(io, &about_buffer);
    // The line in the list comes first: nothing is shown that is not on it.
    try note(arena, io, place, switch (try verdictOf(arena, place.repository, text)) {
        .open => |licence| licence,
        .closed => "REFUSED",
    });
    const shown = answer(arena, place, text, &out.interface, &about.interface) catch |err| switch (err) {
        // Whoever reads has seen enough (`| head`).
        error.WriteFailed => true,
        error.OutOfMemory => return err,
    };
    try about.interface.flush();
    out.interface.flush() catch {};
    return if (shown) 0 else 3;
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
    try expectVerdict("a/b", "// SPDX-License-Identifier: MIT\nconst a = 1;\n// From here on by the Mozilla Public License, v. 2.0.\n", null);
    // Chromium's cookies: its own head, and Mozilla's below it.
    try expectVerdict("chromium/chromium", chromium_head ++ "\n// Portions of this code based on Mozilla:\n//   (netwerk/cookie/src/nsCookieService.cpp)\n/* ***** BEGIN LICENSE BLOCK *****\n * Version: MPL 1.1/GPL 2.0/LGPL 2.1\n", null);
    try expectVerdict("a/b", "const a = 1;\n", null);
    try expectVerdict("context-dot-dev/blood-browser", "const a = 1;\n", "MIT");
    try expectVerdict("context-dot-dev/blood-browser", "// Mozilla Public License\nconst a = 1;\n", null);
}

test "a file whose own head gives it to the public domain by CC0 is shown, and one that only speaks of the public domain is refused" {
    // [ruling sources-6]: the dedication names its deed, and it is what the file begins with.
    try expectVerdict("hsivonen/chardetng", "/* Any copyright is dedicated to the Public Domain.\n * https://creativecommons.org/publicdomain/zero/1.0/ */\n\nconst A: u8 = 1;\n", "CC0-1.0");
    try expectVerdict("a/b", "// Any copyright is dedicated to the Public Domain.\n// http://creativecommons.org/publicdomain/zero/1.0/\nconst a = 1;\n", "CC0-1.0");
    // Without the deed, with another one, and further down, of a part or of something else.
    try expectVerdict("a/b", "/* Any copyright is dedicated to the Public Domain. */\nconst a = 1;\n", null);
    try expectVerdict("a/b", "/* Any copyright is dedicated to the Public Domain.\n * https://creativecommons.org/licenses/by-nc/4.0/ */\nconst a = 1;\n", null);
    try expectVerdict("a/b", "const a = 1;\n/* Any copyright is dedicated to the Public Domain.\n * https://creativecommons.org/publicdomain/zero/1.0/ */\n", null);
    try expectVerdict("a/b", "// Copyright 2020 A. All rights reserved.\n// The table below is in the public domain: https://creativecommons.org/publicdomain/zero/1.0/\nconst a = 1;\n", null);
    try expectVerdict("a/b", "// This is in the public domain.\nconst a = 1;\n", null);
    // A second head below it counts as anywhere.
    try expectVerdict("a/b", "/* Any copyright is dedicated to the Public Domain.\n * https://creativecommons.org/publicdomain/zero/1.0/ */\n// From here on by the Mozilla Public License, v. 2.0.\n", null);
}

test "of a refused file nobody sees more than its licence" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const place: Place = .{ .repository = "mozilla-firefox/firefox", .at = "0123456789abcdef", .path = "dom/x.cpp" };
    var out: Io.Writer.Allocating = .init(arena);
    var about: Io.Writer.Allocating = .init(arena);
    const secret = "int secretStep() { return 42; }  // GNU style\n";
    try testing.expect(!try answer(arena, place, "// This Source Code Form is subject to the terms of the Mozilla Public License\n// What this file does: secretStep\n#include \"LicenseOfSecretStep.h\"\n// How secretStep is licensed.\n" ++ secret, &out.writer, &about.writer));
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
