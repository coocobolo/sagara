//! App-level state machines and pointer-shape resolution. These types are
//! pure, so the tests need no window or GL context.

const std = @import("std");

const App = @import("App.zig");
const Config = @import("config/Config.zig");
const Window = @import("platform/Window.zig");
const Blur = @import("renderer/root.zig").Blur;
const Cursor = @import("renderer/Cursor.zig");

const PeriodicTimer = App.PeriodicTimer;
const PointerVisibility = App.PointerVisibility;
const resolvePointerShape = App.resolvePointerShape;

test "PointerVisibility: typing while unfocused or in a modal does not hide" {
    const typing_only: PointerVisibility.Rules = .{ .mode = .on_typing, .timeout_ms = null };
    var vis: PointerVisibility = .{ .visible = .{} };
    try std.testing.expect(!vis.onTyping(typing_only, .{ .focused = false, .modal_active = false }));
    try std.testing.expect(!vis.onTyping(typing_only, .{ .focused = true, .modal_active = true }));
    try std.testing.expect(vis.isVisible());
}

test "PointerVisibility: typing auto-hide, idle timeout, and modal/focus restore" {
    const testing = std.testing;
    const Rules = PointerVisibility.Rules;
    const State = PointerVisibility.State;

    const typing_idle: Rules = .{ .mode = .on_typing, .timeout_ms = 3000 };
    const typing_only: Rules = .{ .mode = .on_typing };
    const never_off: Rules = .{ .mode = .never };

    const active: State = .{ .focused = true, .modal_active = false };
    const unfocused: State = .{ .focused = false, .modal_active = false };
    const modal: State = .{ .focused = true, .modal_active = true };

    var vis: PointerVisibility = .{ .visible = .{} };
    try testing.expect(vis.isVisible());
    try testing.expectEqual(@as(usize, 16), @sizeOf(PointerVisibility));
    try testing.expectEqual(@as(usize, 56), @sizeOf(Blur.SceneKey));
    try testing.expectEqual(@as(usize, 8), @sizeOf(Window));

    // `never` keeps the pointer visible when typing.
    try testing.expect(!vis.onTyping(never_off, active));
    try testing.expect(vis.isVisible());

    // `on_typing` hides a visible pointer once, and is a no-op while hidden.
    try testing.expect(vis.onTyping(typing_idle, active));
    try testing.expect(!vis.isVisible());
    try testing.expect(!vis.onTyping(typing_idle, active));
    try testing.expectEqual(std.math.maxInt(u64), vis.wakeMs(typing_idle, active));

    // Moving or clicking restores visibility and resets idle time.
    try testing.expect(vis.show());
    try testing.expect(vis.isVisible());
    try testing.expect(!vis.show());

    // Idle timeout accumulates only while focused without a modal overlay.
    try testing.expectEqual(@as(u64, 3000), vis.wakeMs(typing_idle, active));
    try testing.expect(!vis.tick(1200, typing_idle, active));
    try testing.expect(vis.isVisible());
    try testing.expectEqual(@as(u64, 1800), vis.wakeMs(typing_idle, active));

    // Reaching the idle timeout hides the pointer.
    try testing.expect(vis.tick(1800, typing_idle, active));
    try testing.expect(!vis.isVisible());

    // Losing focus or opening a modal unhides a hidden pointer.
    try testing.expect(vis.tick(0, typing_idle, unfocused));
    try testing.expect(vis.isVisible());
    try testing.expect(vis.onTyping(typing_idle, active));
    try testing.expect(vis.tick(0, typing_only, modal));
    try testing.expect(vis.isVisible());

    // Disabling both `mouse_auto_hide` and `mouse_idle_timeout` unhides a hidden pointer.
    try testing.expect(vis.onTyping(typing_only, active));
    try testing.expect(vis.tick(0, never_off, active));
    try testing.expect(vis.isVisible());
}

test "resolvePointerShape: kit overlays, modals, scrollbar, links and mouse reporting" {
    const testing = std.testing;
    try testing.expectEqual(Window.PointerShape.hand, resolvePointerShape(.hand, false, false, false, false, false));
    try testing.expectEqual(Window.PointerShape.arrow, resolvePointerShape(.arrow, false, false, false, false, false));
    try testing.expectEqual(Window.PointerShape.text, resolvePointerShape(.text, true, true, true, false, false));
    try testing.expectEqual(Window.PointerShape.arrow, resolvePointerShape(null, true, false, false, false, false));
    try testing.expectEqual(Window.PointerShape.arrow, resolvePointerShape(null, false, true, false, false, false));
    try testing.expectEqual(Window.PointerShape.arrow, resolvePointerShape(null, false, false, true, false, false));
    try testing.expectEqual(Window.PointerShape.text, resolvePointerShape(null, false, false, true, true, false));
    try testing.expectEqual(Window.PointerShape.text, resolvePointerShape(null, false, false, false, false, false));
    // A link keeps the hand over mouse reporting, but not over a modal or scrollbar.
    try testing.expectEqual(Window.PointerShape.hand, resolvePointerShape(null, false, false, true, false, true));
    try testing.expectEqual(Window.PointerShape.arrow, resolvePointerShape(null, true, false, false, false, true));
    try testing.expectEqual(Window.PointerShape.arrow, resolvePointerShape(null, false, true, false, false, true));
}

test "PeriodicTimer.setPeriod: shrinking period clamps elapsed_ms without underflow" {
    const testing = std.testing;
    var timer: PeriodicTimer = .{ .period_ms = 1000 };
    try testing.expectEqual(@as(u64, 0), timer.tick(850));
    try testing.expectEqual(@as(u64, 150), timer.remaining());

    timer.setPeriod(200);
    try testing.expectEqual(@as(u64, 50), timer.elapsed_ms);
    try testing.expectEqual(@as(u64, 150), timer.remaining());

    timer.setPeriod(0);
    try testing.expectEqual(@as(u64, 0), timer.elapsed_ms);
    try testing.expectEqual(std.math.maxInt(u64), timer.remaining());
}

test "gridLayout and cellPosAt: inner padding scales, shrinks on tiny windows, and offsets hit-testing" {
    const testing = std.testing;
    try testing.expectEqual(@as(u16, 0), App.scaledPaddingPx(0, 1.5));
    try testing.expectEqual(@as(u16, 15), App.scaledPaddingPx(12, 1.25));
    try testing.expectEqual(@as(u16, 24), App.scaledPaddingPx(12, 2.0));

    // Normal window: symmetric padding reduces available grid area and sets origin.
    const normal = App.gridLayout(1000, 600, 10, 20, 20, 10, 220, 200);
    try testing.expectEqual(@as(u16, 20), normal.origin_x);
    try testing.expectEqual(@as(u16, 10), normal.origin_y);
    try testing.expectEqual(@as(u16, 96), normal.cols);
    try testing.expectEqual(@as(u16, 29), normal.rows);

    // Tiny window: padding clamps so at least 1x1 cell still fits.
    const tiny = App.gridLayout(30, 40, 10, 20, 100, 100, 220, 200);
    try testing.expectEqual(@as(u16, 10), tiny.origin_x);
    try testing.expectEqual(@as(u16, 10), tiny.origin_y);
    try testing.expectEqual(@as(u16, 1), tiny.cols);
    try testing.expectEqual(@as(u16, 1), tiny.rows);

    // Hit-testing clamps clicks in the left/top margin to (0, 0) and offsets interior cells.
    try testing.expectEqual(.{ @as(u16, 0), @as(u16, 0) }, App.cellPosAt(5, 3, 20, 10, 10, 20, 220, 200));
    try testing.expectEqual(.{ @as(u16, 0), @as(u16, 0) }, App.cellPosAt(25, 15, 20, 10, 10, 20, 220, 200));
    try testing.expectEqual(.{ @as(u16, 2), @as(u16, 3) }, App.cellPosAt(45, 75, 20, 10, 10, 20, 220, 200));
}

test "production Frame: URL snapshot size and alignment" {
    const testing = std.testing;
    try testing.expectEqual(@as(usize, 36520), @sizeOf(App.FrameType));
    try testing.expectEqual(@as(usize, 8), @alignOf(App.FrameType));
}

test "App: drainScrollSteps preserves fractional remainder and resets on saturation or non-finite" {
    const testing = std.testing;
    const limit: i32 = std.math.maxInt(u16);

    var accum: f64 = 2.25;
    try testing.expectEqual(@as(i32, 2), App.drainScrollSteps(&accum));
    try testing.expectApproxEqAbs(@as(f64, 0.25), accum, 1e-9);

    accum = 1e12;
    try testing.expectEqual(limit, App.drainScrollSteps(&accum));
    try testing.expectEqual(@as(f64, 0), accum);

    accum = -1e12;
    try testing.expectEqual(-limit, App.drainScrollSteps(&accum));
    try testing.expectEqual(@as(f64, 0), accum);

    accum = std.math.nan(f64);
    try testing.expectEqual(@as(i32, 0), App.drainScrollSteps(&accum));
    try testing.expectEqual(@as(f64, 0), accum);

    accum = std.math.inf(f64);
    try testing.expectEqual(@as(i32, 0), App.drainScrollSteps(&accum));
    try testing.expectEqual(@as(f64, 0), accum);
}

test "App: cellPosAt clamps non-finite and huge pointer coordinates" {
    const testing = std.testing;

    const inf_pos = App.cellPosAt(std.math.inf(f32), 1e20, 0, 0, 10, 20, 80, 24);
    try testing.expectEqual(@as(u16, 79), inf_pos[0]);
    try testing.expectEqual(@as(u16, 23), inf_pos[1]);

    const nan_pos = App.cellPosAt(std.math.nan(f32), -std.math.inf(f32), 0, 0, 10, 20, 80, 24);
    try testing.expectEqual(@as(u16, 0), nan_pos[0]);
    try testing.expectEqual(@as(u16, 0), nan_pos[1]);

    const zero_cell = App.cellPosAt(100, 100, 0, 0, 0, 20, 80, 24);
    try testing.expectEqual(@as(u16, 0), zero_cell[0]);
    try testing.expectEqual(@as(u16, 0), zero_cell[1]);
}

test "App: isValidContentScale rejects zero, negative, and non-finite scales" {
    const testing = std.testing;
    try testing.expect(App.isValidContentScale(1.0));
    try testing.expect(App.isValidContentScale(2.0));
    try testing.expect(!App.isValidContentScale(0.0));
    try testing.expect(!App.isValidContentScale(-1.5));
    try testing.expect(!App.isValidContentScale(std.math.nan(f32)));
    try testing.expect(!App.isValidContentScale(std.math.inf(f32)));
}
