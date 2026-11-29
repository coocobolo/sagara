//! A native X11 window with its EGL surface. The window lives in a stable
//! backend slot; no allocation happens after creation.

const std = @import("std");

const x = @import("x11");
const e = @import("egl");
const chrome = @import("../../chrome.zig");
const gl = @import("../../renderer/gl.zig");
const Dimension = @import("../../dimension.zig").Dimension;
const backend = @import("backend.zig");
const Window = @import("../Window.zig");
const xlib = @import("xlib.zig");
const selection = @import("selection.zig");

const X11Window = @This();

/// The size, title, and decoration preference requested for a new window.
pub const InitOption = struct {
    width: u16,
    height: u16,
    title: [:0]const u8,
    decorations: chrome.Decoration.Preference = .auto,
};

handle: x.Window,
surface: e.EGLSurface = null,
context: e.EGLContext = null,
/// Application pointer set through the platform API.
context_ptr: ?*anyopaque = null,
cursors: [@typeInfo(Window.PointerShape).@"enum".fields.len]x.Cursor = @splat(0),
hidden_cursor: x.Cursor = 0,
should_close: bool = false,
focused: bool = false,
window_state: chrome.State = .empty,
wm_capabilities: chrome.Capabilities = .default,
decoration_mode: chrome.Decoration.Mode = .server,
pointer_visible: bool = true,
pointer_shape: Window.PointerShape = .arrow,

/// Creates the X11 window, EGL surface and core context in place.
pub fn init(self: *X11Window, option: InitOption) error{ WindowCreatedFailed, SurfaceFailed, ContextFailed, MakeCurrentFailed, GladLoadFailed }!void {
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    const root = lib.XDefaultRootWindow(display);
    const handle = lib.XCreateSimpleWindow(
        display,
        root,
        0,
        0,
        @intCast(option.width),
        @intCast(option.height),
        0,
        0,
        0,
    );
    if (handle == 0) return error.WindowCreatedFailed;
    errdefer _ = lib.XDestroyWindow(display, handle);

    _ = lib.XStoreName(display, handle, @ptrCast(option.title.ptr));
    setWindowProperties(lib, display, handle, option.title);
    _ = lib.XSelectInput(display, handle, x.StructureNotifyMask | x.KeyPressMask | x.KeyReleaseMask |
        x.ButtonPressMask | x.ButtonReleaseMask | x.PointerMotionMask | x.EnterWindowMask |
        x.LeaveWindowMask | x.FocusChangeMask | x.PropertyChangeMask);
    const protocols = [_]x.Atom{backend.state.wm_delete_atom};
    _ = lib.XChangeProperty(display, handle, backend.state.wm_protocols_atom, x.XA_ATOM, 32, x.PropModeReplace, @ptrCast(&protocols), 1);
    const initial_mode = chrome.Decoration.resolveWithServer(option.decorations);
    if (initial_mode != .server) applyDecoratedHint(lib, display, handle, false);
    _ = lib.XMapWindow(display, handle);
    _ = lib.XSync(display, 0);

    const egl_lib = &backend.state.egl.?;
    const surface = egl_lib.eglCreateWindowSurface(
        backend.state.egl_display,
        backend.state.egl_config,
        @intCast(handle),
        null,
    );
    if (surface == e.EGL_NO_SURFACE) return error.SurfaceFailed;
    errdefer _ = egl_lib.eglDestroySurface(backend.state.egl_display, surface);

    const ctx_attr = [_]e.EGLint{
        e.EGL_CONTEXT_MAJOR_VERSION,       3,
        e.EGL_CONTEXT_MINOR_VERSION,       3,
        e.EGL_CONTEXT_OPENGL_PROFILE_MASK, e.EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT,
        e.EGL_NONE,
    };
    const context = egl_lib.eglCreateContext(backend.state.egl_display, backend.state.egl_config, null, &ctx_attr);
    if (context == e.EGL_NO_CONTEXT) return error.ContextFailed;
    errdefer _ = egl_lib.eglDestroyContext(backend.state.egl_display, context);

    if (egl_lib.eglMakeCurrent(backend.state.egl_display, surface, surface, context) == 0)
        return error.MakeCurrentFailed;
    if (gl.gladLoadGLLoader(backend.getProcAddress()) == 0) return error.GladLoadFailed;
    if (backend.state.context == null) {
        backend.state.context = context;
        backend.state.test_surface = surface;
    }

    self.* = .{
        .handle = handle,
        .surface = surface,
        .context = context,
        .decoration_mode = initial_mode,
        .wm_capabilities = .{
            .minimize = true,
            .maximize = true,
            .fullscreen = true,
            .window_menu = backend.state.supports_window_menu,
        },
    };
}

/// Standard properties GLFW sets on X11: tooling locates a window by
/// _NET_WM_PID, and window managers use WM_CLASS and the EWMH title.
fn setWindowProperties(lib: *const xlib.Xlib, display: *x.Display, handle: x.Window, title: [:0]const u8) void {
    const pid: c_long = @intCast(std.c.getpid());
    _ = lib.XChangeProperty(display, handle, lib.XInternAtom(display, "_NET_WM_PID", 0), x.XA_CARDINAL, 32, x.PropModeReplace, @ptrCast(&pid), 1);
    const class = "sagara\x00Rex\x00";
    _ = lib.XChangeProperty(display, handle, lib.XInternAtom(display, "WM_CLASS", 0), x.XA_STRING, 8, x.PropModeReplace, class.ptr, class.len);
    _ = lib.XChangeProperty(display, handle, lib.XInternAtom(display, "_NET_WM_NAME", 0), backend.state.utf8_atom, 8, x.PropModeReplace, @ptrCast(title.ptr), @intCast(title.len));
}

/// Releases the context, surface and window, then poisons `self`.
pub fn deinit(self: *X11Window) void {
    const lib = &backend.state.x11.?;
    const egl_lib = &backend.state.egl.?;
    const display = backend.state.display.?;
    for (self.cursors) |cursor| {
        if (cursor != 0) _ = lib.XFreeCursor(display, cursor);
    }
    if (self.hidden_cursor != 0) _ = lib.XFreeCursor(display, self.hidden_cursor);
    if (backend.state.context != self.context) _ = egl_lib.eglDestroyContext(backend.state.egl_display, self.context);
    _ = egl_lib.eglDestroySurface(backend.state.egl_display, self.surface);
    _ = lib.XDestroyWindow(backend.state.display.?, self.handle);
    self.* = undefined;
}

/// Associates an application pointer with the window.
pub fn setContext(self: *X11Window, ptr: ?*anyopaque) void {
    self.context_ptr = ptr;
}

/// The application pointer set on the window.
pub fn getContext(self: *const X11Window) ?*anyopaque {
    return self.context_ptr;
}

/// Sets the window title and EWMH name.
pub fn setTitle(self: *X11Window, title: [:0]const u8) void {
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    _ = lib.XStoreName(display, self.handle, @ptrCast(title.ptr));
    _ = lib.XChangeProperty(display, self.handle, lib.XInternAtom(display, "_NET_WM_NAME", 0), backend.state.utf8_atom, 8, x.PropModeReplace, @ptrCast(title.ptr), @intCast(title.len));
}

/// Updates the requested decoration preference via `_MOTIF_WM_HINTS`.
pub fn setDecorations(self: *X11Window, pref: chrome.Decoration.Preference) void {
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    const next_mode = chrome.Decoration.resolveWithServer(pref);
    applyDecoratedHint(lib, display, self.handle, next_mode == .server);
    _ = lib.XFlush(display);
    if (next_mode != self.decoration_mode) {
        self.decoration_mode = next_mode;
        backend.pushEvent(.{ .decoration_mode = .{
            .window = .{ .impl = @ptrCast(self) },
            .mode = next_mode,
        } });
    }
}

/// Maps a neutral resize edge to the EWMH `_NET_WM_MOVERESIZE` direction code.
pub fn moveResizeDirection(edge: chrome.ResizeEdge) c_long {
    return switch (edge) {
        .top_left => 0,
        .top => 1,
        .top_right => 2,
        .right => 3,
        .bottom_right => 4,
        .bottom => 5,
        .bottom_left => 6,
        .left => 7,
    };
}

/// Hands off an interactive window move to the window manager via `_NET_WM_MOVERESIZE`.
pub fn startMove(self: *const X11Window) void {
    self.sendMoveResize(8);
}

/// Hands off an interactive edge or corner resize via `_NET_WM_MOVERESIZE`.
pub fn startResize(self: *const X11Window, edge: chrome.ResizeEdge) void {
    self.sendMoveResize(moveResizeDirection(edge));
}

fn sendMoveResize(self: *const X11Window, direction: c_long) void {
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    const atom = backend.state.net_wm_moveresize_atom;
    if (atom == 0) return;
    const press = backend.state.last_button_press;
    if (press.button == 0) return;
    _ = lib.XUngrabPointer(display, x.CurrentTime);
    var ev = std.mem.zeroes(x.XEvent);
    ev.xclient.type = x.ClientMessage;
    ev.xclient.window = self.handle;
    ev.xclient.message_type = atom;
    ev.xclient.format = 32;
    ev.xclient.data.l[0] = press.root_x;
    ev.xclient.data.l[1] = press.root_y;
    ev.xclient.data.l[2] = direction;
    ev.xclient.data.l[3] = @intCast(press.button);
    ev.xclient.data.l[4] = 1; // normal application source indication
    const root = lib.XDefaultRootWindow(display);
    _ = lib.XSendEvent(display, root, 0, x.SubstructureRedirectMask | x.SubstructureNotifyMask, &ev);
    _ = lib.XFlush(display);
}

/// Iconifies the window.
pub fn minimize(self: *const X11Window) void {
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    _ = lib.XIconifyWindow(display, self.handle, lib.XDefaultScreen(display));
    _ = lib.XFlush(display);
}

/// Maximizes or unmaximizes the window via `_NET_WM_STATE`.
pub fn setMaximized(self: *const X11Window, maximized: bool) void {
    self.sendNetWmState(
        if (maximized) 1 else 0,
        backend.state.net_wm_state_max_horz_atom,
        backend.state.net_wm_state_max_vert_atom,
    );
}

/// Enters or exits fullscreen mode via `_NET_WM_STATE`.
pub fn setFullscreen(self: *const X11Window, fullscreen: bool) void {
    self.sendNetWmState(
        if (fullscreen) 1 else 0,
        backend.state.net_wm_state_fullscreen_atom,
        0,
    );
}

fn sendNetWmState(self: *const X11Window, action: c_long, prop1: x.Atom, prop2: x.Atom) void {
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    const atom = backend.state.net_wm_state_atom;
    if (atom == 0 or prop1 == 0) return;
    var ev = std.mem.zeroes(x.XEvent);
    ev.xclient.type = x.ClientMessage;
    ev.xclient.window = self.handle;
    ev.xclient.message_type = atom;
    ev.xclient.format = 32;
    ev.xclient.data.l[0] = action;
    ev.xclient.data.l[1] = @intCast(prop1);
    ev.xclient.data.l[2] = @intCast(prop2);
    ev.xclient.data.l[3] = 1;
    const root = lib.XDefaultRootWindow(display);
    _ = lib.XSendEvent(display, root, 0, x.SubstructureRedirectMask | x.SubstructureNotifyMask, &ev);
    _ = lib.XFlush(display);
}

/// Opens the window manager's context menu where `_GTK_SHOW_WINDOW_MENU` is advertised.
pub fn showWindowMenu(self: *const X11Window, _: f64, _: f64) void {
    if (!self.wm_capabilities.window_menu) return;
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    const atom = backend.state.gtk_show_window_menu_atom;
    if (atom == 0) return;
    const press = backend.state.last_button_press;
    var ev = std.mem.zeroes(x.XEvent);
    ev.xclient.type = x.ClientMessage;
    ev.xclient.window = self.handle;
    ev.xclient.message_type = atom;
    ev.xclient.format = 32;
    ev.xclient.data.l[0] = 0; // device id
    ev.xclient.data.l[1] = press.root_x;
    ev.xclient.data.l[2] = press.root_y;
    const root = lib.XDefaultRootWindow(display);
    _ = lib.XSendEvent(display, root, 0, x.SubstructureRedirectMask | x.SubstructureNotifyMask, &ev);
    _ = lib.XFlush(display);
}

/// Parses a `_NET_WM_STATE` atom slice into maximized/fullscreen flags while
/// preserving the caller's current `activated` flag.
pub fn parseNetWmStateAtoms(
    atoms: []const x.Atom,
    activated: bool,
    max_horz: x.Atom,
    max_vert: x.Atom,
    fullscreen: x.Atom,
) chrome.State {
    var has_h = false;
    var has_v = false;
    var has_fs = false;
    for (atoms) |atom| {
        if (max_horz != 0 and atom == max_horz) has_h = true;
        if (max_vert != 0 and atom == max_vert) has_v = true;
        if (fullscreen != 0 and atom == fullscreen) has_fs = true;
    }
    return .{
        .activated = activated,
        .maximized = has_h and has_v,
        .fullscreen = has_fs,
    };
}

/// Parses a `_NET_WM_ALLOWED_ACTIONS` atom slice into `chrome.Capabilities`.
pub fn parseNetWmAllowedActions(
    atoms: []const x.Atom,
    supports_window_menu: bool,
    act_min: x.Atom,
    act_max_h: x.Atom,
    act_max_v: x.Atom,
    act_fs: x.Atom,
) chrome.Capabilities {
    var can_min = false;
    var can_max_h = false;
    var can_max_v = false;
    var can_fs = false;
    for (atoms) |atom| {
        if (act_min != 0 and atom == act_min) can_min = true;
        if (act_max_h != 0 and atom == act_max_h) can_max_h = true;
        if (act_max_v != 0 and atom == act_max_v) can_max_v = true;
        if (act_fs != 0 and atom == act_fs) can_fs = true;
    }
    return .{
        .minimize = can_min,
        .maximize = can_max_h and can_max_v,
        .fullscreen = can_fs,
        .window_menu = supports_window_menu,
    };
}

fn applyDecoratedHint(lib: *const xlib.Xlib, display: *x.Display, handle: x.Window, decorated: bool) void {
    const atom = lib.XInternAtom(display, "_MOTIF_WM_HINTS", 0);
    if (atom == 0) return;
    // Xlib format 32 expects `c_ulong` elements per property item:
    // flags = MWM_HINTS_DECORATIONS (1 << 1), decorations = 1 (all) or 0 (none).
    const hints = [5]c_ulong{ 2, 0, if (decorated) 1 else 0, 0, 0 };
    _ = lib.XChangeProperty(display, handle, atom, atom, 32, x.PropModeReplace, @ptrCast(&hints), hints.len);
}

/// Presents the rendered frame.
pub fn swapBuffers(self: *const X11Window) void {
    _ = backend.state.egl.?.eglSwapBuffers(backend.state.egl_display, self.surface);
}

/// The drawable size in pixels, converted to `T`.
pub fn framebufferSize(self: *const X11Window, comptime T: type) Dimension(T) {
    var root: x.Window = 0;
    var x_pos: c_int = 0;
    var y_pos: c_int = 0;
    var width: c_uint = 0;
    var height: c_uint = 0;
    var border: c_uint = 0;
    var depth: c_uint = 0;
    _ = backend.state.x11.?.XGetGeometry(
        backend.state.display.?,
        self.handle,
        &root,
        &x_pos,
        &y_pos,
        &width,
        &height,
        &border,
        &depth,
    );
    return .{
        .width = convert(T, width),
        .height = convert(T, height),
    };
}

fn convert(comptime T: type, value: c_uint) T {
    return switch (@typeInfo(T)) {
        .int => @intCast(value),
        .float => @floatFromInt(value),
        else => @compileError("Dimension only supports int or float"),
    };
}

/// The logical-to-device scale, which X11 reports as one.
pub fn contentScale(self: *const X11Window) Dimension(f32) {
    _ = self;
    return .{ .width = 1, .height = 1 };
}

/// Sets the smallest size the user may resize to.
pub fn setMinimumSize(self: *X11Window, size: Window.MinimumSize) void {
    var hints: x.XSizeHints = .{};
    hints.flags = x.PMinSize;
    hints.min_width = @intCast(size.width);
    hints.min_height = @intCast(size.height);
    _ = backend.state.x11.?.XSetWMNormalHints(backend.state.display.?, self.handle, &hints);
    _ = backend.state.x11.?.XFlush(backend.state.display.?);
}

/// Shows the given standard cursor over the window.
pub fn setPointerShape(self: *X11Window, shape: Window.PointerShape) void {
    if (shape == self.pointer_shape) return;
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    if (self.pointer_visible) _ = lib.XDefineCursor(display, self.handle, self.shapeCursor(shape));
    self.pointer_shape = shape;
    _ = lib.XFlush(display);
}

fn shapeCursor(self: *X11Window, shape: Window.PointerShape) x.Cursor {
    const index = @intFromEnum(shape);
    if (self.cursors[index] == 0) {
        const font_shape: c_uint = switch (shape) {
            .arrow => x.XC_arrow,
            .hand => x.XC_hand2,
            .text => x.XC_xterm,
            .n_resize => x.XC_top_side,
            .s_resize => x.XC_bottom_side,
            .e_resize => x.XC_right_side,
            .w_resize => x.XC_left_side,
            .ne_resize => x.XC_top_right_corner,
            .nw_resize => x.XC_top_left_corner,
            .se_resize => x.XC_bottom_right_corner,
            .sw_resize => x.XC_bottom_left_corner,
        };
        self.cursors[index] = backend.state.x11.?.XCreateFontCursor(backend.state.display.?, font_shape);
    }
    return self.cursors[index];
}

/// Shows or hides the pointer over the window.
pub fn setPointerVisible(self: *X11Window, visible: bool) void {
    if (visible == self.pointer_visible) return;
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    if (visible) {
        _ = lib.XDefineCursor(display, self.handle, self.shapeCursor(self.pointer_shape));
    } else {
        if (self.hidden_cursor == 0) {
            const blank: [1]u8 = .{0};
            const bitmap = lib.XCreateBitmapFromData(display, self.handle, &blank, 1, 1);
            if (bitmap != 0) {
                var fg: x.XColor = .{};
                var bg: x.XColor = .{};
                self.hidden_cursor = lib.XCreatePixmapCursor(display, bitmap, 0, &fg, &bg, 0, 0);
                _ = lib.XFreePixmap(display, bitmap);
            }
        }
        if (self.hidden_cursor != 0) _ = lib.XDefineCursor(display, self.handle, self.hidden_cursor);
    }
    self.pointer_visible = visible;
    _ = lib.XFlush(display);
}

/// Sets the local clipboard copy. An oversized string is dropped whole,
/// never truncated, matching the host input policy.
pub fn setClipboard(self: *X11Window, text: [:0]const u8) void {
    const sel = &backend.selection_state;
    if (text.len >= sel.clipboard_text.len) {
        sel.clipboard_len = 0;
        sel.clipboard_owner = 0;
        return;
    }
    const len = text.len;
    @memcpy(sel.clipboard_text[0..len], text[0..len]);
    sel.clipboard_text[len] = 0;
    sel.clipboard_len = len;
    sel.clipboard_owner = self.handle;
    _ = backend.state.x11.?.XSetSelectionOwner(backend.state.display.?, backend.state.clipboard_atom, self.handle, x.CurrentTime);
}

/// The CLIPBOARD text. Returns our own buffer when this window owns the
/// selection; otherwise converts the X11 selection into `read_text`. The
/// borrowed slice is valid until the next selection call or window destruction.
pub fn getClipboard(self: *X11Window) ?[:0]const u8 {
    const lib = &backend.state.x11.?;
    const sel = &backend.selection_state;
    const owner = lib.XGetSelectionOwner(backend.state.display.?, backend.state.clipboard_atom);
    if (owner == self.handle and sel.clipboard_owner == self.handle) {
        if (sel.clipboard_len == 0) return null;
        return sel.clipboard_text[0..sel.clipboard_len :0];
    }
    const n = selection.read(backend.state.clipboard_atom, sel.read_text[0 .. sel.read_text.len - 1]) orelse return null;
    sel.read_text[n] = 0;
    sel.read_len = n;
    return sel.read_text[0..sel.read_len :0];
}

/// PRIMARY selection, read through X11 unless this window owns it. The
/// borrowed slice is valid until the next selection call.
pub fn getPrimarySelection(self: *X11Window) ?[:0]const u8 {
    const lib = &backend.state.x11.?;
    const sel = &backend.selection_state;
    const owner = lib.XGetSelectionOwner(backend.state.display.?, x.XA_PRIMARY);
    if (owner == self.handle and sel.primary_owner == self.handle) {
        if (sel.primary_len == 0) return null;
        return sel.primary_text[0..sel.primary_len :0];
    }
    const n = selection.read(x.XA_PRIMARY, sel.read_text[0 .. sel.read_text.len - 1]) orelse return null;
    sel.read_text[n] = 0;
    sel.read_len = n;
    return sel.read_text[0..sel.read_len :0];
}

/// Sets PRIMARY, returning false when the text does not fit.
pub fn setPrimarySelection(self: *X11Window, text: [:0]const u8) bool {
    const sel = &backend.selection_state;
    if (text.len >= sel.primary_text.len) {
        sel.primary_len = 0;
        sel.primary_owner = 0;
        return false;
    }
    const len = text.len;
    @memcpy(sel.primary_text[0..len], text[0..len]);
    sel.primary_text[len] = 0;
    sel.primary_len = len;
    sel.primary_owner = self.handle;
    _ = backend.state.x11.?.XSetSelectionOwner(backend.state.display.?, x.XA_PRIMARY, self.handle, x.CurrentTime);
    return true;
}

/// Marks the window urgent to draw attention.
pub fn requestAttention(self: *const X11Window) void {
    const lib = &backend.state.x11.?;
    const display = backend.state.display.?;
    if (lib.XGetWMHints(display, self.handle)) |hints| {
        hints.*.flags |= x.XUrgencyHint;
        _ = lib.XSetWMHints(display, self.handle, hints);
        _ = lib.XFree(@ptrCast(hints));
    } else {
        var hints: x.XWMHints = .{};
        hints.flags = x.XUrgencyHint;
        _ = lib.XSetWMHints(display, self.handle, &hints);
    }
    _ = lib.XFlush(display);
}

/// Rings XBell at the given volume.
pub fn ringBell(self: *const X11Window, volume: f32) void {
    _ = self;
    const fraction = if (std.math.isFinite(volume)) std.math.clamp(volume, 0, 1) else 0;
    const percent: c_int = @intFromFloat(@round(fraction * 100));
    _ = backend.state.x11.?.XBell(backend.state.display.?, percent);
}

comptime {
    if (@sizeOf(X11Window) != 136 or @alignOf(X11Window) != 8)
        @compileError("x11.X11Window layout changed; recheck backend slots");
    if (@offsetOf(X11Window, "cursors") != 32)
        @compileError("x11.X11Window cursors offset changed");
}
