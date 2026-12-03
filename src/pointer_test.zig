//! Unit tests for `Pointer`, `Pointer.Visibility`, `Pointer.resolveShape`,
//! scroll accumulation, click classification, and grid hit-testing.

const std = @import("std");

const Pointer = @import("Pointer.zig");
const Selection = @import("Selection.zig");
const Window = @import("platform/Window.zig");
const Event = @import("platform/Event.zig");

const Visibility = Pointer.Visibility;

test "Pointer.Visibility: typing while unfocused or in a modal does not hide" {
    const typing_only: Visibility.Rules = .{ .mode = .on_typing, .timeout_ms = null };
    var vis: Visibility = .shown;
    try std.testing.expect(!vis.onTyping(typing_only, .{ .focused = false, .modal_active = false }));
    try std.testing.expect(!vis.onTyping(typing_only, .{ .focused = true, .modal_active = true }));
    try std.testing.expect(vis.isVisible());
}

test "Pointer.Visibility: typing auto-hide, idle timeout, and modal/focus restore" {
    const testing = std.testing;
    const Rules = Visibility.Rules;
    const State = Visibility.State;

    const typing_idle: Rules = .{ .mode = .on_typing, .timeout_ms = 3000 };
    const typing_only: Rules = .{ .mode = .on_typing };
    const never_off: Rules = .{ .mode = .never };

    const active: State = .{ .focused = true, .modal_active = false };
    const unfocused: State = .{ .focused = false, .modal_active = false };
    const modal: State = .{ .focused = true, .modal_active = true };

    var vis: Visibility = .shown;
    try testing.expect(vis.isVisible());
    try testing.expectEqual(@as(usize, 8), @sizeOf(Visibility));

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

test "Pointer.resolveShape: kit overlays, modals, scrollbar, links and mouse reporting" {
    const testing = std.testing;
    try testing.expectEqual(Window.PointerShape.hand, Pointer.resolveShape(.hand, false, false, false, false, false));
    try testing.expectEqual(Window.PointerShape.arrow, Pointer.resolveShape(.arrow, false, false, false, false, false));
    try testing.expectEqual(Window.PointerShape.text, Pointer.resolveShape(.text, true, true, true, false, false));
    try testing.expectEqual(Window.PointerShape.arrow, Pointer.resolveShape(null, true, false, false, false, false));
    try testing.expectEqual(Window.PointerShape.arrow, Pointer.resolveShape(null, false, true, false, false, false));
    try testing.expectEqual(Window.PointerShape.arrow, Pointer.resolveShape(null, false, false, true, false, false));
    try testing.expectEqual(Window.PointerShape.text, Pointer.resolveShape(null, false, false, true, true, false));
    try testing.expectEqual(Window.PointerShape.text, Pointer.resolveShape(null, false, false, false, false, false));
    // A link keeps the hand over mouse reporting, but not over a modal or scrollbar.
    try testing.expectEqual(Window.PointerShape.hand, Pointer.resolveShape(null, false, false, true, false, true));
    try testing.expectEqual(Window.PointerShape.arrow, Pointer.resolveShape(null, true, false, false, false, true));
    try testing.expectEqual(Window.PointerShape.arrow, Pointer.resolveShape(null, false, true, false, false, true));
}

test "Pointer.gridLayout and cellPosAt: inner padding scales, shrinks on tiny windows, and offsets hit-testing" {
    const testing = std.testing;
    try testing.expectEqual(@as(u16, 0), Pointer.scaledPaddingPx(0, 1.5));
    try testing.expectEqual(@as(u16, 15), Pointer.scaledPaddingPx(12, 1.25));
    try testing.expectEqual(@as(u16, 24), Pointer.scaledPaddingPx(12, 2.0));

    // Normal window: symmetric padding reduces available grid area and sets origin.
    const normal = Pointer.gridLayout(1000, 600, 10, 20, 20, 10, 0, 220, 200);
    try testing.expectEqual(@as(u16, 20), normal.origin_x);
    try testing.expectEqual(@as(u16, 10), normal.origin_y);
    try testing.expectEqual(@as(u16, 96), normal.cols);
    try testing.expectEqual(@as(u16, 29), normal.rows);

    // Asymmetric top inset (client-side chrome) shrinks usable height once,
    // not twice, and shifts origin_y down by top_inset + eff_y.
    const with_chrome = Pointer.gridLayout(1000, 600, 10, 20, 20, 10, 40, 220, 200);
    try testing.expectEqual(@as(u16, 20), with_chrome.origin_x);
    try testing.expectEqual(@as(u16, 50), with_chrome.origin_y);
    try testing.expectEqual(@as(u16, 96), with_chrome.cols);
    try testing.expectEqual(@as(u16, 27), with_chrome.rows);

    // Tiny window: padding clamps so at least 1x1 cell still fits.
    const tiny = Pointer.gridLayout(30, 40, 10, 20, 100, 100, 0, 220, 200);
    try testing.expectEqual(@as(u16, 10), tiny.origin_x);
    try testing.expectEqual(@as(u16, 10), tiny.origin_y);
    try testing.expectEqual(@as(u16, 1), tiny.cols);
    try testing.expectEqual(@as(u16, 1), tiny.rows);

    // Hit-testing clamps clicks in the left/top margin to (0, 0) and offsets interior cells.
    try testing.expectEqual(.{ @as(u16, 0), @as(u16, 0) }, Pointer.cellPosAt(5, 3, 20, 10, 10, 20, 220, 200));
    try testing.expectEqual(.{ @as(u16, 0), @as(u16, 0) }, Pointer.cellPosAt(25, 15, 20, 10, 10, 20, 220, 200));
    try testing.expectEqual(.{ @as(u16, 2), @as(u16, 3) }, Pointer.cellPosAt(45, 75, 20, 10, 10, 20, 220, 200));
}

test "Pointer.drainScrollSteps: preserves fractional remainder and resets on saturation or non-finite" {
    const testing = std.testing;
    const limit: i32 = std.math.maxInt(u16);

    var accum: f64 = 2.25;
    try testing.expectEqual(@as(i32, 2), Pointer.drainScrollSteps(&accum));
    try testing.expectApproxEqAbs(@as(f64, 0.25), accum, 1e-9);

    accum = 1e12;
    try testing.expectEqual(limit, Pointer.drainScrollSteps(&accum));
    try testing.expectEqual(@as(f64, 0), accum);

    accum = -1e12;
    try testing.expectEqual(-limit, Pointer.drainScrollSteps(&accum));
    try testing.expectEqual(@as(f64, 0), accum);

    accum = std.math.nan(f64);
    try testing.expectEqual(@as(i32, 0), Pointer.drainScrollSteps(&accum));
    try testing.expectEqual(@as(f64, 0), accum);

    accum = std.math.inf(f64);
    try testing.expectEqual(@as(i32, 0), Pointer.drainScrollSteps(&accum));
    try testing.expectEqual(@as(f64, 0), accum);
}

test "Pointer.cellPosAt: clamps non-finite and huge pointer coordinates" {
    const testing = std.testing;

    const inf_pos = Pointer.cellPosAt(std.math.inf(f32), 1e20, 0, 0, 10, 20, 80, 24);
    try testing.expectEqual(@as(u16, 79), inf_pos[0]);
    try testing.expectEqual(@as(u16, 23), inf_pos[1]);

    const nan_pos = Pointer.cellPosAt(std.math.nan(f32), -std.math.inf(f32), 0, 0, 10, 20, 80, 24);
    try testing.expectEqual(@as(u16, 0), nan_pos[0]);
    try testing.expectEqual(@as(u16, 0), nan_pos[1]);

    const zero_cell = Pointer.cellPosAt(100, 100, 0, 0, 0, 20, 80, 24);
    try testing.expectEqual(@as(u16, 0), zero_cell[0]);
    try testing.expectEqual(@as(u16, 0), zero_cell[1]);
}

test "Pointer.detectClickKind: counts single, double, triple click and resets on move or timeout" {
    const testing = std.testing;
    var p: Pointer = .{};

    try testing.expectEqual(Selection.Kind.character, p.detectClickKind(5, 10, 1000, 400, 0, 0, false));
    try testing.expectEqual(Selection.Kind.word, p.detectClickKind(5, 10, 1200, 400, 0, 0, false));
    try testing.expectEqual(Selection.Kind.line, p.detectClickKind(5, 10, 1400, 400, 0, 0, false));
    // Caps at triple-click.
    try testing.expectEqual(Selection.Kind.line, p.detectClickKind(5, 10, 1500, 400, 0, 0, false));
    // Alt overrides to block selection.
    try testing.expectEqual(Selection.Kind.block, p.detectClickKind(5, 10, 1600, 400, 0, 0, true));
    // Timeout resets to single click.
    try testing.expectEqual(Selection.Kind.character, p.detectClickKind(5, 10, 2500, 400, 0, 0, false));
    // Moving to a different cell resets to single click.
    try testing.expectEqual(Selection.Kind.character, p.detectClickKind(5, 11, 2600, 400, 0, 0, false));
}

test "Pointer.accumulateScroll: clears fractional remainder on direction reversal" {
    const testing = std.testing;
    var p: Pointer = .{};

    p.accumulateScroll(0.6, 1.0);
    try testing.expectEqual(@as(i32, 0), p.drainScroll());
    p.accumulateScroll(0.6, 1.0);
    try testing.expectEqual(@as(i32, 1), p.drainScroll());
    // Remainder is +0.2; reversing clears it before adding -0.5.
    p.accumulateScroll(-0.5, 1.0);
    try testing.expectApproxEqAbs(@as(f64, -0.5), p.scroll_accumulator_y, 1e-9);
}

test "Pointer.onMove and updateLinkHint: emit effects only on state change" {
    const testing = std.testing;
    var p: Pointer = .{};

    try testing.expect(p.onMove(0, 0).isEmpty());
    try testing.expect(p.onMove(10, 20).eql(.of(.pointer_visibility)));
    try testing.expect(p.onMove(10, 20).isEmpty());

    try testing.expect(p.updateLinkHint(0, false).isEmpty());
    try testing.expect(p.updateLinkHint(7, true).eql(.of(.redraw)));
    try testing.expect(p.updateLinkHint(7, true).isEmpty());
    try testing.expect(p.updateLinkHint(7, false).eql(.of(.redraw)));
}

test "Pointer: a modifier's own key event folds its transition into the held state" {
    const testing = std.testing;

    const ctrl_press: Event.KeyEvent = .{
        .window = undefined, // not read by modsAfterEvent
        .key = .left_control,
        .mods = .{ .ctrl = false },
        .action = .press,
    };
    try testing.expect(Pointer.modsAfterEvent(ctrl_press).ctrl);

    const ctrl_release: Event.KeyEvent = .{
        .window = undefined,
        .key = .right_control,
        .mods = .{ .ctrl = true },
        .action = .release,
    };
    try testing.expect(!Pointer.modsAfterEvent(ctrl_release).ctrl);

    const shift_press: Event.KeyEvent = .{
        .window = undefined,
        .key = .right_shift,
        .mods = .{ .shift = false },
        .action = .press,
    };
    try testing.expect(Pointer.modsAfterEvent(shift_press).shift);

    // A non-modifier event keeps the state the backend reported.
    const letter: Event.KeyEvent = .{
        .window = undefined,
        .key = .a,
        .mods = .{ .ctrl = true },
        .action = .press,
    };
    try testing.expect(Pointer.modsAfterEvent(letter).ctrl);
}

test "Pointer: updateMods stores the folded state and asks for one redraw" {
    const testing = std.testing;
    var pointer: Pointer = .{};

    const ctrl_press: Event.KeyEvent = .{
        .window = undefined,
        .key = .left_control,
        .mods = .{ .ctrl = false },
        .action = .press,
    };
    const first = pointer.updateMods(ctrl_press);
    try testing.expect(pointer.mods_down.ctrl);
    try testing.expect(first.has(.redraw));

    const second = pointer.updateMods(ctrl_press);
    try testing.expect(!second.has(.redraw));
}
