//! Native X11 implementation of the Sagara platform interface. Xlib and EGL are
//! loaded at runtime; this backend owns the connection, GL contexts, window
//! state and the event pump.

const std = @import("std");
const builtin = @import("builtin");

const x = @import("x11");
const e = @import("egl");
const chrome = @import("../../chrome.zig");
const gl = @import("../../renderer/gl.zig");
const Dimension = @import("../../dimension.zig").Dimension;
const window_config = @import("../../config/window.zig");
const input_key = @import("../../input/key.zig");
const events = @import("../Event.zig");
const Window = @import("../Window.zig");
const x11_events = @import("events.zig");
const key = @import("key.zig");
const xlib = @import("xlib.zig");
const egl = @import("../egl.zig");
const X11Window = @import("X11Window.zig");
const pipe = @import("../../termio/pipe.zig");

const log = std.log.scoped(.platform);
const posix = std.posix;
const system = posix.system;

/// The OpenGL core version the renderer targets. The shaders are GLSL 330.
pub const gl_version: struct { major: c_int, minor: c_int } = .{ .major = 3, .minor = 3 };

pub const Event = events.Event;
pub const Ring = events.Ring;

/// The window systems this build can start on. A native X11 binary supports
/// only X11; Wayland needs its own backend.
pub const System = enum {
    x11,
    wayland,

    fn name(self: System) []const u8 {
        return switch (self) {
            .x11 => "x11",
            .wayland => "wayland",
        };
    }
};

/// The selected window system and whether the user forced it.
pub const Choice = struct {
    system: System,
    forced: bool,

    /// Writes the system name for the startup log.
    pub fn format(self: Choice, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("{s}", .{self.system.name()});
    }
};

/// `auto` is X11 on a Linux or FreeBSD build with only the X11 backend. A
/// forced Wayland choice on this build fails at init with a clear error.
pub fn choose(requested: window_config.Platform, wayland_session: bool) Choice {
    _ = wayland_session;
    return switch (requested) {
        .auto, .x11 => .{ .system = .x11, .forced = requested != .auto },
        .wayland => .{ .system = .wayland, .forced = true },
    };
}

const max_windows = 8;

const Phase = enum {
    none,
    ready,
};

const State = struct {
    phase: Phase = .none,
    event_ring: Ring = .{},
    x11: ?xlib.Xlib = null,
    egl: ?egl.Egl = null,
    display: ?*x.Display = null,
    egl_display: e.EGLDisplay = null,
    egl_config: e.EGLConfig = null,
    context: e.EGLContext = null,
    test_surface: e.EGLSurface = null,
    test_context: e.EGLContext = null,
    window_slots: [max_windows]X11Window = undefined,
    window_used: [max_windows]bool = @splat(false),
    wakeup_read: posix.fd_t = -1,
    wakeup_write: posix.fd_t = -1,
    wm_delete_atom: x.Atom = 0,
    wm_protocols_atom: x.Atom = 0,
    clipboard_atom: x.Atom = 0,
    utf8_atom: x.Atom = 0,
    targets_atom: x.Atom = 0,
    reply_atom: x.Atom = 0,
    net_supported_atom: x.Atom = 0,
    net_wm_moveresize_atom: x.Atom = 0,
    net_wm_state_atom: x.Atom = 0,
    net_wm_state_max_horz_atom: x.Atom = 0,
    net_wm_state_max_vert_atom: x.Atom = 0,
    net_wm_state_fullscreen_atom: x.Atom = 0,
    net_wm_allowed_actions_atom: x.Atom = 0,
    net_wm_action_minimize_atom: x.Atom = 0,
    net_wm_action_max_horz_atom: x.Atom = 0,
    net_wm_action_max_vert_atom: x.Atom = 0,
    net_wm_action_fullscreen_atom: x.Atom = 0,
    gtk_show_window_menu_atom: x.Atom = 0,
    supports_window_menu: bool = false,
    /// Root pointer coordinates and X11 button of the latest `ButtonPress`,
    /// preserved across batched motion/release events in `Event.Ring`.
    last_button_press: ButtonPress = .{},
};

pub const ButtonPress = struct {
    root_x: i32 = 0,
    root_y: i32 = 0,
    button: u32 = 0,
};

/// Mirrors `TerminalOption.max_clipboard_bytes` (1 MiB) plus null terminator.
pub const selection_capacity = (1 << 20) + 1;

/// Display-global CLIPBOARD/PRIMARY buffers kept in `.bss` separately from
/// `state` so `window_slots` stay small and `state = .{}` never copies 3 MiB.
pub const SelectionState = struct {
    clipboard_owner: x.Window = 0,
    primary_owner: x.Window = 0,
    clipboard_len: usize = 0,
    primary_len: usize = 0,
    read_len: usize = 0,
    clipboard_text: [selection_capacity]u8 = undefined,
    primary_text: [selection_capacity]u8 = undefined,
    read_text: [selection_capacity]u8 = undefined,

    /// Resets the selection owners and lengths, leaving the buffers intact.
    pub fn clear(self: *SelectionState) void {
        self.clipboard_owner = 0;
        self.primary_owner = 0;
        self.clipboard_len = 0;
        self.primary_len = 0;
        self.read_len = 0;
    }
};

pub var state: State = .{};
pub var selection_state: SelectionState = .{};

/// Initialises Xlib, EGL and a core GL context. A forced Wayland choice fails
/// loudly rather than silently starting X11.
pub fn init(choice: Choice) error{ WaylandUnavailable, XlibUnavailable, EglUnavailable, GlInitFailed }!void {
    if (state.phase == .ready) return;
    if (choice.system == .wayland) {
        log.err("this build has no Wayland backend; rebuild with a Wayland backend or choose x11", .{});
        return error.WaylandUnavailable;
    }

    var x11_lib = xlib.load() catch {
        log.err("cannot load {s} at runtime", .{xlib.soname});
        return error.XlibUnavailable;
    };
    errdefer x11_lib.lib.close();
    const display = x11_lib.XOpenDisplay(null) orelse {
        log.err("cannot open the X11 display", .{});
        return error.XlibUnavailable;
    };

    var egl_lib = egl.load() catch {
        log.err("cannot load {s} at runtime", .{egl.soname});
        return error.EglUnavailable;
    };
    errdefer egl_lib.lib.close();

    const edpy = egl_lib.getPlatformDisplay(e.EGL_PLATFORM_X11_EXT, display, null);
    if (edpy == e.EGL_NO_DISPLAY) return error.GlInitFailed;
    var major: e.EGLint = 0;
    var minor: e.EGLint = 0;
    if (egl_lib.eglInitialize(edpy, &major, &minor) == 0) return error.GlInitFailed;
    if (egl_lib.eglBindAPI(e.EGL_OPENGL_API) == 0) return error.GlInitFailed;

    const cfg_attr = [_]e.EGLint{
        e.EGL_SURFACE_TYPE,    e.EGL_WINDOW_BIT,
        e.EGL_RENDERABLE_TYPE, e.EGL_OPENGL_BIT,
        e.EGL_RED_SIZE,        8,
        e.EGL_GREEN_SIZE,      8,
        e.EGL_BLUE_SIZE,       8,
        e.EGL_NONE,
    };
    var config: e.EGLConfig = null;
    var count: e.EGLint = 0;
    if (egl_lib.eglChooseConfig(edpy, &cfg_attr, &config, 1, &count) == 0 or count == 0)
        return error.GlInitFailed;

    var wakeup_fds: [2]posix.fd_t = undefined;
    pipe.open(&wakeup_fds, .{ .CLOEXEC = true, .NONBLOCK = true }) catch |err| {
        log.err("cannot create the wakeup pipe: {}", .{err});
        return error.GlInitFailed;
    };

    state.x11 = x11_lib;
    state.egl = egl_lib;
    state.display = display;
    state.egl_display = edpy;
    state.egl_config = config;
    state.wakeup_read = wakeup_fds[0];
    state.wakeup_write = wakeup_fds[1];
    state.wm_delete_atom = x11_lib.XInternAtom(display, "WM_DELETE_WINDOW", 0);
    state.wm_protocols_atom = x11_lib.XInternAtom(display, "WM_PROTOCOLS", 0);
    state.clipboard_atom = x11_lib.XInternAtom(display, "CLIPBOARD", 0);
    state.utf8_atom = x11_lib.XInternAtom(display, "UTF8_STRING", 0);
    state.targets_atom = x11_lib.XInternAtom(display, "TARGETS", 0);
    state.reply_atom = x11_lib.XInternAtom(display, "SAGARA_SELECTION", 0);
    state.net_supported_atom = x11_lib.XInternAtom(display, "_NET_SUPPORTED", 0);
    state.net_wm_moveresize_atom = x11_lib.XInternAtom(display, "_NET_WM_MOVERESIZE", 0);
    state.net_wm_state_atom = x11_lib.XInternAtom(display, "_NET_WM_STATE", 0);
    state.net_wm_state_max_horz_atom = x11_lib.XInternAtom(display, "_NET_WM_STATE_MAXIMIZED_HORZ", 0);
    state.net_wm_state_max_vert_atom = x11_lib.XInternAtom(display, "_NET_WM_STATE_MAXIMIZED_VERT", 0);
    state.net_wm_state_fullscreen_atom = x11_lib.XInternAtom(display, "_NET_WM_STATE_FULLSCREEN", 0);
    state.net_wm_allowed_actions_atom = x11_lib.XInternAtom(display, "_NET_WM_ALLOWED_ACTIONS", 0);
    state.net_wm_action_minimize_atom = x11_lib.XInternAtom(display, "_NET_WM_ACTION_MINIMIZE", 0);
    state.net_wm_action_max_horz_atom = x11_lib.XInternAtom(display, "_NET_WM_ACTION_MAXIMIZE_HORZ", 0);
    state.net_wm_action_max_vert_atom = x11_lib.XInternAtom(display, "_NET_WM_ACTION_MAXIMIZE_VERT", 0);
    state.net_wm_action_fullscreen_atom = x11_lib.XInternAtom(display, "_NET_WM_ACTION_FULLSCREEN", 0);
    state.gtk_show_window_menu_atom = x11_lib.XInternAtom(display, "_GTK_SHOW_WINDOW_MENU", 0);
    state.supports_window_menu = queryNetSupported(&x11_lib, display, state.net_supported_atom, state.gtk_show_window_menu_atom);
    state.phase = .ready;
    log.info("platform: x11", .{});
}

/// Releases EGL and Xlib. Windows must be destroyed before this call.
pub fn deinit() void {
    if (state.phase != .ready) return;
    // Keep both libraries mapped until every native call is done. libEGL can
    // hold the last reference to libX11 through its GLX/DRI driver, so closing
    // it first may unmap Xlib before XCloseDisplay jumps into it.
    if (state.egl) |lib| {
        if (state.context != null) _ = lib.eglDestroyContext(state.egl_display, state.context);
        _ = lib.eglTerminate(state.egl_display);
    }
    if (state.x11) |lib| {
        if (state.display) |display| _ = lib.XCloseDisplay(display);
    }
    if (state.egl) |*lib| lib.lib.close();
    if (state.x11) |*lib| lib.lib.close();
    if (state.wakeup_read >= 0) _ = system.close(state.wakeup_read);
    if (state.wakeup_write >= 0) _ = system.close(state.wakeup_write);
    selection_state.clear();
    state = .{};
}

/// GLAD resolves GL symbols through EGL at runtime.
fn gladLoader(name: [*c]const u8) callconv(.c) ?*anyopaque {
    const proc = state.egl.?.eglGetProcAddress(name);
    if (proc == null) return null;
    const p: *const anyopaque = @ptrCast(proc);
    return @constCast(p);
}

/// GLAD resolves GL symbols through the EGL display at runtime.
pub fn getProcAddress() gl.GLADloadproc {
    return &gladLoader;
}

/// Platform-global wakeup from the pty worker or config watcher. Writes one
/// byte to a nonblocking pipe that `waitEvents` polls.
pub fn postWakeup() void {
    if (state.wakeup_write < 0) return;
    const b: [1]u8 = .{1};
    _ = system.write(state.wakeup_write, &b, 1);
}

/// Processes pending X11 events without blocking.
pub fn pollEvents() void {
    if (state.phase == .ready) x11_events.pump();
}

/// Blocks in poll() on the X11 connection and the wakeup pipe, so an idle
/// window does not spin. Pending X events are translated into the ring.
pub fn waitEvents(timeout_ms: ?f64) void {
    if (state.phase != .ready) return;
    const lib = &state.x11.?;
    const display = state.display.?;
    if (lib.XPending(display) > 0) {
        x11_events.pump();
        return;
    }
    const x_fd = lib.XConnectionNumber(display);
    var fds = [_]system.pollfd{
        .{ .fd = x_fd, .events = system.POLL.IN, .revents = 0 },
        .{ .fd = state.wakeup_read, .events = system.POLL.IN, .revents = 0 },
    };
    const ms: c_int = if (timeout_ms) |t|
        @intFromFloat(@max(0.0, @min(t, 60000.0)))
    else
        -1;
    _ = system.poll(&fds, fds.len, ms);
    if (fds[1].revents & system.POLL.IN != 0) {
        var buf: [64]u8 = undefined;
        while (true) {
            const n = system.read(state.wakeup_read, &buf, buf.len);
            if (n <= 0) break;
        }
    }
    if (fds[0].revents & system.POLL.IN != 0 or lib.XPending(display) > 0)
        x11_events.pump();
}

/// Monotonic clock in seconds, from the caller's Io.
pub fn now(io: std.Io) f64 {
    const ns = std.Io.Clock.Timestamp.now(io, .awake).raw.toNanoseconds();
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_s;
}

/// Placeholder until XRandR is wired. It only seeds the frame latch.
pub fn primaryRefreshHz() ?u32 {
    return 60;
}

/// Whether a key is currently held on the X11 display.
pub fn isKeyDown(window: Window, k: input_key.Key) bool {
    _ = window;
    const sym = key.toKeysym(k) orelse return false;
    const lib = &state.x11.?;
    const code = lib.XKeysymToKeycode(state.display.?, sym);
    if (code == 0) return false;
    var map: [32]u8 = undefined;
    _ = lib.XQueryKeymap(state.display.?, &map);
    return (map[code / 8] & (@as(u8, 1) << @intCast(code % 8))) != 0;
}

/// Appends an event to the process-wide ring.
pub fn pushEvent(event: Event) void {
    state.event_ring.push(event);
}

/// Copies the oldest queued event into `out`, returning false when empty.
pub fn nextEvent(out: *Event) bool {
    return state.event_ring.next(out);
}

/// Returns and resets the count of events dropped by a full ring.
pub fn takeDropped() u32 {
    return state.event_ring.takeDropped();
}

/// Readies a hidden GL context for renderer tests, skipping without a display.
pub fn testGlContext() !void {
    if (!builtin.is_test) @compileError("testGlContext is for tests only");
    if (state.test_context != null) {
        _ = state.egl.?.eglMakeCurrent(state.egl_display, state.test_surface, state.test_surface, state.test_context);
        return;
    }
    if (state.phase == .none) {
        init(.{ .system = .x11, .forced = false }) catch return error.SkipZigTest;
    }
    const win = createWindow(.{ .width = 1, .height = 1, .title = "test" }) catch return error.SkipZigTest;
    const impl: *X11Window = @ptrCast(@alignCast(win.impl));
    state.test_surface = impl.surface;
    state.test_context = impl.context;
    if (gl.gladLoadGLLoader(getProcAddress()) == 0) return error.GladLoadFailed;
    var profile: c_int = 0;
    gl.getIntegerv(gl.CONTEXT_PROFILE_MASK, &profile);
    if (profile & gl.CONTEXT_CORE_PROFILE_BIT == 0)
        log.warn("got compatibility profile, not core", .{});
}

/// Injects a synthetic key press into the ring for tests.
pub fn testKeyEvent(window: Window, k: input_key.Key) void {
    if (!builtin.is_test) @compileError("testKeyEvent is for tests only");
    // A real XKeyEvent cannot be safely synthesized (XLookupString needs the
    // full event state Xlib fills in on XNextEvent), so inject the translated
    // key straight into the ring, mirroring GLFW's callback-based helper.
    const sym = key.toKeysym(k) orelse return;
    if (key.fromKeysym(sym) == null) return;
    pushEvent(.{ .key = .{
        .window = window,
        .key = k,
        .mods = .{},
        .action = .press,
    } });
}

/// Creates a window in a free slot and prepares its EGL context.
pub fn createWindow(option: X11Window.InitOption) error{ PlatformNotInitialised, TooManyWindows, WindowCreatedFailed, SurfaceFailed, ContextFailed, MakeCurrentFailed, GladLoadFailed }!Window {
    if (state.phase != .ready) return error.PlatformNotInitialised;
    var slot: ?usize = null;
    for (state.window_used, 0..) |used, i| {
        if (!used) {
            slot = i;
            break;
        }
    }
    const index = slot orelse return error.TooManyWindows;
    const impl = &state.window_slots[index];
    try impl.init(option);
    state.window_used[index] = true;
    return .{ .impl = @ptrCast(impl) };
}

/// Destroys the window and frees its backend slot.
pub fn destroyWindow(window: Window) void {
    const impl: *X11Window = @ptrCast(@alignCast(window.impl));
    for (state.window_used, 0..) |used, i| {
        if (used and &state.window_slots[i] == impl) {
            state.window_used[i] = false;
            break;
        }
    }
    impl.deinit();
}

fn implOf(window: Window) *X11Window {
    return @ptrCast(@alignCast(window.impl));
}

/// Associates an application pointer with the window.
pub fn windowSetContext(window: Window, ptr: ?*anyopaque) void {
    implOf(window).context_ptr = ptr;
}

/// The application pointer set on the window.
pub fn windowGetContext(window: Window) ?*anyopaque {
    return implOf(window).context_ptr;
}

/// Sets the title shown by the desktop.
pub fn windowSetTitle(window: Window, title: [:0]const u8) void {
    implOf(window).setTitle(title);
}

/// Updates the requested decoration preference.
pub fn windowSetDecorations(window: Window, pref: chrome.Decoration.Preference) void {
    implOf(window).setDecorations(pref);
}

/// The active decoration mode for the window.
pub fn windowDecorationMode(window: Window) chrome.Decoration.Mode {
    return implOf(window).decoration_mode;
}

/// The current window-manager state flags for the window.
pub fn windowState(window: Window) chrome.State {
    return implOf(window).window_state;
}

/// The window-manager actions supported for the window.
pub fn windowWmCapabilities(window: Window) chrome.Capabilities {
    return implOf(window).wm_capabilities;
}

/// Reserved OS-drawn chrome insets (always zero on X11).
pub fn windowChromeInsets(_: Window) chrome.Insets {
    return .zero;
}

/// Hands off an interactive move to the window manager via `_NET_WM_MOVERESIZE`.
pub fn windowStartMove(window: Window) void {
    implOf(window).startMove();
}

/// Hands off an interactive edge or corner resize via `_NET_WM_MOVERESIZE`.
pub fn windowStartResize(window: Window, edge: chrome.ResizeEdge) void {
    implOf(window).startResize(edge);
}

/// Iconifies the window.
pub fn windowMinimize(window: Window) void {
    implOf(window).minimize();
}

/// Maximizes or unmaximizes the window via `_NET_WM_STATE`.
pub fn windowSetMaximized(window: Window, maximized: bool) void {
    implOf(window).setMaximized(maximized);
}

/// Enters or exits fullscreen mode via `_NET_WM_STATE`.
pub fn windowSetFullscreen(window: Window, fullscreen: bool) void {
    implOf(window).setFullscreen(fullscreen);
}

/// Opens the window manager's context menu where `_GTK_SHOW_WINDOW_MENU` is advertised.
pub fn windowShowWindowMenu(window: Window, x_pos: f64, y_pos: f64) void {
    implOf(window).showWindowMenu(x_pos, y_pos);
}

fn queryNetSupported(lib: *const xlib.Xlib, display: *x.Display, net_supported: x.Atom, target: x.Atom) bool {
    if (net_supported == 0 or target == 0) return false;
    const root = lib.XDefaultRootWindow(display);
    var actual_type: x.Atom = 0;
    var actual_format: c_int = 0;
    var nitems: c_ulong = 0;
    var bytes_after: c_ulong = 0;
    var prop: [*c]u8 = null;
    const status = lib.XGetWindowProperty(
        display,
        root,
        net_supported,
        0,
        256,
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
    if (status != x.Success or actual_format != 32 or prop == null or nitems == 0) return false;
    const atoms: [*]const x.Atom = @ptrCast(@alignCast(prop));
    for (atoms[0..@intCast(nitems)]) |atom| {
        if (atom == target) return true;
    }
    return false;
}

/// Whether the window system has asked the window to close.
pub fn windowShouldClose(window: Window) bool {
    return implOf(window).should_close;
}

/// Marks the window to close on the next event loop pass.
pub fn windowSetShouldClose(window: Window, set: bool) void {
    implOf(window).should_close = set;
}

/// Presents the rendered frame.
pub fn windowSwapBuffers(window: Window) void {
    implOf(window).swapBuffers();
}

/// The drawable size in pixels, converted to `T`.
pub fn windowFramebufferSize(window: Window, comptime T: type) Dimension(T) {
    return implOf(window).framebufferSize(T);
}

/// The scale from logical to device pixels.
pub fn windowContentScale(window: Window) Dimension(f32) {
    return implOf(window).contentScale();
}

/// Whether the window currently has input focus.
pub fn windowFocused(window: Window) bool {
    return implOf(window).focused;
}

/// Sets the smallest size the user may resize to.
pub fn windowSetMinimumSize(window: Window, size: Window.MinimumSize) void {
    implOf(window).setMinimumSize(size);
}

/// Shows the given standard cursor over the window.
pub fn windowSetPointerShape(window: Window, shape: Window.PointerShape) void {
    implOf(window).setPointerShape(shape);
}

/// Shows or hides the pointer over the window.
pub fn windowSetPointerVisible(window: Window, visible: bool) void {
    implOf(window).setPointerVisible(visible);
}

/// Sets the CLIPBOARD selection to the given text.
pub fn windowSetClipboard(window: Window, text: [:0]const u8) void {
    implOf(window).setClipboard(text);
}

/// The CLIPBOARD text, or null when the selection is empty.
pub fn windowGetClipboard(window: Window) ?[:0]const u8 {
    return implOf(window).getClipboard();
}

/// The PRIMARY selection, or null when unavailable.
pub fn windowGetPrimarySelection(window: Window) ?[:0]const u8 {
    return implOf(window).getPrimarySelection();
}

/// Sets PRIMARY where supported, returning false when unavailable.
pub fn windowSetPrimarySelection(window: Window, text: [:0]const u8) bool {
    return implOf(window).setPrimarySelection(text);
}

/// Asks the desktop to draw attention to the window.
pub fn windowRequestAttention(window: Window) void {
    implOf(window).requestAttention();
}

/// Rings the audible bell at the given volume.
pub fn windowRingBell(window: Window, volume: f32) void {
    implOf(window).ringBell(volume);
}

comptime {
    if (@sizeOf(State) != 16_160 or @alignOf(State) != 8)
        @compileError("x11 backend state layout changed; recheck selection buffers");
    if (@offsetOf(State, "window_slots") != 14_968)
        @compileError("x11 backend window_slots offset changed");
}
