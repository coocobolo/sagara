const std = @import("std");
const testing = std.testing;

const Overlay = @import("Overlay.zig");
const Wellbeing = @import("root.zig").Wellbeing;

test "wellbeing.Overlay: mode resolution honors enabled opt-out, trigger, and focus" {
    const default_policy: Overlay.Policy = .{};

    // Default (enabled = true, all_triggers = true): locking breaks show on every window;
    // non-locking reminders open only on the focused window and persist if focus leaves.
    try testing.expectEqual(Overlay.Mode.ascii_lock, Overlay.resolveMode(true, true, true, false, false, false, false, default_policy));
    try testing.expectEqual(Overlay.Mode.ascii_reminder, Overlay.resolveMode(true, false, true, true, false, true, false, default_policy));
    try testing.expectEqual(Overlay.Mode.none, Overlay.resolveMode(true, false, true, true, false, false, false, default_policy));
    try testing.expectEqual(Overlay.Mode.ascii_reminder, Overlay.resolveMode(true, false, true, true, false, false, true, default_policy));
    try testing.expectEqual(Overlay.Mode.ascii_reminder, Overlay.resolveMode(true, false, true, false, true, false, false, default_policy));
    try testing.expectEqual(Overlay.Mode.none, Overlay.resolveMode(true, false, true, false, false, true, false, default_policy));

    // Opt-out (enabled = false): locking falls back to centered card, reminders stay toasts.
    const opt_out: Overlay.Policy = .{ .enabled = false, .all_triggers = true };
    try testing.expectEqual(Overlay.Mode.card_lock, Overlay.resolveMode(true, true, true, false, false, false, false, opt_out));
    try testing.expectEqual(Overlay.Mode.none, Overlay.resolveMode(true, false, true, true, true, true, false, opt_out));

    // lock_only (all_triggers = false): locking shows ASCII, non-locking reminders stay toasts.
    const lock_only: Overlay.Policy = .{ .enabled = true, .all_triggers = false };
    try testing.expectEqual(Overlay.Mode.ascii_lock, Overlay.resolveMode(true, true, true, false, false, false, false, lock_only));
    try testing.expectEqual(Overlay.Mode.none, Overlay.resolveMode(true, false, true, true, true, true, false, lock_only));
}

test "wellbeing.Overlay: focus break animation activates in focused window and stays dismissed until next break" {
    var overlay: Overlay = .{};

    // Entering a short break while focused opens the break overlay.
    overlay.syncFocusPhase(.task, true, true);
    try testing.expectEqual(Overlay.BreakOverlay.idle, overlay.break_overlay);
    overlay.syncFocusPhase(.short_break, true, true);
    try testing.expectEqual(Overlay.BreakOverlay.active, overlay.break_overlay);

    // Losing focus after opening keeps it active.
    overlay.syncFocusPhase(.short_break, true, false);
    try testing.expectEqual(Overlay.BreakOverlay.active, overlay.break_overlay);

    // Dismissing keeps it dismissed for the rest of the break.
    overlay.break_overlay = .dismissed;
    overlay.syncFocusPhase(.short_break, true, true);
    try testing.expectEqual(Overlay.BreakOverlay.dismissed, overlay.break_overlay);

    // Returning to task and entering long_break re-arms it in the focused window only.
    overlay.syncFocusPhase(.task, true, true);
    try testing.expectEqual(Overlay.BreakOverlay.idle, overlay.break_overlay);
    overlay.syncFocusPhase(.long_break, true, false);
    try testing.expectEqual(Overlay.BreakOverlay.dismissed, overlay.break_overlay);
    overlay.syncFocusPhase(.task, true, true);
    overlay.syncFocusPhase(.long_break, true, true);
    try testing.expectEqual(Overlay.BreakOverlay.active, overlay.break_overlay);
}

test "wellbeing.Overlay: frame pacing, minimized pause, and reduced motion freeze" {
    var overlay: Overlay = .{};

    // Inactive: no wakeups, no redraw.
    try testing.expectEqual(@as(?u64, null), overlay.wakeMs(false, true, true, 20));
    try testing.expect(!overlay.tick(50, false, true, true, 20));

    // Active & visible (focused or unfocused) at 20 fps (50 ms interval): first tick triggers redraw.
    try testing.expect(overlay.tick(10, true, true, true, 20));
    overlay.drawn_last = true;
    try testing.expectEqual(@as(?u64, 40), overlay.wakeMs(true, true, true, 20));
    try testing.expect(!overlay.tick(20, true, true, true, 20));
    try testing.expect(overlay.tick(20, true, true, true, 20));

    // Minimized (not visible): pauses animation wakeups and redraws.
    try testing.expectEqual(@as(?u64, null), overlay.wakeMs(true, false, true, 20));
    try testing.expect(!overlay.tick(100, true, false, true, 20));

    // Reduced motion (animate = false): resets clock to static frame 0 and asks for no wakeups.
    try testing.expectEqual(@as(?u64, null), overlay.wakeMs(true, true, false, 20));
    try testing.expect(overlay.tick(100, true, true, false, 20));
    try testing.expectEqual(@as(u64, 0), overlay.time_ms);
    try testing.expect(!overlay.tick(100, true, true, false, 20));

    // Deactivating after drawing requests one final redraw to clear the last frame.
    try testing.expect(overlay.tick(16, false, true, true, 20));
}

test "wellbeing.Overlay: progress computes clamped break and reminder ratios" {
    var overlay: Overlay = .{};
    var wb = Wellbeing.init(.{});

    // Idle: 0.
    try testing.expectEqual(@as(f32, 0.0), overlay.progress(&wb));

    // Active timed reminder: 15s remaining out of 20s -> 0.25.
    overlay.alert_total_s = 20;
    wb.current_alert = .{ .kind = .eyesight, .remaining_s = 15 };
    try testing.expectApproxEqAbs(@as(f32, 0.25), overlay.progress(&wb), 1e-6);

    // Focus short break takes precedence: 150s remaining out of 300s -> 0.5.
    wb.focus_state.phase = .short_break;
    wb.focus_state.option.short_break_ms = 300_000;
    wb.focus_state.remaining_ms = 150_000;
    try testing.expectApproxEqAbs(@as(f32, 0.5), overlay.progress(&wb), 1e-6);
}
