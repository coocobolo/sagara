//! Pacing, lifecycle, and mode resolution for the fullscreen wellbeing overlay.
//! Pure state machine; owns no OpenGL, UI kit, window, or I/O resources.

const Overlay = @This();

const std = @import("std");
const focus = @import("focus.zig");
const Wellbeing = @import("root.zig").Wellbeing;

time_ms: u64 = 0,
frame_accum_ms: u32 = 0,
/// Latched initial duration for the active non-locking reminder so the HUD
/// progress bar advances smoothly as `remaining_s` counts down.
alert_total_s: u32 = 0,
drawn_last: bool = false,
/// True once this window opened a non-locking reminder overlay while focused,
/// keeping it visible if focus later moves to another window.
reminder_active: bool = false,
/// Lifecycle of the non-locking focus-break animation overlay across one break phase.
break_overlay: BreakOverlay = .idle,
last_focus_phase: focus.Phase = .idle,

comptime {
    std.debug.assert(@sizeOf(Overlay) == 24);
}

/// Lifecycle state of the non-locking focus-break animation overlay.
pub const BreakOverlay = enum(u8) {
    idle,
    active,
    dismissed,
};

/// Active fullscreen wellbeing overlay surface mode.
pub const Mode = enum(u8) {
    none,
    card_lock,
    ascii_lock,
    ascii_reminder,

    /// Returns true when the fullscreen ASCII animation layer should render.
    pub fn showsAscii(self: Mode) bool {
        return self == .ascii_lock or self == .ascii_reminder;
    }

    /// Returns true when any fullscreen wellbeing surface is active.
    pub fn showsLockSurface(self: Mode) bool {
        return self != .none;
    }
};

/// Display policy distilled from `[window.wellbeing_ascii]` without importing `config/overlay.zig`.
pub const Policy = struct {
    enabled: bool = true,
    all_triggers: bool = true,
};

/// Tracks transitions into and out of focus breaks when `on_break` includes
/// `animation` (without requiring `lock_input`).
pub fn syncFocusPhase(
    self: *Overlay,
    phase: focus.Phase,
    break_animation: bool,
    window_focused: bool,
) void {
    const in_break = phase == .short_break or phase == .long_break;
    if (!in_break or !break_animation) {
        self.break_overlay = .idle;
    } else if (phase != self.last_focus_phase or self.break_overlay == .idle) {
        self.break_overlay = if (window_focused) .active else .dismissed;
    }
    self.last_focus_phase = phase;
}

/// Pure mode resolution from lock, alert, break, focus, and display policy flags.
pub fn resolveMode(
    wellbeing_enabled: bool,
    input_locked: bool,
    lock_screen_enabled: bool,
    has_active_alert: bool,
    break_overlay_active: bool,
    window_focused: bool,
    reminder_active: bool,
    policy: Policy,
) Mode {
    if (input_locked and lock_screen_enabled) {
        return if (policy.enabled) .ascii_lock else .card_lock;
    }
    if (wellbeing_enabled and policy.enabled and policy.all_triggers) {
        if (break_overlay_active) return .ascii_reminder;
        if (has_active_alert and (window_focused or reminder_active)) return .ascii_reminder;
    }
    return .none;
}

/// Resolves the active overlay mode from `wb`, window focus, and `policy`.
pub fn mode(self: *const Overlay, wb: *const Wellbeing, window_focused: bool, policy: Policy) Mode {
    const has_active_alert = wb.current_alert.kind != .none and wb.current_alert.remaining_s > 0;
    return resolveMode(
        wb.option.enabled,
        wb.input_locked,
        wb.option.lock_screen.enabled,
        has_active_alert,
        self.break_overlay == .active,
        window_focused,
        self.reminder_active,
        policy,
    );
}

/// Normalized `[0, 1]` progress for the active focus break or timed reminder.
pub fn progress(self: *const Overlay, wb: *const Wellbeing) f32 {
    if (wb.focus_state.phase == .short_break or wb.focus_state.phase == .long_break) {
        const total_ms: f32 = @floatFromInt(if (wb.focus_state.phase == .short_break)
            wb.focus_state.option.short_break_ms
        else
            wb.focus_state.option.long_break_ms);
        if (total_ms > 0) {
            return std.math.clamp(1.0 - (@as(f32, @floatFromInt(wb.focus_state.remaining_ms)) / total_ms), 0.0, 1.0);
        }
    }
    if (self.alert_total_s > 0 and wb.current_alert.remaining_s > 0) {
        return std.math.clamp(
            1.0 - (@as(f32, @floatFromInt(wb.current_alert.remaining_s)) / @as(f32, @floatFromInt(self.alert_total_s))),
            0.0,
            1.0,
        );
    }
    return 0.0;
}

/// Returns the milliseconds between animation frames for `fps` (clamped to >= 1).
pub fn frameIntervalMs(fps: u8) u32 {
    return @divTrunc(1000, @as(u32, @max(@as(u8, 1), fps)));
}

/// Advances the overlay clock by `dt_ms` and returns whether a redraw is due.
pub fn tick(
    self: *Overlay,
    dt_ms: u64,
    active: bool,
    visible: bool,
    animate: bool,
    fps: u8,
) bool {
    if (!active) {
        self.time_ms = 0;
        self.frame_accum_ms = 0;
        return self.drawn_last;
    }
    if (!animate) {
        const changed = !self.drawn_last or self.time_ms != 0;
        self.time_ms = 0;
        self.frame_accum_ms = 0;
        return changed;
    }
    if (!visible) {
        self.frame_accum_ms = 0;
        return false;
    }
    const interval = frameIntervalMs(fps);
    self.time_ms +|= dt_ms;
    self.frame_accum_ms +|= @intCast(@min(dt_ms, std.math.maxInt(u32)));
    if (!self.drawn_last or self.frame_accum_ms >= interval) {
        self.frame_accum_ms %= interval;
        return true;
    }
    return false;
}

/// Milliseconds until the next animation frame, or null when idle,
/// minimized, or frozen by reduced motion.
pub fn wakeMs(
    self: *const Overlay,
    active: bool,
    visible: bool,
    animate: bool,
    fps: u8,
) ?u64 {
    if (!active or !visible or !animate) return null;
    const interval = frameIntervalMs(fps);
    const rem = interval -| self.frame_accum_ms;
    return @max(@as(u64, 1), rem);
}

/// Returns the elapsed animation clock in seconds.
pub fn timeSeconds(self: *const Overlay) f32 {
    return @as(f32, @floatFromInt(self.time_ms)) / 1000.0;
}
