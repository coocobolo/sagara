//! The window handle the platform interface hands to the application. No
//! backend type appears here: `impl` is an opaque pointer that the selected
//! backend casts to its own window struct. Every method is a thin delegation
//! to that backend.

const backend = @import("backend.zig").selected;
const chrome = @import("../chrome.zig");
const Dimension = @import("../dimension.zig").Dimension;

const Window = @This();

/// The pointer shapes a window can show.
pub const PointerShape = enum(u8) {
    arrow,
    hand,
    text,
    n_resize,
    s_resize,
    e_resize,
    w_resize,
    ne_resize,
    nw_resize,
    se_resize,
    sw_resize,

    /// The resize cursor corresponding to a window edge or corner.
    pub fn fromResizeEdge(edge: chrome.ResizeEdge) PointerShape {
        return switch (edge) {
            .top => .n_resize,
            .bottom => .s_resize,
            .left => .w_resize,
            .right => .e_resize,
            .top_left => .nw_resize,
            .top_right => .ne_resize,
            .bottom_left => .sw_resize,
            .bottom_right => .se_resize,
        };
    }
};

impl: *anyopaque,

/// The smallest size the user may resize a window to.
pub const MinimumSize = struct {
    width: u16,
    height: u16,
};

/// The size, title, and decoration preference requested for a new window.
pub const Options = struct {
    width: u16,
    height: u16,
    title: [:0]const u8,
    decorations: chrome.Decoration.Preference = .auto,
};

/// Destroys the window and releases its backend slot.
pub fn deinit(self: Window) void {
    backend.destroyWindow(self);
}

/// Associates an application pointer with the window.
pub fn setContext(self: Window, ptr: ?*anyopaque) void {
    backend.windowSetContext(self, ptr);
}

/// The application pointer set with setContext, or null.
pub fn getContext(self: Window) ?*anyopaque {
    return backend.windowGetContext(self);
}

/// Sets the title shown by the desktop.
pub fn setTitle(self: Window, title: [:0]const u8) void {
    backend.windowSetTitle(self, title);
}

/// Updates the requested decoration preference where supported.
pub fn setDecorations(self: Window, pref: chrome.Decoration.Preference) void {
    backend.windowSetDecorations(self, pref);
}

/// The active decoration mode resolved by the backend and compositor.
pub fn decorationMode(self: Window) chrome.Decoration.Mode {
    return backend.windowDecorationMode(self);
}

/// The current compositor/window-manager state flags for the window.
pub fn windowState(self: Window) chrome.State {
    return backend.windowState(self);
}

/// The window-manager actions supported for the window.
pub fn wmCapabilities(self: Window) chrome.Capabilities {
    return backend.windowWmCapabilities(self);
}

/// Logical-pixel insets reserved for OS-drawn chrome elements (e.g. macOS traffic lights).
pub fn chromeInsets(self: Window) chrome.Insets {
    return backend.windowChromeInsets(self);
}

/// Hands off an interactive window move to the compositor or window manager.
pub fn startMove(self: Window) void {
    backend.windowStartMove(self);
}

/// Hands off an interactive edge or corner resize to the compositor or window manager.
pub fn startResize(self: Window, edge: chrome.ResizeEdge) void {
    backend.windowStartResize(self, edge);
}

/// Minimizes or iconifies the window where supported.
pub fn minimize(self: Window) void {
    backend.windowMinimize(self);
}

/// Maximizes or unmaximizes the window where supported.
pub fn setMaximized(self: Window, maximized: bool) void {
    backend.windowSetMaximized(self, maximized);
}

/// Enters or exits fullscreen mode where supported.
pub fn setFullscreen(self: Window, fullscreen: bool) void {
    backend.windowSetFullscreen(self, fullscreen);
}

/// Opens the native window-manager context menu at the given logical coordinates.
pub fn showWindowMenu(self: Window, x: f64, y: f64) void {
    backend.windowShowWindowMenu(self, x, y);
}

/// Whether the window system has asked the window to close.
pub fn shouldClose(self: Window) bool {
    return backend.windowShouldClose(self);
}

/// Marks the window to close on the next event loop pass.
pub fn setShouldClose(self: Window, set: bool) void {
    backend.windowSetShouldClose(self, set);
}

/// Presents the rendered frame.
pub fn swapBuffers(self: Window) void {
    backend.windowSwapBuffers(self);
}

/// The drawable size in pixels, converted to T.
pub fn framebufferSize(self: Window, comptime T: type) Dimension(T) {
    return backend.windowFramebufferSize(self, T);
}

/// The scale from logical to device pixels.
pub fn contentScale(self: Window) Dimension(f32) {
    return backend.windowContentScale(self);
}

/// Whether the window currently has input focus.
pub fn focused(self: Window) bool {
    return backend.windowFocused(self);
}

/// Sets the smallest size the user may resize to.
pub fn setMinimumSize(self: Window, size: MinimumSize) void {
    backend.windowSetMinimumSize(self, size);
}

/// Shows the given standard cursor while the pointer is over the window.
pub fn setPointerShape(self: Window, shape: PointerShape) void {
    backend.windowSetPointerShape(self, shape);
}

/// Shows or hides the pointer over the window.
pub fn setPointerVisible(self: Window, visible: bool) void {
    backend.windowSetPointerVisible(self, visible);
}

/// Sets the CLIPBOARD selection to the given text.
pub fn setClipboard(self: Window, text: [:0]const u8) void {
    backend.windowSetClipboard(self, text);
}

/// The CLIPBOARD selection, or null when it holds no text. The pointer is
/// owned by the backend and stays valid until the next clipboard call.
pub fn getClipboard(self: Window) ?[:0]const u8 {
    return backend.windowGetClipboard(self);
}

/// The PRIMARY selection where the platform provides one.
pub fn getPrimarySelection(self: Window) ?[:0]const u8 {
    return backend.windowGetPrimarySelection(self);
}

/// Sets PRIMARY where supported, returning false when it is unavailable.
pub fn setPrimarySelection(self: Window, text: [:0]const u8) bool {
    return backend.windowSetPrimarySelection(self, text);
}

/// Asks the desktop to draw attention to the window.
pub fn requestAttention(self: Window) void {
    backend.windowRequestAttention(self);
}

/// Rings the audible bell where available, otherwise asks for attention.
/// Volume is clamped to zero through one.
pub fn ringBell(self: Window, volume: f32) void {
    backend.windowRingBell(self, volume);
}

comptime {
    if (@sizeOf(Window) != 8)
        @compileError("platform.Window layout changed; recheck backend handles");
}
