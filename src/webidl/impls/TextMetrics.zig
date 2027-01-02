//! Implementation for TextMetrics interface
//!
//! HTML 4.12.5.1.12: what measureText() of a 2D context found out (html.canvas_text), a number for each member.

const std = @import("std");
const canvas_text = @import("html").canvas_text;
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const TextMetrics = interfaces.TextMetrics;

pub const State = TextMetrics.State;

pub const InternalState = canvas_text.Metrics;

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, _: anytype) !void {
    canvas_text.Own.createFor(Made, instance).* = .{};
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    if (canvas_text.Own.get(instance)) |own| own.deinit();
    canvas_text.Own.remove(instance);
}

fn figures(instance: *runtime.Instance) !*const InternalState {
    return canvas_text.Own.get(instance) orelse error.InvalidStateError;
}

pub fn get_width(instance: *runtime.Instance) anyerror!f64 {
    return (try figures(instance)).width;
}

pub fn get_actualBoundingBoxLeft(instance: *runtime.Instance) anyerror!f64 {
    return (try canvas_text.withInk(instance)).actualBoundingBoxLeft;
}

pub fn get_actualBoundingBoxRight(instance: *runtime.Instance) anyerror!f64 {
    return (try canvas_text.withInk(instance)).actualBoundingBoxRight;
}

pub fn get_fontBoundingBoxAscent(instance: *runtime.Instance) anyerror!f64 {
    return (try figures(instance)).fontBoundingBoxAscent;
}

pub fn get_fontBoundingBoxDescent(instance: *runtime.Instance) anyerror!f64 {
    return (try figures(instance)).fontBoundingBoxDescent;
}

pub fn get_actualBoundingBoxAscent(instance: *runtime.Instance) anyerror!f64 {
    return (try canvas_text.withInk(instance)).actualBoundingBoxAscent;
}

pub fn get_actualBoundingBoxDescent(instance: *runtime.Instance) anyerror!f64 {
    return (try canvas_text.withInk(instance)).actualBoundingBoxDescent;
}

pub fn get_emHeightAscent(instance: *runtime.Instance) anyerror!f64 {
    return (try figures(instance)).emHeightAscent;
}

pub fn get_emHeightDescent(instance: *runtime.Instance) anyerror!f64 {
    return (try figures(instance)).emHeightDescent;
}

pub fn get_hangingBaseline(instance: *runtime.Instance) anyerror!f64 {
    return (try figures(instance)).hangingBaseline;
}

pub fn get_alphabeticBaseline(instance: *runtime.Instance) anyerror!f64 {
    return (try figures(instance)).alphabeticBaseline;
}

pub fn get_ideographicBaseline(instance: *runtime.Instance) anyerror!f64 {
    return (try figures(instance)).ideographicBaseline;
}
