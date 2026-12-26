//! A page that asks for a motion sensor and finds the interface calls `start()`, and there was none (GitHub #1428). It hears now that there is no sensor, by an event
//! of the sensor's own: as Chrome 159 says it on a machine without one (wpt-results/lanes/parse2/evidence/real-members-sensors-chrome159.txt). Firefox 162 and
//! Safari 27.3 have none of the interfaces; the last four Chrome has behind a flag.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");

/// Sensors are for secure contexts alone.
const url = "https://sensors.test/";

const Page = struct {
    browser: *browser_mod.Browser,
    page: *browser_mod.Context,

    fn open() !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
        try loop_settle.settle(browser);
        return .{ .browser = browser, .page = page };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const said = try self.page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(expected, said);
    }
};

fn started() !void {
    const p = try Page.open();
    defer p.close();
    try p.page.runScript(
        \\globalThis.names = ['Accelerometer', 'LinearAccelerationSensor', 'GravitySensor', 'Gyroscope', 'AbsoluteOrientationSensor', 'RelativeOrientationSensor', 'Magnetometer', 'UncalibratedMagnetometer', 'AmbientLightSensor', 'ProximitySensor'];
        \\globalThis.seen = names.map((name) => {
        \\  const s = new globalThis[name]({ frequency: 60 }), list = [], state = () => [s.activated, s.hasReading, s.timestamp].join();
        \\  s.onerror = (e) => list.push(`${e.constructor.name} ${e.isTrusted} ${e.bubbles} ${e.error.constructor.name} ${e.error.name}: ${e.error.message}; ${state()}`);
        \\  s.onactivate = () => list.push('activate'), s.onreading = () => list.push('reading');
        \\  list.push(state(), String(s.start()), String(s.start()), state());
        \\  return list;
        \\});
    );
    // The page goes on before it hears of it.
    try p.expect("seen.map((list) => list.length).join()", "4,4,4,4,4,4,4,4,4,4");
    try loop_settle.settle(p.browser);
    try p.expect("[...new Set(seen.map((list) => list.join(' | ')))].join('\\n')", "false,false, | undefined | undefined | false,false, | SensorErrorEvent true false DOMException NotReadableError: Could not connect to a sensor; false,false,");
    // What the sensors read is not there.
    try p.expect("names.map((name) => { const s = new globalThis[name](); return ['x', 'y', 'z', 'xBias', 'quaternion', 'illuminance', 'distance', 'near'].map((key) => key in s ? s[key] : '-').join(); }).join(' ').replaceAll('-', '')", ",,,,,,, ,,,,,,, ,,,,,,, ,,,,,,, ,,,,,,, ,,,,,,, ,,,,,,, ,,,,,,, ,,,,,,, ,,,,,,,");
}

test "parse2_sensors: a sensor that is not there says so when it is started" {
    try helpers.onFreshThread(started);
}

fn stopped() !void {
    const p = try Page.open();
    defer p.close();
    try p.page.runScript(
        \\globalThis.log = [];
        \\globalThis.make = (name) => { const s = new Gyroscope(); s.onerror = () => log.push(name); s.start(); return s; };
        \\make('stopped').stop();
        \\{ const s = make('stopped and started'); s.stop(); s.start(); }
        \\globalThis.again = make('again');
        \\// Nothing but its start() keeps it.
        \\(() => { make('dropped'); })();
        \\TestUtils.gc();
    );
    try loop_settle.settle(p.browser);
    try p.expect("log.sort().join()", "again,dropped,stopped and started");
    try p.page.runScript("log.length = 0; again.start();");
    try loop_settle.settle(p.browser);
    try p.expect("log.join()", "again");
    // One whose page goes before it is told.
    try p.page.runScript("log.length = 0; const frame = document.body.appendChild(document.createElement('iframe')); { const s = new frame.contentWindow.Gyroscope(); s.onerror = () => log.push('frame'); s.start(); } frame.remove();");
    try loop_settle.settle(p.browser);
    try p.expect("log.join()", "");
}

test "parse2_sensors: a sensor that was stopped hears nothing, and one that nobody holds hears it still" {
    try helpers.onFreshThread(stopped);
}

fn refused() !void {
    const p = try Page.open();
    defer p.close();
    try p.page.runScript(
        \\globalThis.said = (f) => { try { return String(f()); } catch (e) { return e.name; } };
        \\globalThis.framed = (allow, name) => { const f = document.createElement('iframe'); f.allow = allow; document.body.append(f); const r = said(() => new f.contentWindow[name]()); f.remove(); return r; };
    );
    try p.expect("[() => new Sensor(), () => new Accelerometer({ frequency: NaN }), () => new Accelerometer({ referenceFrame: 'x' }), () => new Accelerometer({ frequency: -1, referenceFrame: 'screen' })].map(said).join()", "TypeError,TypeError,TypeError,[object Accelerometer]");
    try p.expect("[framed('', 'Accelerometer'), framed(\"accelerometer 'none'\", 'Accelerometer'), framed(\"accelerometer 'none'\", 'Gyroscope'), framed(\"gyroscope 'none'\", 'RelativeOrientationSensor'), framed(\"magnetometer 'none'\", 'AbsoluteOrientationSensor'), framed(\"ambient-light-sensor 'none'\", 'AmbientLightSensor')].join()", "[object Accelerometer],SecurityError,[object Gyroscope],SecurityError,SecurityError,SecurityError");
    try p.expect("(() => { try { const f = document.createElement('iframe'); f.allow = \"gyroscope 'none'\"; document.body.append(f); new f.contentWindow.Gyroscope(); } catch (e) { return e.message; } })()", "Failed to construct 'Gyroscope': The permissions policy of the document has no 'gyroscope'.");
    try p.expect("[new Float32Array(16), new Float64Array(16), new DOMMatrix(), new Float32Array(15), new Float64Array(15), [1]].map((matrix) => said(() => new AbsoluteOrientationSensor().populateMatrix(matrix))).join()", "NotReadableError,NotReadableError,NotReadableError,TypeError,TypeError,TypeError");
}

test "parse2_sensors: a document whose policy forbids a sensor cannot make one" {
    try helpers.onFreshThread(refused);
}
