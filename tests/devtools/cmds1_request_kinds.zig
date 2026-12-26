//! Every kind of request that a page can have its browser make (GitHub #1534), each to two addresses of one site: `/refused`, which stands for
//! one that the browser is to be kept away from, and `/allowed`. The site says which it was asked for.
//!
//! A kind asks for the refused address first, then in the same way for the other: a kind whose second request has come has made its first. So a
//! test waits for nothing but what comes, and a kind that Crane loses one day fails the test too.

const std = @import("std");
const events = @import("page_events.zig");

/// Of a page that is not navigated by it. `u` is the address to ask for.
const of_a_page =
    \\const abs = (u) => new URL(u, location).href, socket = (u) => new WebSocket(abs(u).replace('http', 'ws'));
    \\const blob = (text) => URL.createObjectURL(new Blob([text], { type: 'text/javascript' }));
    \\const put = (name, set, parent = document.body) => { const e = document.createElement(name); Object.assign(e, set); parent.append(e); return e; };
    \\const press = (set) => put('a', { textContent: 'x', ...set }).click();
    \\const frame = () => put('iframe', {}).contentWindow;
    \\const style = (textContent) => put('style', { textContent }, document.head);
    \\const service = (name, u) => navigator.serviceWorker.register(`/service.js?${name}=` + encodeURIComponent(u), { scope: `/${name}${u}` });
    \\globalThis.kinds = {
    \\  'fetch': (u) => fetch(u),
    \\  'post': (u) => fetch(u, { method: 'POST', body: 'x' }),
    \\  'preflight': (u) => fetch(abs(u).replace('127.0.0.1', 'localhost'), { headers: { 'x-a': '1' } }),
    \\  'keepalive': (u) => fetch(u, { keepalive: true }),
    \\  'later': (u) => fetchLater(u, { activateAfter: 0 }),
    \\  'cache': (u) => caches.open('x').then(c => c.add(u)),
    \\  'beacon': (u) => navigator.sendBeacon(u, 'x'),
    \\  'xhr': (u) => { const x = new XMLHttpRequest; x.open('GET', u); x.send(); },
    \\  'xhr-sync': (u) => { const x = new XMLHttpRequest; x.open('GET', u, false); x.send(); },
    \\  'events': (u) => new EventSource(u),
    \\  'socket': socket,
    \\  'image': (u) => { new Image().src = u; },
    \\  'srcset': (u) => put('img', { srcset: u + ' 1x' }),
    \\  'input': (u) => put('input', { type: 'image', src: u }),
    \\  'svg-image': (u) => { document.body.insertAdjacentHTML('beforeend', `<svg><image href="${u}"/></svg>`); },
    \\  'svg-use': (u) => { document.body.insertAdjacentHTML('beforeend', `<svg><use href="${u}#x"/></svg>`); },
    \\  'video': (u) => put('video', { src: u }),
    \\  'audio': (u) => new Audio(u).load(),
    \\  'poster': (u) => put('video', { poster: u }),
    \\  'track': (u) => { put('track', { src: u, default: true }, put('video', {})).track.mode = 'showing'; },
    \\  'icon': (u) => put('link', { rel: 'icon', href: u }, document.head),
    \\  'script': (u) => put('script', { src: u }),
    \\  'module': (u) => put('script', { type: 'module', src: u }),
    \\  'module-import': (u) => put('script', { type: 'module', src: blob(`import '${abs(u)}'`) }),
    \\  'dynamic-import': (u) => import(u),
    \\  'json-import': (u) => import(u, { with: { type: 'json' } }),
    \\  'audio-worklet': (u) => new AudioContext().audioWorklet.addModule(u),
    \\  'sheet': (u) => put('link', { rel: 'stylesheet', href: u }, document.head),
    \\  'css-import': (u) => style(`@import '${u}';`),
    \\  'background': (u) => put('p', {}).style.background = `url(${u})`,
    \\  'font-face': (u) => new FontFace('F', `url(${abs(u)})`).load(),
    \\  'css-font': (u) => { const name = 'F' + u[1]; style(`@font-face { font-family: ${name}; src: url(${u}) }`); put('p', { textContent: 'x' }).style.fontFamily = name; },
    \\  'mask': (u) => { put('p', { textContent: 'x' }).style.maskImage = `url(${u})`; },
    \\  'filter': (u) => { put('p', { textContent: 'x' }).style.filter = `url(${u}#x)`; },
    \\  'preload': (u) => put('link', { rel: 'preload', as: 'image', href: u }, document.head),
    \\  'prefetch': (u) => put('link', { rel: 'prefetch', href: u }, document.head),
    \\  'modulepreload': (u) => put('link', { rel: 'modulepreload', href: u }, document.head),
    \\  'ping': (u) => press({ href: '#', ping: u }),
    \\  'download': (u) => press({ href: u, download: 'x' }),
    \\  'frame': (u) => put('iframe', { src: u }),
    \\  'object': (u) => put('object', { data: u }),
    \\  'embed': (u) => put('embed', { src: u }),
    \\  'frame-location': (u) => { frame().location = u; },
    \\  'frame-refresh': (u) => put('iframe', { srcdoc: `<meta http-equiv=refresh content="0;url=${abs(u)}">` }),
    \\  'frame-link': (u) => { frame().name = 'f' + u; press({ href: u, target: 'f' + u }); },
    \\  'frame-fetch': (u) => frame().fetch(abs(u)),
    \\  'frame-socket': (u) => new (frame().WebSocket)(abs(u).replace('http', 'ws')),
    \\  'worker': (u) => new Worker(u),
    \\  'worker-fetch': (u) => new Worker(blob(`fetch('${abs(u)}')`)),
    \\  'worker-import': (u) => new Worker(blob(`importScripts('${abs(u)}')`)),
    \\  'worker-socket': (u) => new Worker(blob(`new WebSocket('${abs(u).replace('http', 'ws')}')`)),
    \\  'worker-worker': (u) => new Worker('/outer.js?u=' + encodeURIComponent(u)),
    \\  'shared': (u) => new SharedWorker(u),
    \\  'shared-fetch': (u) => new SharedWorker(blob(`fetch('${abs(u)}')`)),
    \\  'shared-socket': (u) => new SharedWorker(blob(`new WebSocket('${abs(u).replace('http', 'ws')}')`)),
    \\  'service': (u) => navigator.serviceWorker.register(u, { scope: '/service' + u }),
    \\  'service-fetch': (u) => service('fetch', u),
    \\  'service-import': (u) => service('import', u),
    \\  'service-socket': (u) => service('socket', u),
    \\  // A redirect, and a report of what a policy refused, go where the server says.
    \\  'redirect': (u) => fetch('/redirects' + u.replace('?', '-')),
    \\  'report-uri': (u) => put('iframe', { src: '/report-uri' + u.replace('?', '-') }),
    \\  'report-to': (u) => put('iframe', { src: '/report-to' + u.replace('?', '-') }),
    \\  'open': (u) => { open(u); },
    \\  'open-noopener': (u) => { open(u, '', 'noopener'); },
    \\  'open-link': (u) => press({ href: u, target: '_blank' }),
    \\  'open-form': (u) => put('form', { action: u, method: 'post', target: '_blank' }).submit(),
    \\  'open-redirect': (u) => { open('/redirects' + u.replace('?', '-')); },
    \\};
;

/// The page makes them all.
pub const start = of_a_page ++
    \\
    \\for (const [kind, ask] of Object.entries(kinds)) for (const where of ['/refused', '/allowed'])
    \\  try { Promise.resolve(ask(where + '?' + kind)).catch(() => {}); } catch { }
    \\Object.keys(kinds).length;
;

/// Of a page's own navigations, one page each.
pub const navigations = [_]struct { []const u8, []const u8 }{
    .{ "location", "location.href = '$'" },
    .{ "link", "Object.assign(document.body.appendChild(document.createElement('a')), { href: '$', textContent: 'x' }).click()" },
    .{ "form", "Object.assign(document.body.appendChild(document.createElement('form')), { action: '$', method: 'post' }).submit()" },
    .{ "refresh", "document.head.append(Object.assign(document.createElement('meta'), { httpEquiv: 'refresh', content: '0;url=$' }))" },
};

/// Its kinds' names, in their order.
pub const names = names: {
    @setEvalBranchQuota(100_000);
    var all: []const []const u8 = &.{};
    var lines = std.mem.splitScalar(u8, of_a_page, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "  '")) {
        all = all ++ .{line[3..std.mem.indexOfScalarPos(u8, line, 3, '\'').?]};
    };
    break :names all;
};

const outer = "new Worker(new URL(new URL(location).searchParams.get('u'), location))";
const service =
    \\const [kind, u] = [...new URL(location).searchParams][0], at = new URL(u, location).href;
    \\if (kind === 'fetch') fetch(at).catch(() => {});
    \\if (kind === 'socket') new WebSocket(at.replace('http', 'ws'));
    \\if (kind === 'import') try { importScripts(at); } catch { }
;

fn reports(comptime to: []const u8) [4]events.Page {
    const refuses = "<!doctype html><title>reports</title><img src=/nothing.png>";
    return .{
        .{ "/redirects/" ++ to ++ "-redirect", "", "Location: /" ++ to ++ "?redirect\r\n" },
        .{ "/redirects/" ++ to ++ "-open-redirect", "", "Location: /" ++ to ++ "?open-redirect\r\n" },
        .{ "/report-uri/" ++ to ++ "-report-uri", refuses, "Content-Security-Policy: img-src 'none'; report-uri /" ++ to ++ "?report-uri\r\n" },
        .{ "/report-to/" ++ to ++ "-report-to", refuses, "Content-Security-Policy: img-src 'none'; report-to here\r\nReporting-Endpoints: here=\"/" ++ to ++ "?report-to\"\r\n" },
    };
}

pub const pages = [_]events.Page{
    .{ "/start", "<!doctype html><title>start</title><p>start", "" },
    .{ "/refused", "<!doctype html><title>refused</title>", "" },
    .{ "/allowed", "<!doctype html><title>allowed</title>", "" },
    .{ "/outer.js", outer, "" },
    .{ "/service.js", service, "Service-Worker-Allowed: /\r\n" },
} ++ reports("refused") ++ reports("allowed");

/// What a site of `pages` was asked for so far.
pub const Asked = struct {
    site: *events.Site,
    arena: std.mem.Allocator,
    lines: std.ArrayList([]const u8) = .empty,

    /// The first of `kinds` whose second request has not come, if one has not.
    pub fn missing(self: *Asked, kinds: []const []const u8) !?[]const u8 {
        var new = std.mem.tokenizeScalar(u8, try self.site.takeAsked(self.arena), '\n');
        while (new.next()) |line| try self.lines.append(self.arena, line[0 .. std.mem.indexOfScalar(u8, line, ' ') orelse line.len]);
        next: for (kinds) |kind| {
            for (self.lines.items) |line| if (std.mem.startsWith(u8, line, "/allowed?") and std.mem.eql(u8, line["/allowed?".len..], kind)) continue :next;
            return kind;
        }
        return null;
    }

    /// None of those that have come is for `/refused`.
    pub fn expectNoneThrough(self: *const Asked) !void {
        var through = false;
        for (self.lines.items) |line| if (std.mem.startsWith(u8, line, "/refused")) {
            std.debug.print("the site was asked for {s}\n", .{line});
            through = true;
        };
        if (through) return error.LetThrough;
    }
};
