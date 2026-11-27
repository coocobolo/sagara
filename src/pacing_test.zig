//! Unit tests for `Pacing`, `Pacing.Effects`, `Pacing.FrameLatch`, and
//! `Pacing.PeriodicTimer`. Pure timing logic — needs no window or GL context.

const std = @import("std");
const Pacing = @import("Pacing.zig");
const FrameLatch = Pacing.FrameLatch;
const PeriodicTimer = Pacing.PeriodicTimer;

/// Feeds `latch` `count` frames `gap_ns` apart, each drawn the moment it
/// was due, on a display refreshing every `refresh_ns`: the swap waits for
/// the next vblank after it starts.
fn runFrames(latch: *FrameLatch, start_ns: u64, gap_ns: u64, refresh_ns: u64, count: usize) void {
    var enter = start_ns;
    for (0..count) |_| {
        const vblank = (enter / refresh_ns + 1) * refresh_ns;
        latch.observe(enter, vblank, 300_000);
        enter += gap_ns;
    }
}

test "FrameLatch: starts at the monitor's refresh rate, or 60 Hz" {
    try std.testing.expectEqual(@as(u64, 1_000_000_000 / 60), FrameLatch.init(60).period_ns);
    try std.testing.expectEqual(@as(u64, 1_000_000_000 / 144), FrameLatch.init(144).period_ns);
    try std.testing.expectEqual(@as(u64, 1_000_000_000 / 60), FrameLatch.init(null).period_ns);
}

test "FrameLatch: a wrong starting period corrects itself after two agreeing swaps" {
    // Seeded for 165 Hz while the window refreshes at 60 Hz.
    var latch: FrameLatch = .init(165);
    const real: u64 = 16_666_667;
    var t: u64 = 100_000_000;
    // Each swap blocks 10 ms and returns at a 60 Hz vblank.
    for (0..3) |_| {
        latch.observe(t - 10_000_000, t, 300_000);
        t += real;
    }
    try std.testing.expect(latch.period_ns > 16_000_000 and latch.period_ns < 17_300_000);
}

test "FrameLatch: frames at typing pace are not refresh samples" {
    // Key repeat every 33 ms on a 60 Hz and on a 165 Hz display, and a
    // key every 65 ms: the gaps are whole numbers of refreshes, alike
    // enough to pass for a period.
    const cases = [_]struct { hz: u32, gap_ns: u64 }{
        .{ .hz = 60, .gap_ns = 33_000_000 },
        .{ .hz = 165, .gap_ns = 33_000_000 },
        .{ .hz = 165, .gap_ns = 65_000_000 },
        .{ .hz = 60, .gap_ns = 65_000_000 },
    };
    for (cases) |case| {
        var latch: FrameLatch = .init(case.hz);
        const start = latch.period_ns;
        // Starts 1 ms after a vblank, so every swap waits a trusted time.
        runFrames(&latch, start * 10 + 1_000_000, case.gap_ns, start, 200);
        try std.testing.expectEqual(start, latch.period_ns);
        try std.testing.expectEqual(@as(u64, 0), latch.candidate_ns);
    }
}

test "FrameLatch: frames drawn every refresh keep the period" {
    var latch: FrameLatch = .init(165);
    const refresh: u64 = 1_000_000_000 / 165;
    runFrames(&latch, refresh * 10 + 1_000_000, refresh, refresh, 200);
    try std.testing.expect(latch.period_ns > refresh - refresh / 10 and latch.period_ns < refresh + refresh / 10);
}

test "FrameLatch: back-to-back frames correct a start that was too slow" {
    // Seeded for 60 Hz while the window refreshes at 165 Hz.
    var latch: FrameLatch = .init(60);
    const refresh: u64 = 1_000_000_000 / 165;
    runFrames(&latch, refresh * 10 + 1_000_000, refresh, refresh, 4);
    try std.testing.expect(latch.period_ns > refresh - refresh / 10 and latch.period_ns < refresh + refresh / 10);
}

test "FrameLatch: no run of swaps takes the period past 50 ms" {
    var latch: FrameLatch = .init(60);
    // The worst a swap can report: each one starts right at the last
    // vblank and waits a little longer than the one before.
    var t: u64 = 1_000_000_000;
    var wait: u64 = 17_000_000;
    for (0..400) |_| {
        latch.observe(t, t + wait, 300_000);
        t += wait;
        wait = @min(wait + wait / 3, FrameLatch.max_period_ns);
        try std.testing.expect(latch.period_ns <= FrameLatch.max_period_ns);
        try std.testing.expect(latch.period_ns >= FrameLatch.min_period_ns);
    }
}

test "FrameLatch: one missed vblank does not change the period" {
    var latch: FrameLatch = .init(60);
    const p = latch.period_ns;
    latch.observe(98_000_000, 100_000_000, 300_000);
    // Two refreshes later: a missed vblank.
    latch.observe(131_000_000, 133_333_334, 300_000);
    try std.testing.expectEqual(p, latch.period_ns);
    // The next swap is one refresh on: still the same period.
    latch.observe(148_000_000, 150_000_000, 300_000);
    try std.testing.expect(latch.period_ns > p - 200_000 and latch.period_ns < p + 200_000);
}

test "FrameLatch: no known vblank draws immediately" {
    const latch: FrameLatch = .{};
    try std.testing.expectEqual(@as(u64, 0), latch.sleepNs(1_000_000));
    try std.testing.expectEqual(false, latch.pending(1_000_000));
}

test "FrameLatch: a vblank left over from an idle gap draws immediately" {
    const latch: FrameLatch = .{
        .period_ns = 6_000_000,
        .next_vblank_ns = 20_000_000,
    };
    try std.testing.expectEqual(false, latch.pending(1_000_000));
    try std.testing.expectEqual(@as(u64, 0), latch.sleepNs(1_000_000));
}

test "FrameLatch: a vblank inside two refreshes sleeps" {
    const latch: FrameLatch = .{
        .period_ns = 6_000_000,
        .margin_ns = 1_500_000,
        .render_ns = 500_000,
        .next_vblank_ns = 9_000_000,
    };
    // 8 ms ahead is more than one period and less than two.
    try std.testing.expectEqual(true, latch.pending(1_000_000));
    try std.testing.expectEqual(@as(u64, 6_000_000), latch.sleepNs(1_000_000));
}

test "FrameLatch: sleep leaves the margin and the last render before vblank" {
    const latch: FrameLatch = .{
        .period_ns = 6_000_000,
        .margin_ns = 1_500_000,
        .render_ns = 1_000_000,
        .next_vblank_ns = 8_000_000,
    };
    try std.testing.expectEqual(true, latch.pending(3_000_000));
    try std.testing.expectEqual(@as(u64, 2_500_000), latch.sleepNs(3_000_000));
    try std.testing.expectEqual(@as(u64, 0), latch.sleepNs(6_000_000));
}

test "FrameLatch: a swap that waited anchors the next vblank" {
    var latch: FrameLatch = .{ .period_ns = 6_000_000 };
    latch.observe(1_000_000, 7_000_000, 300_000);
    try std.testing.expectEqual(@as(u64, 13_000_000), latch.next_vblank_ns);
    try std.testing.expectEqual(false, latch.used_prediction);
}

test "FrameLatch: a swap that did not wait forgets the vblank" {
    var latch: FrameLatch = .{
        .period_ns = 6_000_000,
        .next_vblank_ns = 10_000_000,
        .used_prediction = true,
    };
    latch.observe(10_000_000, 10_040_000, 300_000);
    try std.testing.expectEqual(@as(u64, 0), latch.next_vblank_ns);
    try std.testing.expectEqual(@as(i64, -500_000), latch.shift_ns);
    try std.testing.expectEqual(false, latch.used_prediction);
    // The following block reanchors, and the missed aim draws earlier.
    latch.observe(10_100_000, 16_100_000, 300_000);
    try std.testing.expectEqual(@as(u64, 21_600_000), latch.next_vblank_ns);
}

test "FrameLatch: a long block after a prediction draws later next time" {
    var latch: FrameLatch = .{
        .period_ns = 6_000_000,
        .margin_ns = 1_500_000,
        .last_vblank_ns = 1_000_000,
        .used_prediction = true,
    };
    // Block is 5 ms, 3.5 ms past the margin. One step is capped at 0.2 ms.
    latch.observe(2_000_000, 7_000_000, 300_000);
    try std.testing.expectEqual(@as(i64, 200_000), latch.shift_ns);
    try std.testing.expectEqual(@as(u64, 13_200_000), latch.next_vblank_ns);
}

test "FrameLatch: the refresh period follows the gap between vblanks" {
    var latch: FrameLatch = .{ .period_ns = 6_000_000, .last_vblank_ns = 1_000_000 };
    latch.observe(2_000_000, 7_060_606, 300_000);
    try std.testing.expectEqual((6_000_000 * 7 + 6_060_606) / 8, latch.period_ns);
}

test "PeriodicTimer: counts whole periods and keeps the remainder" {
    var timer: PeriodicTimer = .{ .period_ms = 500 };
    try std.testing.expectEqual(0, timer.tick(499));
    try std.testing.expectEqual(1, timer.remaining());
    try std.testing.expectEqual(3, timer.tick(1001));
    try std.testing.expectEqual(500, timer.remaining());
}

test "PeriodicTimer: a zero period never fires and sets no deadline" {
    var timer: PeriodicTimer = .{ .period_ms = 0 };
    try std.testing.expectEqual(0, timer.tick(1000));
    try std.testing.expectEqual(std.math.maxInt(u64), timer.remaining());
}

test "PeriodicTimer: any period works, not only the defaults" {
    var timer: PeriodicTimer = .{ .period_ms = 333 };
    try std.testing.expectEqual(3, timer.tick(1000));
    try std.testing.expectEqual(332, timer.remaining());
}

test "PeriodicTimer.setPeriod: shrinking period clamps elapsed_ms without underflow" {
    var timer: PeriodicTimer = .{ .period_ms = 1000 };
    try std.testing.expectEqual(@as(u64, 0), timer.tick(850));
    try std.testing.expectEqual(@as(u64, 150), timer.remaining());

    timer.setPeriod(200);
    try std.testing.expectEqual(@as(u64, 50), timer.elapsed_ms);
    try std.testing.expectEqual(@as(u64, 150), timer.remaining());

    timer.setPeriod(0);
    try std.testing.expectEqual(@as(u64, 0), timer.elapsed_ms);
    try std.testing.expectEqual(std.math.maxInt(u64), timer.remaining());
}

test "Pacing.Effects: 1-byte bitset and invalidation mark/consume" {
    try std.testing.expectEqual(@as(usize, 1), @sizeOf(Pacing.Effects));

    const zero_ts: std.Io.Clock.Timestamp = .{ .raw = .fromNanoseconds(0), .clock = .awake };
    var p: Pacing = .init(500, 250, 60, zero_ts);

    // Starts with redraw pending and renderer_dirty clear.
    try std.testing.expect(p.hasRedraw());
    try std.testing.expect(!p.hasRendererDirty());
    try std.testing.expect(p.consumeRedraw());
    try std.testing.expect(!p.hasRedraw());
    try std.testing.expect(!p.consumeRedraw());

    // Non-invalidation bits (e.g. quit) are not retained in pending.
    p.mark(.initMany(&.{ .renderer_dirty, .quit }));
    try std.testing.expect(!p.hasRedraw());
    try std.testing.expect(p.hasRendererDirty());
    try std.testing.expect(!p.pending.has(.quit));
    try std.testing.expect(p.consumeRendererDirty());
    try std.testing.expect(!p.hasRendererDirty());
}

test "Pacing.tick: toggles blink phases and requests redraw only on phase change" {
    const zero_ts: std.Io.Clock.Timestamp = .{ .raw = .fromNanoseconds(0), .clock = .awake };
    var p: Pacing = .init(500, 200, 60, zero_ts);

    try std.testing.expect(p.blink_on);
    try std.testing.expect(p.blink_rapid_on);

    // Sub-period step: no toggle, empty effects.
    try std.testing.expect(p.tick(100).isEmpty());
    try std.testing.expect(p.blink_on);
    try std.testing.expect(p.blink_rapid_on);

    // Rapid blink crosses 200 ms: toggles rapid phase and requests redraw.
    const rapid_fx = p.tick(100);
    try std.testing.expect(rapid_fx.eql(.of(.redraw)));
    try std.testing.expect(p.blink_on);
    try std.testing.expect(!p.blink_rapid_on);

    // Even number of rapid periods (400 ms = 2 * 200 ms) does not toggle rapid,
    // while normal blink crosses 500 ms (200 + 400 = 600 ms -> 1 period) and toggles.
    const normal_fx = p.tick(400);
    try std.testing.expect(normal_fx.eql(.of(.redraw)));
    try std.testing.expect(!p.blink_on);
    try std.testing.expect(!p.blink_rapid_on);
}

test "Pacing.nextWakeMs: picks minimum deadline and caps at 8 ms when redraw is pending" {
    const zero_ts: std.Io.Clock.Timestamp = .{ .raw = .fromNanoseconds(0), .clock = .awake };
    var p: Pacing = .init(500, 250, 60, zero_ts);

    // Initial redraw pending caps wake at 8 ms.
    try std.testing.expectEqual(@as(u64, 8), p.nextWakeMs(1000));
    // Unless caller deadline is already shorter than 8 ms.
    try std.testing.expectEqual(@as(u64, 3), p.nextWakeMs(3));

    _ = p.consumeRedraw();
    // With redraw clear, picks min(blink=500, rapid=250, other).
    try std.testing.expectEqual(@as(u64, 250), p.nextWakeMs(1000));
    try std.testing.expectEqual(@as(u64, 120), p.nextWakeMs(120));

    // Disabling both blink timers defers entirely to other_ms.
    p.setBlinkPeriods(0, 0);
    try std.testing.expectEqual(@as(u64, 1000), p.nextWakeMs(1000));
}
