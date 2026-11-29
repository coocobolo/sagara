//! Translates X11 events into Sagara platform events. Called from the event
//! pump on the main thread; never blocks.

const std = @import("std");

const x = @import("x11");
const backend = @import("backend.zig");
const events = @import("../Event.zig");
const Window = @import("../Window.zig");
const X11Window = @import("X11Window.zig");
const key = @import("key.zig");
const selection = @import("selection.zig");

// X11 auto-repeat arrives as a synthetic KeyRelease immediately followed by a
// KeyPress with the same keycode and timestamp (ICCCM "keyboard auto-repeat").
const LastRelease = struct {
    keycode: u8,
    time: x.Time,
};

var last_release: ?LastRelease = null;

fn findWindowSlot(handle: x.Window) ?*X11Window {
    for (&backend.state.window_slots, 0..) |*slot, i| {
        if (backend.state.window_used[i] and slot.handle == handle) return slot;
    }
    return null;
}

fn findWindow(handle: x.Window) ?Window {
    const slot = findWindowSlot(handle) orelse return null;
    return .{ .impl = @ptrCast(slot) };
}

/// Drains every pending X11 event into the platform ring.
pub fn pump() void {
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    while (lib.XPending(display) > 0) {
        var event: x.XEvent = undefined;
        _ = lib.XNextEvent(display, &event);
        dispatch(&event);
    }
}

/// Delivers one X event into the platform ring.
pub fn dispatch(event: *x.XEvent) void {
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    switch (event.type) {
        x.KeyPress, x.KeyRelease => {
            const e = event.xkey;
            const window = findWindow(e.window) orelse return;
            const action: events.Action = if (event.type == x.KeyPress)
                (if (last_release) |r|
                    (if (e.keycode == r.keycode and e.time == r.time) .repeat else .press)
                else
                    .press)
            else blk: {
                last_release = .{ .keycode = @intCast(e.keycode), .time = e.time };
                break :blk .release;
            };
            const mods = key.modifiers(e.state);
            const sym = lib.XKeycodeToKeysym(display, @intCast(e.keycode), 0);
            if (key.fromKeysym(sym)) |k| {
                backend.pushEvent(.{ .key = .{
                    .window = window,
                    .key = k,
                    .mods = mods,
                    .action = action,
                } });
            }
            if (event.type == x.KeyPress and !mods.ctrl and !mods.alt and !mods.super) {
                var buf: [8]u8 = undefined;
                var keysym: x.KeySym = 0;
                const n = lib.XLookupString(@ptrCast(&event.xkey), &buf, buf.len, &keysym, null);
                if (n > 0) {
                    // Decode as UTF-8 and emit one printable codepoint per event;
                    // pushing raw bytes would split multibyte characters.
                    if (std.unicode.Utf8View.init(buf[0..@intCast(n)])) |view| {
                        var it = view.iterator();
                        while (it.nextCodepoint()) |cp| {
                            if (cp < 0x20 or cp == 0x7f) continue;
                            backend.pushEvent(.{ .text = .{
                                .window = window,
                                .codepoint = cp,
                            } });
                        }
                    } else |err| switch (err) {
                        // Invalid UTF-8: drop the whole string, never emit truncated bytes.
                        error.InvalidUtf8 => {},
                    }
                }
            }
        },
        x.ButtonPress, x.ButtonRelease => {
            const e = event.xbutton;
            const window = findWindow(e.window) orelse return;
            // Core X11 reports the wheel as button presses: 4/5 up/down and
            // 6/7 left/right, one notch per press. GLFW uses the same units.
            if (event.type == x.ButtonPress) {
                const wheel: ?struct { dx: f64, dy: f64 } = switch (e.button) {
                    4 => .{ .dx = 0, .dy = 1 },
                    5 => .{ .dx = 0, .dy = -1 },
                    6 => .{ .dx = -1, .dy = 0 },
                    7 => .{ .dx = 1, .dy = 0 },
                    else => null,
                };
                if (wheel) |delta| {
                    backend.pushEvent(.{ .scroll = .{
                        .window = window,
                        .dx = delta.dx,
                        .dy = delta.dy,
                    } });
                    return;
                }
            }
            const button: events.MouseButton = switch (e.button) {
                1 => .left,
                2 => .middle,
                3 => .right,
                else => return,
            };
            if (event.type == x.ButtonPress) {
                backend.state.last_button_press = .{
                    .root_x = e.x_root,
                    .root_y = e.y_root,
                    .button = e.button,
                };
            }
            backend.pushEvent(.{ .mouse_button = .{
                .window = window,
                .button = button,
                .action = if (event.type == x.ButtonPress) .press else .release,
                .mods = key.modifiers(e.state),
            } });
        },
        x.MotionNotify => {
            const e = event.xmotion;
            const window = findWindow(e.window) orelse return;
            backend.pushEvent(.{ .cursor_pos = .{
                .window = window,
                .x = @floatFromInt(e.x),
                .y = @floatFromInt(e.y),
            } });
        },
        x.EnterNotify, x.LeaveNotify => {
            const e = event.xcrossing;
            const window = findWindow(e.window) orelse return;
            backend.pushEvent(.{ .cursor_enter = .{
                .window = window,
                .entered = event.type == x.EnterNotify,
            } });
        },
        x.FocusIn, x.FocusOut => {
            const e = event.xfocus;
            const slot = findWindowSlot(e.window) orelse return;
            const window: Window = .{ .impl = @ptrCast(slot) };
            const is_focused = event.type == x.FocusIn;
            slot.focused = is_focused;
            backend.pushEvent(.{ .focus = .{
                .window = window,
                .focused = is_focused,
            } });
            if (slot.window_state.activated != is_focused) {
                slot.window_state.activated = is_focused;
                backend.pushEvent(.{ .window_state = .{
                    .window = window,
                    .state = slot.window_state,
                    .capabilities = slot.wm_capabilities,
                } });
            }
        },
        x.PropertyNotify => {
            const e = event.xproperty;
            const slot = findWindowSlot(e.window) orelse return;
            if (e.atom == backend.state.net_wm_state_atom) {
                refreshNetWmState(lib, display, slot);
            } else if (e.atom == backend.state.net_wm_allowed_actions_atom) {
                refreshNetWmAllowedActions(lib, display, slot);
            }
        },
        x.ConfigureNotify => {
            const e = event.xconfigure;
            const window = findWindow(e.window) orelse return;
            backend.pushEvent(.{ .framebuffer_size = .{
                .window = window,
                .width = @intCast(e.width),
                .height = @intCast(e.height),
            } });
        },
        x.ClientMessage => {
            const e = event.xclient;
            const window = findWindow(e.window) orelse return;
            // A WM sends WM_PROTOCOLS as the message type and names
            // WM_DELETE_WINDOW in the first data word (ICCCM 4.2.8.1).
            if (e.message_type == backend.state.wm_protocols_atom and
                e.data.l[0] == @as(c_long, @intCast(backend.state.wm_delete_atom)))
                backend.pushEvent(.{ .close = .{ .window = window } });
        },
        x.SelectionRequest => selection.answerRequest(&event.xselectionrequest),
        else => {},
    }
}

fn refreshNetWmState(lib: *const @import("xlib.zig").Xlib, display: *x.Display, slot: *X11Window) void {
    var actual_type: x.Atom = 0;
    var actual_format: c_int = 0;
    var nitems: c_ulong = 0;
    var bytes_after: c_ulong = 0;
    var prop: [*c]u8 = null;
    const status = lib.XGetWindowProperty(
        display,
        slot.handle,
        backend.state.net_wm_state_atom,
        0,
        64,
        0,
        x.XA_ATOM,
        &actual_type,
        &actual_format,
        &nitems,
        &bytes_after,
        &prop,
    );
    defer if (prop != null) {
        _ = lib.XFree(@ptrCast(prop));
    };
    if (status != x.Success or actual_format != 32) return;
    const atoms: []const x.Atom = if (prop != null and nitems > 0)
        @as([*]const x.Atom, @ptrCast(@alignCast(prop)))[0..@intCast(nitems)]
    else
        &.{};
    const next_state = X11Window.parseNetWmStateAtoms(
        atoms,
        slot.focused,
        backend.state.net_wm_state_max_horz_atom,
        backend.state.net_wm_state_max_vert_atom,
        backend.state.net_wm_state_fullscreen_atom,
    );
    if (!next_state.eql(slot.window_state)) {
        slot.window_state = next_state;
        backend.pushEvent(.{ .window_state = .{
            .window = .{ .impl = @ptrCast(slot) },
            .state = slot.window_state,
            .capabilities = slot.wm_capabilities,
        } });
    }
}

fn refreshNetWmAllowedActions(lib: *const @import("xlib.zig").Xlib, display: *x.Display, slot: *X11Window) void {
    var actual_type: x.Atom = 0;
    var actual_format: c_int = 0;
    var nitems: c_ulong = 0;
    var bytes_after: c_ulong = 0;
    var prop: [*c]u8 = null;
    const status = lib.XGetWindowProperty(
        display,
        slot.handle,
        backend.state.net_wm_allowed_actions_atom,
        0,
        64,
        0,
        x.XA_ATOM,
        &actual_type,
        &actual_format,
        &nitems,
        &bytes_after,
        &prop,
    );
    defer if (prop != null) {
        _ = lib.XFree(@ptrCast(prop));
    };
    if (status != x.Success or actual_format != 32 or prop == null or nitems == 0) return;
    const atoms: [*]const x.Atom = @ptrCast(@alignCast(prop));
    const next_caps = X11Window.parseNetWmAllowedActions(
        atoms[0..@intCast(nitems)],
        backend.state.supports_window_menu,
        backend.state.net_wm_action_minimize_atom,
        backend.state.net_wm_action_max_horz_atom,
        backend.state.net_wm_action_max_vert_atom,
        backend.state.net_wm_action_fullscreen_atom,
    );
    if (!next_caps.eql(slot.wm_capabilities)) {
        slot.wm_capabilities = next_caps;
        backend.pushEvent(.{ .window_state = .{
            .window = .{ .impl = @ptrCast(slot) },
            .state = slot.window_state,
            .capabilities = slot.wm_capabilities,
        } });
    }
}
