//! Neutral window-chrome types shared by config, platform backends, the kit
//! titlebar, and the application. Pure data with no platform or renderer imports.

const std = @import("std");

/// Window decoration preference (requested by config) and active mode (resolved
/// by the platform backend and compositor).
pub const Decoration = struct {
    /// Requested decoration policy (`[window] decorations`).
    pub const Preference = enum(u8) {
        /// Request server-side decorations; fall back to the client panel when
        /// the compositor requires client-side decorations.
        auto,
        /// Request server-side decorations only.
        server,
        /// Always draw the client decoration panel.
        client,
        /// Borderless window with no decoration panel.
        none,
    };

    /// Active decoration mode reported by the platform backend.
    pub const Mode = enum(u8) {
        /// Compositor or window manager draws the titlebar and borders.
        server,
        /// Application draws the decoration panel via the kit.
        client,
        /// Borderless with no decoration panel.
        none,
    };

    /// Resolves a preference when the platform does not support server-side
    /// decorations (for example, Wayland compositors without xdg-decoration).
    pub fn resolveWithoutServer(pref: Preference) Mode {
        return switch (pref) {
            .auto, .client => .client,
            .server, .none => .none,
        };
    }

    /// Resolves a preference when server-side decorations are available.
    pub fn resolveWithServer(pref: Preference) Mode {
        return switch (pref) {
            .auto, .server => .server,
            .client => .client,
            .none => .none,
        };
    }
};

/// The eight resize edges and corners for interactive compositor/WM resizing.
pub const ResizeEdge = enum(u8) {
    top,
    bottom,
    left,
    right,
    top_left,
    top_right,
    bottom_left,
    bottom_right,
};

/// Window state flags reported by the compositor or window manager.
pub const State = packed struct(u8) {
    activated: bool = false,
    maximized: bool = false,
    fullscreen: bool = false,
    tiled_left: bool = false,
    tiled_right: bool = false,
    tiled_top: bool = false,
    tiled_bottom: bool = false,
    _: u1 = 0,

    pub const empty: State = .{};

    /// Whether any edge is tiled by the compositor or window manager.
    pub fn isTiled(self: State) bool {
        return self.tiled_left or self.tiled_right or self.tiled_top or self.tiled_bottom;
    }

    /// Whether interactive resize borders should be active (floating window).
    pub fn isResizableChrome(self: State) bool {
        return !self.maximized and !self.fullscreen and !self.isTiled();
    }

    /// Structural equality across all state bits.
    pub fn eql(self: State, other: State) bool {
        return @as(u8, @bitCast(self)) == @as(u8, @bitCast(other));
    }
};

/// Window-manager actions supported for the current window.
pub const Capabilities = packed struct(u8) {
    minimize: bool = true,
    maximize: bool = true,
    fullscreen: bool = true,
    window_menu: bool = false,
    _: u4 = 0,

    pub const default: Capabilities = .{};

    /// Structural equality across all capability bits.
    pub fn eql(self: Capabilities, other: Capabilities) bool {
        return @as(u8, @bitCast(self)) == @as(u8, @bitCast(other));
    }
};

/// Logical-pixel insets reserved for OS-drawn chrome elements (for example,
/// native macOS traffic-light buttons under a transparent titlebar).
pub const Insets = struct {
    top: f32 = 0,
    left: f32 = 0,
    right: f32 = 0,

    pub const zero: Insets = .{};

    /// Whether the OS draws native window buttons inside the bar.
    pub fn hasNativeControls(self: Insets) bool {
        return self.left > 0 or self.right > 0;
    }

    /// Structural equality across all inset edges.
    pub fn eql(self: Insets, other: Insets) bool {
        return self.top == other.top and self.left == other.left and self.right == other.right;
    }
};
