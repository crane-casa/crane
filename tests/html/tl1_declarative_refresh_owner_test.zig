//! A declarative refresh's timer data is freed however its timer ends (lane tl1).
//!
//! HTML "shared declarative refresh steps" step 13 waits `time` seconds and then navigates; the
//! implementation arms a native timer with the document's refresh record (the document, the URL, the timer).
//! The record is freed when the timer fires, or by the document's end, which cancels the timer. These tests
//! end the Browser with the wait still pending.
//!
//! The Browser is made with std.testing.allocator, so a record nobody freed fails the test as a leak.
//!
//! Each of them asks first whether the refresh waits, and is run once more on a loaded machine
//! (`Machine.loaded`): given 50 ms to load its frame, one failed there now and then, and another would have
//! passed with no refresh waiting (GitHub #1414).

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const h = @import("tl1_pending_timer_helpers.zig");

const Where = enum {
    /// The page's own document, parsed with the pragma; the loop turns so the document completely loads.
    page,
    /// The page's document, the pragma inserted by script after it loaded.
    page_inserted,
    /// A frame's document (srcdoc), parsed with the pragma.
    frame,
    /// The frame removed from its document while its refresh waits: its document ended first.
    removed_frame,
    /// The same, with the event loop turned after the removal.
    removed_frame_then_turn,
    /// The frame removed while script keeps its document: the document outlives its realm and the event loop.
    removed_frame_document_kept,
    /// The pragma in a document with no browsing context (DOMParser's): never armed, freed with the document.
    parsed_document,
};

/// The machine that a test finds itself on.
const Machine = enum {
    quiet,
    /// One that takes the thread away for the whole time of each call that turns the event loop
    /// (h.held_for_its_time): the call runs one turn, whatever time it was given.
    loaded,
};

const refresh_frame = "<!doctype html><body><iframe id=frame srcdoc=\"<meta http-equiv=refresh content='600; url=about:blank'>\"></iframe></body>";

/// Whether the refresh that `document`'s pragma asks for waits: the document has completely loaded, and the
/// timer is armed.
fn refreshWaits(document: *runtime.Instance) bool {
    const state = dom.document_state.Registry.get(document) orelse return false;
    const refresh = state.declarative_refresh orelse return false;
    return refresh.timer != null;
}

/// The document of the page's frame.
fn frameDocument(page_document: *runtime.Instance) !*runtime.Instance {
    const frame = (try interfaces.Document.call_getElementById(page_document, runtime.DOMString.initInterned("frame"))) orelse return error.NoFrame;
    return (try interfaces.HTMLIFrameElement.get_contentDocument(frame)) orelse return error.NoFrameDocument;
}

fn exercise(comptime where: Where, comptime machine: Machine) !void {
    const html = switch (where) {
        .page => "<!doctype html><meta http-equiv=\"refresh\" content=\"600; url=about:blank\"><body></body>",
        .page_inserted, .parsed_document => "<!doctype html><body></body>",
        .frame, .removed_frame, .removed_frame_then_turn, .removed_frame_document_kept => refresh_frame,
    };
    const page = try h.Page.open(html, "http://127.0.0.1:65533/start");
    defer page.close();
    if (machine == .loaded) page.browser.run_probe.before_first_turn = h.held_for_its_time;
    // The document completely loads: the refresh's wait starts then.
    try page.turn(50);
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    switch (where) {
        .page => try testing.expect(refreshWaits(document)),
        .page_inserted, .parsed_document => try testing.expect(!refreshWaits(document)),
        .frame, .removed_frame, .removed_frame_then_turn, .removed_frame_document_kept => try testing.expect(refreshWaits(try frameDocument(document))),
    }
    switch (where) {
        .page, .frame => {},
        .page_inserted => {
            try page.run(
                \\const meta = document.createElement('meta');
                \\meta.httpEquiv = 'refresh';
                \\meta.content = '600; url=about:blank';
                \\document.head.appendChild(meta);
            );
            // The document has loaded: the wait starts at once.
            try testing.expect(refreshWaits(document));
        },
        .parsed_document => try page.run(
            \\globalThis.parsed = new DOMParser().parseFromString("<meta http-equiv=refresh content='600; url=about:blank'>", 'text/html');
            \\new DOMParser().parseFromString("<meta http-equiv=refresh content='600; url=about:blank'>", 'text/html');
        ),
        .removed_frame, .removed_frame_then_turn => {
            try page.run("document.querySelector('iframe').remove();");
            if (where == .removed_frame_then_turn) try page.turn(30);
        },
        .removed_frame_document_kept => {
            try page.run(
                \\globalThis.kept = document.querySelector('iframe').contentDocument;
                \\if (!kept.querySelector('meta')) throw new Error('the frame document has no pragma');
                \\document.querySelector('iframe').remove();
            );
            try page.turn(30);
        },
    }
}

fn check(comptime where: Where) !void {
    try checkOn(where, .quiet);
}

fn checkOn(comptime where: Where, comptime machine: Machine) !void {
    try h.onFreshThread(struct {
        fn body() !void {
            try exercise(where, machine);
        }
    }.body);
}

test "a declarative refresh waiting at the Browser's end: the page's document" {
    try check(.page);
}

test "a declarative refresh waiting at the Browser's end: a pragma inserted after the load" {
    try check(.page_inserted);
}

test "a declarative refresh waiting at the Browser's end: a frame's document" {
    try check(.frame);
}

test "a declarative refresh waiting when its frame is removed, then the Browser ends" {
    try check(.removed_frame);
}

test "a declarative refresh waiting when its frame is removed, the loop turns, then the Browser ends" {
    try check(.removed_frame_then_turn);
}

test "a declarative refresh waiting when its frame is removed and script keeps its document" {
    try check(.removed_frame_document_kept);
}

test "a refresh pragma in a document with no browsing context is freed with the document" {
    try check(.parsed_document);
}

test "a declarative refresh waiting at the Browser's end, or its frame's, on a loaded machine (GitHub #1414)" {
    inline for (comptime std.enums.values(Where)) |where| {
        errdefer std.debug.print("the refresh of: {t}\n", .{where});
        try checkOn(where, .loaded);
    }
}

test "a declarative refresh that comes due navigates its frame" {
    try h.onFreshThread(struct {
        fn body() !void {
            const page = try h.Page.open(
                "<!doctype html><body><iframe srcdoc=\"<meta http-equiv=refresh content='0; url=about:blank#refreshed'>\"></iframe></body>",
                "http://127.0.0.1:65533/start",
            );
            defer page.close();
            try page.run(
                \\globalThis.state = 'pending';
                \\globalThis.poll = setInterval(() => {
                \\  const href = document.querySelector('iframe').contentWindow.location.href;
                \\  if (href === 'about:blank#refreshed') { state = 'refreshed'; clearInterval(poll); }
                \\}, 5);
            );
            try page.waitForState("refreshed");
        }
    }.body);
}

fn timerEndsFirst(comptime machine: Machine) !void {
    // Shown with a timer that ends first - what a document script still holds meets at the Browser's end,
    // where the trees only wrappers held are freed after the event loop: the plain form left the record to
    // a document whose end then cleared a timer that was gone - on a real timer manager, a call into freed
    // memory.
    try h.onFreshThread(struct {
        fn body() !void {
            var timer: h.EndingTimer = .{};
            const page = try h.Page.open("<!doctype html><body></body>", "http://127.0.0.1:65533/start");
            {
                errdefer page.close();
                if (machine == .loaded) page.browser.run_probe.before_first_turn = h.held_for_its_time;
                // The document completely loads: a pragma inserted now starts its wait at once.
                try page.turn(50);
                const realm = try page.realm();
                const saved = realm.timer;
                realm.timer = timer.interface();
                defer realm.timer = saved;
                try page.run(
                    \\const meta = document.createElement('meta');
                    \\meta.httpEquiv = 'refresh';
                    \\meta.content = '600; url=about:blank';
                    \\document.head.appendChild(meta);
                );
            }
            try h.endTimerThenBrowser(page, &timer, 1);
        }
    }.body);
}

test "a declarative refresh whose timer ends before its document: the timer's end frees its data" {
    try timerEndsFirst(.quiet);
}

test "a declarative refresh whose timer ends before its document, on a loaded machine (GitHub #1414)" {
    try timerEndsFirst(.loaded);
}
