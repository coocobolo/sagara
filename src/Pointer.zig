//! Pointer visibility, shape resolution, click counting, hyperlink hover,
//! scrollbar drag, scroll accumulation, and terminal grid hit-testing.
//! Pure input/geometry state: owns no GL state, window handles, or I/O.

const std = @import("std");

const Config = @import("config/Config.zig");
const Hyperlink = @import("config/hyperlink.zig").Hyperlink;
const Modifiers = @import("input/key.zig").Modifiers;
const Tree = @import("kit/Tree.zig");
const Pacing = @import("Pacing.zig");
const PlatformEvents = @import("platform/Event.zig");
const Window = @import("platform/Window.zig");
const saturate = @import("saturate.zig");
const Selection = @import("Selection.zig");
const term = @import("term/term.zig");

const HeldButtons = term.HeldButtons;
const MouseButton = term.MouseButton;

const Pointer = @This();

last_click_pos: Selection.Position = .empty,
last_click_ms: f64 = 0,
scroll_accumulator_y: f64 = 0,
visibility: Visibility = .shown,
x: f32 = 0,
y: f32 = 0,
scrollbar_drag_offset_y: f32 = 0,
/// Cell of the last button or motion report, so motion is reported once
/// per cell.
report_col: u16 = 0,
report_row: u16 = 0,
/// Last resolved hover state, so a change in link or modifier repaints the
/// tooltip without waiting for another event.
link_hint_id: u16 = 0,
/// Pending Ctrl+click on a link: only opened if release lands on the same cell.
pending_link: PendingLink = .none,
held: HeldButtons = .{},
/// Modifier state from key events, used for the link tooltip. The platform
/// key query is not reliable on every backend; an event's own modifiers are.
mods_down: Modifiers = .{},
click_count: u2 = 0,
link_hint_visible: bool = false,
scrollbar_dragging: bool = false,

comptime {
    std.debug.assert(@sizeOf(Visibility) == 8);
    std.debug.assert(@sizeOf(Visibility.Rules) == 12);
    std.debug.assert(@sizeOf(PendingLink) == 6);
    std.debug.assert(@sizeOf(Pointer) == 72);
}

/// Terminal grid dimensions and top-left pixel origin after inner padding.
pub const GridLayout = struct {
    cols: u16,
    rows: u16,
    origin_x: u16,
    origin_y: u16,
};

/// Hyperlink cell armed on Ctrl+press and activated on matching release.
/// `id == 0` means no link is pending.
pub const PendingLink = struct {
    row: u16,
    col: u16,
    id: u16,

    /// Empty sentinel representing no armed hyperlink click.
    pub const none: PendingLink = .{ .row = 0, .col = 0, .id = 0 };

    /// Returns true when a hyperlink click is armed.
    pub fn isActive(self: PendingLink) bool {
        return self.id != 0;
    }
};

/// Pointer visibility state machine for typing auto-hide and idle timeout.
pub const Visibility = union(enum) {
    visible: Visible,
    hidden,

    /// Default visible state with zero accumulated idle time.
    pub const shown: Visibility = .{ .visible = .{} };

    /// Payload while the pointer is visible, tracking idle milliseconds (up to ~49.7 days).
    pub const Visible = struct {
        idle_ms: u32 = 0,
    };

    /// Configured auto-hide mode and optional idle timeout.
    pub const Rules = struct {
        mode: Config.Window.MouseAutoHide,
        timeout_ms: ?u32 = null,

        /// Hiding is fully disabled: the pointer never hides on its own.
        fn disabled(self: Rules) bool {
            return self.mode == .never and self.timeout_ms == null;
        }
    };

    /// Live window state. Changes every frame.
    pub const State = struct {
        focused: bool,
        modal_active: bool = false,

        fn suspended(self: State) bool {
            return !self.focused or self.modal_active;
        }
    };

    /// Sentinel wake deadline returned when no idle hide is scheduled.
    pub const default_wake_ms = std.math.maxInt(u64);

    /// Hides the pointer on keyboard input when `.on_typing` is active and not suspended.
    /// Returns true if visibility changed.
    pub fn onTyping(self: *Visibility, rules: Rules, window: State) bool {
        if (rules.mode != .on_typing or window.suspended()) return false;

        switch (self.*) {
            .hidden => return false,
            .visible => {
                self.* = .hidden;
                return true;
            },
        }
    }

    /// Ensures the pointer is visible and resets its idle counter.
    /// Returns true if visibility changed from hidden to visible.
    pub fn show(self: *Visibility) bool {
        switch (self.*) {
            .hidden => {
                self.* = .shown;
                return true;
            },
            .visible => |*v| {
                v.idle_ms = 0;
                return false;
            },
        }
    }

    /// Advances the idle timer by `dt_ms`, hiding on timeout or restoring when
    /// suspended/disabled. Returns true if visibility changed.
    pub fn tick(self: *Visibility, dt_ms: u64, rules: Rules, window: State) bool {
        const is_suspended = window.suspended();
        const is_disabled = rules.disabled();

        switch (self.*) {
            // Come back when auto-hide is paused, or when hiding is disabled.
            .hidden => {
                if (is_suspended or is_disabled) {
                    self.* = .shown;
                    return true;
                }
                return false;
            },
            .visible => |*v| {
                if (is_suspended) {
                    v.idle_ms = 0;
                    return false;
                }
                const limit = rules.timeout_ms orelse {
                    v.idle_ms = 0;
                    return false;
                };
                const dt_u32: u32 = @intCast(@min(dt_ms, std.math.maxInt(u32)));
                v.idle_ms +|= dt_u32;
                if (v.idle_ms >= limit) {
                    self.* = .hidden;
                    return true;
                }
                return false;
            },
        }
    }

    /// Milliseconds until the pointer should hide, or `default_wake_ms` if no timer is active.
    pub fn wakeMs(self: Visibility, rules: Rules, window: State) u64 {
        if (window.suspended()) return default_wake_ms;
        const limit: u64 = if (rules.timeout_ms) |t| t else default_wake_ms;
        return switch (self) {
            .hidden => std.math.maxInt(u64),
            .visible => |v| if (limit > v.idle_ms) limit - v.idle_ms else 1,
        };
    }

    /// Returns true when the pointer is currently visible.
    pub fn isVisible(self: Visibility) bool {
        return self == .visible;
    }
};

/// Returns true when the pointer is currently visible.
pub fn isVisible(self: *const Pointer) bool {
    return self.visibility.isVisible();
}

/// Restores pointer visibility and emits `.pointer_visibility` to sync the window.
pub fn show(self: *Pointer) Pacing.Effects {
    _ = self.visibility.show();
    return .of(.pointer_visibility);
}

/// Updates pointer coordinates and restores visibility when the pointer moved.
pub fn onMove(self: *Pointer, x: f64, y: f64) Pacing.Effects {
    const new_x: f32 = @floatCast(x);
    const new_y: f32 = @floatCast(y);
    const moved = new_x != self.x or new_y != self.y;
    self.x = new_x;
    self.y = new_y;
    if (moved) {
        _ = self.visibility.show();
        return .of(.pointer_visibility);
    }
    return .empty;
}

/// Applies typing auto-hide rules and emits `.pointer_visibility` if visibility changed.
pub fn onTyping(self: *Pointer, rules: Visibility.Rules, window: Visibility.State) Pacing.Effects {
    if (self.visibility.onTyping(rules, window)) return .of(.pointer_visibility);
    return .empty;
}

/// Advances pointer idle tracking and emits `.pointer_visibility` if visibility changed.
pub fn tickIdle(self: *Pointer, dt_ms: u64, rules: Visibility.Rules, window: Visibility.State) Pacing.Effects {
    if (self.visibility.tick(dt_ms, rules, window)) return .of(.pointer_visibility);
    return .empty;
}

/// Returns milliseconds until the next pointer idle hide event.
pub fn wakeMs(self: *const Pointer, rules: Visibility.Rules, window: Visibility.State) u64 {
    return self.visibility.wakeMs(rules, window);
}

/// A modifier's own key event carries the state before that event, so Ctrl
/// press reports ctrl = false. Fold the transition in to keep `mods_down`
/// aligned with what is actually held.
pub fn modsAfterEvent(event: PlatformEvents.KeyEvent) Modifiers {
    var mods = event.mods;
    if (!event.key.isModifier()) return mods;
    const down = event.action != .release;
    switch (event.key) {
        .left_shift, .right_shift => mods.shift = down,
        .left_control, .right_control => mods.ctrl = down,
        .left_alt, .right_alt => mods.alt = down,
        .left_super, .right_super => mods.super = down,
        else => {},
    }
    return mods;
}

/// Updates tracked modifier state from `event` and requests a redraw if it
/// changed.
pub fn updateMods(self: *Pointer, event: PlatformEvents.KeyEvent) Pacing.Effects {
    const mods = modsAfterEvent(event);
    const mods_bits: u8 = @bitCast(mods);
    if (mods_bits != @as(u8, @bitCast(self.mods_down))) {
        self.mods_down = mods;
        return .of(.redraw);
    }
    return .empty;
}

/// Clears tracked modifier state (e.g. when the window loses focus).
pub fn clearMods(self: *Pointer) void {
    self.mods_down = .{};
}

/// Whether the configured modifier for `show_targets` is down.
pub fn linkHintEnabled(self: *const Pointer, hyperlink: Hyperlink) bool {
    if (!hyperlink.enabled) return false;
    return switch (hyperlink.show_targets) {
        .never => false,
        .always => true,
        .ctrl => self.mods_down.ctrl,
        .cmd => self.mods_down.super,
        .alt => self.mods_down.alt,
        .shift => self.mods_down.shift,
    };
}

/// Records the hovered link id and tooltip visibility, requesting a redraw
/// when either changed.
pub fn updateLinkHint(self: *Pointer, link_id: u16, hint_visible: bool) Pacing.Effects {
    if (link_id != self.link_hint_id or hint_visible != self.link_hint_visible) {
        self.link_hint_id = link_id;
        self.link_hint_visible = hint_visible;
        return .of(.redraw);
    }
    return .empty;
}

/// The xterm report button for a platform button.
pub fn mouseButtonOf(button: PlatformEvents.MouseButton) MouseButton {
    return switch (button) {
        .left => .left,
        .middle => .middle,
        .right => .right,
    };
}

/// Updates the held-buttons mask for a platform mouse button press or release.
pub fn trackButton(self: *Pointer, button: PlatformEvents.MouseButton, press: bool) void {
    const held = mouseButtonOf(button);
    if (press) self.held.press(held) else self.held.release(held);
}

/// Encodes keyboard modifiers into the VT mouse-report modifier bitfield.
pub fn vtModByte(mods: Modifiers) u8 {
    var m: u8 = 0;
    if (mods.shift) m |= 4;
    if (mods.alt) m |= 8;
    if (mods.ctrl) m |= 16;
    return m;
}

/// Classifies a press at `(anchor, col)` as single, double, or triple click
/// (or `.block` when Alt is held).
pub fn detectClickKind(
    self: *Pointer,
    anchor: i32,
    col: u16,
    now_ms: f64,
    double_click_interval_ms: u32,
    scroll_gen: i64,
    scrollback_used: i64,
    alt_held: bool,
) Selection.Kind {
    self.click_count = blk: {
        const prev_anchor = Selection.resolveAnchor(self.last_click_pos, scroll_gen, scrollback_used);
        const same_spot = if (prev_anchor) |pca|
            (pca == @as(i64, anchor) and self.last_click_pos.col == col)
        else
            false;

        const within_time = (now_ms - self.last_click_ms) <= @as(f64, @floatFromInt(double_click_interval_ms));

        if (same_spot and within_time)
            break :blk @min(self.click_count +| 1, 3)
        else
            break :blk 1;
    };
    self.last_click_ms = now_ms;
    self.last_click_pos = .{ .row = anchor, .col = col, .captured_scroll_gen = scroll_gen };

    const kind: Selection.Kind = switch (self.click_count) {
        1 => .character,
        2 => .word,
        3 => .line,
        else => .character,
    };
    return if (alt_held) .block else kind;
}

/// Accumulates vertical scroll input, clearing sub-line remainder on direction
/// reversal to eliminate hysteresis.
pub fn accumulateScroll(self: *Pointer, dy: f64, multiplier: f64) void {
    if (!std.math.isFinite(dy)) return;
    if ((self.scroll_accumulator_y > 0 and dy < 0) or (self.scroll_accumulator_y < 0 and dy > 0)) {
        self.scroll_accumulator_y = 0;
    }
    self.scroll_accumulator_y += dy * multiplier;
}

/// Extracts whole scroll steps in `[-maxInt(u16), maxInt(u16)]` from
/// `self.scroll_accumulator_y`.
pub fn drainScroll(self: *Pointer) i32 {
    if (self.scroll_accumulator_y == 0) return 0;
    return drainScrollSteps(&self.scroll_accumulator_y);
}

/// Extracts whole scroll steps in `[-maxInt(u16), maxInt(u16)]` from `accum`,
/// preserving sub-step fractional remainder on normal input and resetting
/// `accum` to 0 when non-finite or saturated.
pub fn drainScrollSteps(accum: *f64) i32 {
    const limit: i32 = std.math.maxInt(u16);
    if (!std.math.isFinite(accum.*)) {
        accum.* = 0;
        return 0;
    }
    const steps = saturate.floatToInt(i32, accum.*, -limit, limit);
    if (steps == 0) return 0;
    if (@abs(accum.*) >= @as(f64, @floatFromInt(limit))) {
        accum.* = 0;
    } else {
        accum.* -= @floatFromInt(steps);
    }
    return steps;
}

/// Resolves the window pointer shape from the topmost hit surface.
pub fn resolveShape(
    kit_pointer: ?Tree.PointerShape,
    modal_active: bool,
    scrollbar_active: bool,
    mouse_reporting: bool,
    shift_held: bool,
    link_hover: bool,
) Window.PointerShape {
    if (kit_pointer) |kp| return switch (kp) {
        .arrow => .arrow,
        .hand => .hand,
        .text => .text,
    };
    if (modal_active or scrollbar_active) return .arrow;
    // A link under the pointer is clickable with Ctrl even during mouse
    // reporting, so it keeps the hand over the terminal's text shape.
    if (link_hover) return .hand;
    if (mouse_reporting and !shift_held) return .arrow;
    return .text;
}

/// Converts logical padding pixels into physical framebuffer pixels at `content_scale`.
pub fn scaledPaddingPx(logical_px: u16, content_scale: f32) u16 {
    if (logical_px == 0) return 0;
    const scale: f32 = if (content_scale > 0) content_scale else 1.0;
    const scaled = @round(@as(f32, @floatFromInt(logical_px)) * scale);
    return @intFromFloat(std.math.clamp(scaled, 0.0, @as(f32, @floatFromInt(std.math.maxInt(u16)))));
}

/// Computes terminal grid dimensions and top-left pixel origin after applying
/// an asymmetric top inset (for client-side window chrome) plus symmetric inner
/// padding, shrinking padding when needed to keep at least one cell whenever
/// the usable area is at least one cell wide/tall.
pub fn gridLayout(
    fb_w: u16,
    fb_h: u16,
    cell_w: u16,
    cell_h: u16,
    pad_x: u16,
    pad_y: u16,
    top_inset: u16,
    max_cols: u16,
    max_rows: u16,
) GridLayout {
    if (cell_w == 0 or cell_h == 0) return .{ .cols = 0, .rows = 0, .origin_x = 0, .origin_y = 0 };
    const usable_h = fb_h -| top_inset;
    const eff_x = @min(pad_x, (fb_w -| cell_w) / 2);
    const eff_y = @min(pad_y, (usable_h -| cell_h) / 2);
    const inner_w = fb_w -| (eff_x *| 2);
    const inner_h = usable_h -| (eff_y *| 2);
    return .{
        .cols = @min(inner_w / cell_w, max_cols),
        .rows = @min(inner_h / cell_h, max_rows),
        .origin_x = eff_x,
        .origin_y = top_inset +| eff_y,
    };
}

/// Maps physical framebuffer pointer coordinates onto a grid cell `(col, row)`
/// relative to `(origin_x, origin_y)`. The last two arguments are the live grid
/// bounds, not the screen's compile-time maxima.
pub fn cellPosAt(
    xpos: f32,
    ypos: f32,
    origin_x: f32,
    origin_y: f32,
    cell_w: u16,
    cell_h: u16,
    grid_cols: u16,
    grid_rows: u16,
) struct { u16, u16 } {
    if (cell_w == 0 or cell_h == 0 or grid_cols == 0 or grid_rows == 0) return .{ 0, 0 };
    const local_x = @max(0.0, xpos - origin_x);
    const local_y = @max(0.0, ypos - origin_y);
    const max_x: u32 = @as(u32, grid_cols - 1) * @as(u32, cell_w);
    const max_y: u32 = @as(u32, grid_rows - 1) * @as(u32, cell_h);
    const col: u16 = @intCast(saturate.floatToInt(u32, local_x, 0, max_x) / cell_w);
    const row: u16 = @intCast(saturate.floatToInt(u32, local_y, 0, max_y) / cell_h);
    return .{ col, row };
}
