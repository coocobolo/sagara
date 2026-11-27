//! Frame pacing, vblank prediction, blink timers, and redraw invalidation.
//! Pure timing and flag state: owns no I/O, platform handles, or GL state.

const std = @import("std");
const IntegerSet = @import("flag_set.zig").IntegerSet;

const Pacing = @This();

/// Monotonic awake-clock timestamp of the last event-loop iteration, in ns.
last_frame_ns: u64,
/// Draws a due frame just before vblank. Idle turns leave it unused.
latch: FrameLatch = .{},
blink: PeriodicTimer,
blink_rapid: PeriodicTimer,
pending: Effects = .of(.redraw),
blink_on: bool = true,
blink_rapid_on: bool = true,
/// This draw was aimed at `latch.next_vblank_ns`. Cleared once the swap is
/// observed, including when the frame had nothing dirty to swap.
used_prediction: bool = false,

comptime {
    std.debug.assert(@sizeOf(Effects) == 1);
    std.debug.assert(@sizeOf(PeriodicTimer) == 8);
    std.debug.assert(@sizeOf(FrameLatch) == 32);
    std.debug.assert(@sizeOf(Pacing) == 64);
}

/// Bitset flags describing invalidation and side effects requested during an
/// event-loop turn.
pub const EffectBits = packed struct(u8) {
    redraw: bool = false,
    renderer_dirty: bool = false,
    pointer_shape: bool = false,
    pointer_visibility: bool = false,
    quit: bool = false,
    recheck_clipboard: bool = false,
    _pad: u2 = 0,
};

/// Packed 1-byte bitset of `EffectBits`.
pub const Effects = IntegerSet(EffectBits);

const invalidation_mask: Effects = .initMany(&.{ .redraw, .renderer_dirty });

/// Counts whole `period_ms` periods as time passes. A period of 0
/// disables the timer: it never fires and sets no deadline.
pub const PeriodicTimer = struct {
    period_ms: u32,
    elapsed_ms: u32 = 0,

    /// Adds `dt_ms` and returns how many periods ended.
    pub fn tick(self: *PeriodicTimer, dt_ms: u64) u64 {
        if (self.period_ms == 0) return 0;
        const period: u64 = self.period_ms;
        const total = @as(u64, self.elapsed_ms) +| dt_ms;
        self.elapsed_ms = @intCast(total % period);
        return total / period;
    }

    /// Milliseconds until the current period ends, or the largest u64
    /// when the timer is disabled.
    pub fn remaining(self: *const PeriodicTimer) u64 {
        if (self.period_ms == 0) return std.math.maxInt(u64);
        return self.period_ms - self.elapsed_ms;
    }

    /// Updates `period_ms`, clamping `elapsed_ms` so `remaining` never underflows.
    pub fn setPeriod(self: *PeriodicTimer, period_ms: u32) void {
        self.period_ms = period_ms;
        if (period_ms == 0) {
            self.elapsed_ms = 0;
        } else if (self.elapsed_ms >= period_ms) {
            self.elapsed_ms %= period_ms;
        }
    }
};

/// Picks the moment to draw so `swapBuffers` blocks for about `margin_ns`
/// instead of a whole refresh. `next_vblank_ns == 0` means the next vblank
/// is not known: startup, an idle gap, or a swap that did not wait.
pub const FrameLatch = struct {
    /// Awake-clock time of the next vblank, or 0 when it is not known.
    next_vblank_ns: u64 = 0,
    /// Last swap return that waited for a vblank, or 0.
    last_vblank_ns: u64 = 0,
    /// Nanoseconds between refreshes. Starts at the monitor's rate (`init`)
    /// and follows the gap between two swaps that waited for consecutive
    /// vblanks (`observe`).
    period_ns: u32 = 1_000_000_000 / fallback_hz,
    /// Recent build and draw time, kept so the wait ends early enough to
    /// finish the frame inside the margin.
    render_ns: u32 = 300_000,
    /// A gap outside the range around `period_ns` (2-50 ms), kept until a
    /// second one agrees with it; then it replaces the period. 0 when none.
    /// Lets a wrong start (the window is not on the primary monitor, or
    /// moved) correct itself.
    candidate_ns: u32 = 0,
    /// Added to the vblank estimated from the last blocking swap. Positive
    /// draws later. A swap that returns without waiting drives this down,
    /// and the next frame is drawn at once so its block can reanchor.
    shift_ns: i32 = 0,

    /// Used when the monitor's refresh rate is unknown.
    const fallback_hz = 60;
    /// How long the swap should still block after the draw is submitted.
    pub const margin_ns: u32 = 1_500_000;
    /// Refresh periods considered real: 500 Hz to 20 Hz.
    pub const min_period_ns: u32 = 2_000_000;
    pub const max_period_ns: u32 = 50_000_000;

    /// A latch for a display refreshing at `refresh_hz`, or at 60 Hz when
    /// that is unknown. The period adapts to the measured swaps either way.
    pub fn init(refresh_hz: ?u32) FrameLatch {
        const hz: u32 = @max(refresh_hz orelse fallback_hz, 1);
        return .{ .period_ns = 1_000_000_000 / hz };
    }

    fn leadNs(self: *const FrameLatch) u64 {
        return @as(u64, margin_ns) + self.render_ns;
    }

    /// The stored vblank is still the upcoming refresh. Two periods covers
    /// a late aim. A longer gap is an idle stretch, and sleeping toward it
    /// would delay a key.
    pub fn pending(self: *const FrameLatch, now_ns: u64) bool {
        const vb = self.next_vblank_ns;
        if (vb == 0 or now_ns >= vb) return false;
        return vb - now_ns <= @as(u64, self.period_ns) * 2;
    }

    /// Nanoseconds to sleep before drawing. Zero means draw now: the vblank
    /// is unknown, already inside the lead, or left over from an idle gap.
    pub fn sleepNs(self: *const FrameLatch, now_ns: u64) u64 {
        if (!self.pending(now_ns)) return 0;
        const until_vb = self.next_vblank_ns - now_ns;
        const lead = self.leadNs();
        if (until_vb <= lead) return 0;
        return until_vb - lead;
    }

    /// `render_ns` is the build and draw that just finished, before the swap.
    /// `predicted` is true when this draw was aimed at `next_vblank_ns`.
    /// A swap that returns without waiting is not a vblank sample.
    pub fn observe(
        self: *FrameLatch,
        swap_enter_ns: u64,
        swap_return_ns: u64,
        render_ns: u64,
        predicted: bool,
    ) void {
        if (swap_return_ns < swap_enter_ns) return;
        const block = swap_return_ns - swap_enter_ns;

        if (render_ns > 0 and render_ns < 20_000_000) {
            const smoothed: u32 = @intCast((@as(u64, self.render_ns) * 3 + render_ns) / 4);
            self.render_ns = @max(smoothed, 200_000);
        }

        // A real wait is longer than a scheduling hiccup. However long it
        // was, it ended at a vblank, so it anchors the next one; bounding it
        // by the current period would lock out a period that started wrong.
        const trusted = block >= 400_000 and block <= max_period_ns;
        if (!trusted) {
            // Aim was past the vblank. Drop it and draw the next frame
            // immediately: that swap blocks for a refresh and reanchors.
            // Shifting earlier keeps the following aim on the safe side.
            if (predicted and block < 400_000) self.bump(-500_000);
            self.next_vblank_ns = 0;
            return;
        }

        // The gap since the last vblank is a sample of the period only when
        // no vblank passed in between. A swap never waits longer than one
        // refresh, so a swap that waited at least as long as the time that
        // went by before it started within one refresh of that vblank, and
        // ended at the very next one. Frames drawn at typing pace fail this:
        // their gaps are several refreshes and must not be learned.
        if (self.last_vblank_ns != 0 and swap_enter_ns >= self.last_vblank_ns) {
            const idle = swap_enter_ns - self.last_vblank_ns;
            if (idle <= block) self.samplePeriod(idle + block);
        }
        self.last_vblank_ns = swap_return_ns;

        if (predicted and block > @as(u64, margin_ns) + 300_000) {
            const extra = block - margin_ns;
            self.bump(@intCast(@min(extra / 2, 200_000)));
        } else if (predicted and margin_ns > block +| 300_000) {
            const deficit = margin_ns - block;
            self.bump(-@as(i32, @intCast(@min(deficit / 2, 200_000))));
        }
        self.arm(swap_return_ns);
    }

    /// Folds `gap`, the time between two consecutive vblanks, into
    /// `period_ns`. Half to one and a half periods refines the average.
    /// Anything else between 2 and 50 ms means the period is wrong (or the
    /// swap stalled): it becomes the period only when the next such gap
    /// agrees within 10%. The period never leaves 2 to 50 ms.
    fn samplePeriod(self: *FrameLatch, gap: u64) void {
        const period: u64 = self.period_ns;
        if (gap >= period / 2 and gap <= period + period / 2) {
            self.period_ns = @intCast(std.math.clamp((period * 7 + gap) / 8, min_period_ns, max_period_ns));
            self.candidate_ns = 0;
            return;
        }
        if (gap < min_period_ns or gap > max_period_ns) return;
        const g: u32 = @intCast(gap);
        const prev = self.candidate_ns;
        if (prev != 0 and @max(g, prev) - @min(g, prev) <= prev / 10) {
            self.period_ns = @intCast((@as(u64, g) + prev) / 2);
            self.candidate_ns = 0;
        } else {
            self.candidate_ns = g;
        }
    }

    /// Moves `shift_ns` and keeps it inside three milliseconds. A larger
    /// step walks the aim past the vblank; the swap then stops blocking.
    fn bump(self: *FrameLatch, delta_ns: i32) void {
        self.shift_ns = std.math.clamp(self.shift_ns +| delta_ns, -3_000_000, 3_000_000);
    }

    fn arm(self: *FrameLatch, swap_return_ns: u64) void {
        const base = swap_return_ns +| self.period_ns;
        if (self.shift_ns >= 0) {
            self.next_vblank_ns = base +| @as(u64, @intCast(self.shift_ns));
        } else {
            self.next_vblank_ns = base -| @as(u64, @intCast(-self.shift_ns));
        }
    }
};

/// Initializes frame pacing with the configured blink intervals, monitor
/// refresh rate (or 60 Hz fallback), and current monotonic awake-clock time in ns.
pub fn init(
    blink_ms: u32,
    blink_rapid_ms: u32,
    refresh_hz: ?u32,
    now_ns: u64,
) Pacing {
    return .{
        .last_frame_ns = now_ns,
        .latch = .init(refresh_hz),
        .blink = .{ .period_ms = blink_ms },
        .blink_rapid = .{ .period_ms = blink_rapid_ms },
    };
}

/// Advances the monotonic frame clock to `now_ns` and returns elapsed milliseconds.
pub fn advanceClock(self: *Pacing, now_ns: u64) u64 {
    const dt_ns = now_ns -| self.last_frame_ns;
    self.last_frame_ns = now_ns;
    return dt_ns / std.time.ns_per_ms;
}

/// Records pending redraw/renderer-dirty invalidation bits from `effects`.
pub fn mark(self: *Pacing, effects: Effects) void {
    self.pending.setUnion(effects.intersectWith(invalidation_mask));
}

/// Advances blink timers by `dt_ms` and returns `.of(.redraw)` when either
/// blink phase toggled, or `.empty` otherwise.
pub fn tick(self: *Pacing, dt_ms: u64) Effects {
    var changed = false;

    if ((self.blink.tick(dt_ms) & 1) != 0) {
        self.blink_on = !self.blink_on;
        changed = true;
    }

    if ((self.blink_rapid.tick(dt_ms) & 1) != 0) {
        self.blink_rapid_on = !self.blink_rapid_on;
        changed = true;
    }

    return if (changed) .of(.redraw) else .empty;
}

/// Updates both normal and rapid blink intervals (e.g. after a config reload).
pub fn setBlinkPeriods(self: *Pacing, blink_ms: u32, blink_rapid_ms: u32) void {
    self.blink.setPeriod(blink_ms);
    self.blink_rapid.setPeriod(blink_rapid_ms);
}

/// Records whether the upcoming frame wait is aimed at a predicted vblank.
pub fn beginWait(self: *Pacing, now_ns: u64) void {
    self.used_prediction = self.latch.pending(now_ns);
}

/// Returns nanoseconds to sleep before drawing the next frame (0 means draw now).
pub fn sleepNs(self: *const Pacing, now_ns: u64) u64 {
    return self.latch.sleepNs(now_ns);
}

/// Feeds the completed swap's timestamps and render duration back into the vblank latch.
pub fn observeSwap(self: *Pacing, enter_ns: u64, return_ns: u64, render_ns: u64) void {
    const predicted = self.used_prediction;
    self.used_prediction = false;
    self.latch.observe(enter_ns, return_ns, render_ns, predicted);
}

/// Clears the active prediction flag when a scheduled frame had nothing dirty to swap.
pub fn cancelPrediction(self: *Pacing) void {
    self.used_prediction = false;
}

/// Returns true when a redraw is pending.
pub fn hasRedraw(self: *const Pacing) bool {
    return self.pending.has(.redraw);
}

/// Returns whether a redraw was pending and clears the `.redraw` flag.
pub fn consumeRedraw(self: *Pacing) bool {
    const had = self.pending.has(.redraw);
    self.pending.remove(.redraw);
    return had;
}

/// Returns true when renderer-side state (effects, scrollbar hover, config) requires a repaint.
pub fn hasRendererDirty(self: *const Pacing) bool {
    return self.pending.has(.renderer_dirty);
}

/// Returns whether renderer state was dirty and clears the `.renderer_dirty` flag.
pub fn consumeRendererDirty(self: *Pacing) bool {
    const had = self.pending.has(.renderer_dirty);
    self.pending.remove(.renderer_dirty);
    return had;
}

/// Returns the next event-loop wake deadline in ms, combining blink timers,
/// `other_ms`, and an 8 ms cap when a redraw is pending.
pub fn nextWakeMs(self: *const Pacing, other_ms: u64) u64 {
    var ms = @min(
        self.blink.remaining(),
        @min(self.blink_rapid.remaining(), other_ms),
    );
    if (self.pending.has(.redraw)) ms = @min(ms, 8);
    return ms;
}
