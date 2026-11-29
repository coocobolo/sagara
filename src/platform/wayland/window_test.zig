//! Tests for Wayland platform choice and window lifecycle.

const std = @import("std");
const testing = std.testing;

const backend = @import("backend.zig");
const chrome = @import("../../chrome.zig");
const proto = @import("proto.zig");
const WaylandWindow = @import("WaylandWindow.zig");

const selected = @import("build_options").platform_backend;
const selected_wayland = std.mem.eql(u8, selected, "wayland");

test "Wayland choose: auto and wayland select wayland; forced x11 fails loudly at init" {
    const auto_choice = backend.choose(.auto, true);
    try testing.expectEqual(backend.System.wayland, auto_choice.system);
    try testing.expect(!auto_choice.forced);

    const wl_choice = backend.choose(.wayland, false);
    try testing.expectEqual(backend.System.wayland, wl_choice.system);
    try testing.expect(wl_choice.forced);

    const x11_choice = backend.choose(.x11, true);
    try testing.expectEqual(backend.System.x11, x11_choice.system);
    try testing.expect(x11_choice.forced);

    if (!selected_wayland) return;
    try testing.expectError(error.X11Unavailable, backend.init(x11_choice));
}

test "Wayland window lifecycle: create, title, size, wakeup, poll, destroy" {
    if (!selected_wayland) return;

    const was_ready = backend.state.phase == .ready;
    if (!was_ready) {
        backend.init(.{ .system = .wayland, .forced = false }) catch return error.SkipZigTest;
    }
    defer if (!was_ready) backend.deinit();

    const win = try backend.createWindow(.{
        .width = 320,
        .height = 240,
        .title = "sagara-wayland-test",
    });
    defer backend.destroyWindow(win);

    var ctx_val: u32 = 42;
    backend.windowSetContext(win, &ctx_val);
    try testing.expectEqual(@as(?*anyopaque, &ctx_val), backend.windowGetContext(win));

    backend.windowSetTitle(win, "sagara-wayland-renamed");
    backend.windowSetMinimumSize(win, .{ .width = 100, .height = 80 });
    try testing.expect(!backend.windowShouldClose(win));
    backend.windowSetShouldClose(win, true);
    try testing.expect(backend.windowShouldClose(win));

    const fb = backend.windowFramebufferSize(win, u32);
    try testing.expect(fb.width >= 1 and fb.height >= 1);
    const scale = backend.windowContentScale(win);
    try testing.expect(scale.width > 0 and scale.height > 0);

    backend.postWakeup();
    backend.waitEvents(10.0);
    backend.pollEvents();
    backend.windowSwapBuffers(win);
}

test "Wayland: toplevel states, capabilities, and decoration configure resolution" {
    const st = WaylandWindow.parseToplevelStates(&.{
        proto.xdg_toplevel.state_activated,
        proto.xdg_toplevel.state_maximized,
        proto.xdg_toplevel.state_tiled_left,
    });
    try testing.expect(st.activated);
    try testing.expect(st.maximized);
    try testing.expect(!st.fullscreen);
    try testing.expect(st.tiled_left);
    try testing.expect(!st.isResizableChrome());

    const caps = WaylandWindow.parseWmCapabilities(&.{
        proto.xdg_toplevel.wm_capability_fullscreen,
        proto.xdg_toplevel.wm_capability_window_menu,
    });
    try testing.expect(!caps.minimize);
    try testing.expect(!caps.maximize);
    try testing.expect(caps.fullscreen);
    try testing.expect(caps.window_menu);

    try testing.expectEqual(
        chrome.Decoration.Mode.server,
        WaylandWindow.resolveDecorationConfigure(.auto, proto.xdg_toplevel_decoration.mode_server_side),
    );
    try testing.expectEqual(
        chrome.Decoration.Mode.client,
        WaylandWindow.resolveDecorationConfigure(.auto, proto.xdg_toplevel_decoration.mode_client_side),
    );
    try testing.expectEqual(
        chrome.Decoration.Mode.none,
        WaylandWindow.resolveDecorationConfigure(.none, proto.xdg_toplevel_decoration.mode_client_side),
    );
    try testing.expectEqual(proto.xdg_toplevel.resize_edge_bottom_right, WaylandWindow.resizeEdgeWire(.bottom_right));
}
