//! Implementation for PerformancePaintTiming interface
//!
//! Spec: https://w3c.github.io/paint-timing/#sec-PerformancePaintTiming
//!
//! An entry has no constructor: "report paint timing" makes it (dom.paint_timing). It has nothing beside what a PerformanceEntry has, and its
//! PaintTimingMixin reads its startTime (dom.performance_timeline `paintTimesOf`).

const interfaces = @import("interfaces");
const PerformancePaintTiming = interfaces.PerformancePaintTiming;

pub const State = PerformancePaintTiming.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data. None.
pub const InternalState = struct {};
