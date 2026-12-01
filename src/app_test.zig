//! App-level size/alignment invariants, host-event guards, and integration
//! tests (OSC 52 clipboard round trips, focus gating, driver dispatch, and
//! config reload arena isolation).

const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const system = posix.system;

const sagara = @import("root.zig");
const App = @import("App.zig");
const KitOverlay = @import("KitOverlay.zig");
const Modal = @import("Modal.zig");
const Config = @import("config/Config.zig");
const Hyperlink = @import("config/hyperlink.zig").Hyperlink;
const Loaded = @import("config/Loaded.zig");
const overlay_config = @import("config/overlay.zig");
const latency_trace = sagara.driver.latency_trace;
const alert_dialog = @import("kit/alert_dialog.zig");
const Platform = @import("platform/Platform.zig");
const Choice = @import("platform/root.zig").Choice;
const Window = @import("platform/Window.zig");
const Blur = @import("renderer/root.zig").Blur;
const Theme = sagara.terminal.Theme;

test "App: core struct size invariants" {
    const testing = std.testing;
    try testing.expectEqual(@as(usize, 56), @sizeOf(Blur.SceneKey));
    try testing.expectEqual(@as(usize, 8), @sizeOf(Window));
}

test "production Frame: URL snapshot size and alignment" {
    const testing = std.testing;
    try testing.expectEqual(@as(usize, 36520), @sizeOf(App.FrameType));
    try testing.expectEqual(@as(usize, 8), @alignOf(App.FrameType));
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

test "App: focus loss finalizes a drag and clears held buttons" {
    const testing = std.testing;

    var selection: sagara.Selection = .empty;
    var pointer: App.Pointer = .{};
    selection.phase = .dragging;
    selection.range.start.set(1, 2, 0);
    selection.range.end.set(3, 4, 0);
    pointer.held.press(.left);
    pointer.held.press(.middle);
    App.finalizeFocusLoss(&selection, &pointer);
    try testing.expectEqual(sagara.Selection.Phase.selected, selection.phase);
    try testing.expect(pointer.held.dragged() == null);

    // A press with no drag extent leaves nothing selected.
    selection = .empty;
    selection.phase = .dragging;
    pointer.held = .{};
    pointer.held.press(.left);
    App.finalizeFocusLoss(&selection, &pointer);
    try testing.expectEqual(sagara.Selection.Phase.none, selection.phase);
    try testing.expect(pointer.held.dragged() == null);

    // An existing selection survives contact loss unchanged.
    selection = .empty;
    selection.phase = .selected;
    selection.range.start.set(1, 2, 0);
    selection.range.end.set(1, 5, 0);
    pointer.held = .{};
    pointer.held.press(.right);
    App.finalizeFocusLoss(&selection, &pointer);
    try testing.expectEqual(sagara.Selection.Phase.selected, selection.phase);
    try testing.expect(pointer.held.dragged() == null);
}

test "App: cursor leave keeps the drag gate open for re-entry" {
    const testing = std.testing;

    var selection: sagara.Selection = .empty;
    var pointer: App.Pointer = .{};
    selection.phase = .dragging;
    selection.range.start.set(1, 2, 0);
    selection.range.end.set(3, 4, 0);
    pointer.held.press(.left);

    // The button is still held after the pointer leaves and comes back, so
    // the next motion must still extend the selection.
    try testing.expect(App.canExtendDrag(&selection, &pointer));
    try testing.expectEqual(sagara.Selection.Phase.dragging, selection.phase);
    try testing.expect(pointer.held.isHeld(.left));

    // Focus loss, unlike cursor leave, does end the drag.
    App.finalizeFocusLoss(&selection, &pointer);
    try testing.expect(!App.canExtendDrag(&selection, &pointer));
}

test "App: next press replaces a stale drag range after an unobserved release" {
    const testing = std.testing;

    var selection: sagara.Selection = .empty;
    var pointer: App.Pointer = .{};
    selection.phase = .dragging;
    selection.range.start.set(1, 2, 0);
    selection.range.end.set(3, 4, 0);
    pointer.held.press(.left);

    // Without pointer capture, an unobserved release outside leaves the drag
    // active until the next click arrives.
    try testing.expect(App.canExtendDrag(&selection, &pointer));
    try testing.expect(selection.dragged());

    // The next press overwrites both endpoints with the new anchor, clearing
    // the stale range.
    App.resetDragRange(&selection, 6, 1, 2);
    try testing.expect(!selection.dragged());
    try testing.expectEqual(@as(i32, 6), selection.range.start.row);
    try testing.expectEqual(@as(u16, 1), selection.range.start.col);
    try testing.expectEqual(@as(i64, 2), selection.range.start.captured_scroll_gen);
    try testing.expectEqual(selection.range.start, selection.range.end);
}

test "App: selection release finalizes a drag even when Shift or reporting changed" {
    const testing = std.testing;
    const Event = App.SelectionEvent;

    try testing.expectEqual(Event.press, App.selectionAction(.left, true, true, false, false, false));
    try testing.expectEqual(Event.press, App.selectionAction(.left, true, true, true, true, false));
    try testing.expectEqual(Event.ignore, App.selectionAction(.left, true, true, true, false, false));
    try testing.expectEqual(Event.ignore, App.selectionAction(.left, true, false, false, false, false));
    try testing.expectEqual(Event.ignore, App.selectionAction(.left, true, true, false, false, true));
    try testing.expectEqual(Event.ignore, App.selectionAction(.right, true, true, false, false, false));
    // The regression: Shift-assisted press under mouse reporting, Shift
    // released before the mouse button.
    try testing.expectEqual(Event.release, App.selectionAction(.left, false, true, true, false, false));
    try testing.expectEqual(Event.release, App.selectionAction(.left, false, false, true, false, false));
    try testing.expectEqual(Event.release, App.selectionAction(.right, false, true, false, false, false));
}

test "windowTitle: configured text wins, then the program's title, then the default" {
    try std.testing.expectEqualStrings("fixed", App.windowTitle("fixed", "vim"));
    try std.testing.expectEqualStrings("fixed", App.windowTitle("fixed", ""));
    try std.testing.expectEqualStrings("vim", App.windowTitle(null, "vim"));
    try std.testing.expectEqualStrings(Config.Window.default_title, App.windowTitle(null, ""));
}

test "Driver: single and threaded polymorphic dispatch" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var sv_single: [2]posix.fd_t = undefined;
    try sagara.termio.pipe.openSocketPair(&sv_single, .{ .NONBLOCK = true });
    defer _ = system.close(sv_single[1]);
    const pty_single = sagara.termio.pty.Posix{
        .master = sv_single[0],
        .pid = -1,
        .stdout_read_fd = -1,
        .error_read_fd = -1,
    };

    const driver_options: sagara.driver.Options = .{ .theme = .default, .sync_output_timeout_ms = 150 };
    const single_driver: *App.SingleDriverType = try .create(allocator, testing.io, pty_single, driver_options);
    var driver_s: App.Driver = .{ .single = single_driver };
    defer driver_s.deinit();

    try testing.expectEqual(@as(posix.pid_t, -1), driver_s.getPid());
    try testing.expect(!driver_s.getModes().cursor_keys);
    _ = driver_s.getFrame();

    var sv_multi: [2]posix.fd_t = undefined;
    try sagara.termio.pipe.openSocketPair(&sv_multi, .{ .NONBLOCK = true });
    defer _ = system.close(sv_multi[1]);
    const pty_multi = sagara.termio.pty.Posix{
        .master = sv_multi[0],
        .pid = -1,
        .stdout_read_fd = -1,
        .error_read_fd = -1,
    };

    const threaded_driver = try App.ThreadedDriverType.create(allocator, testing.io, pty_multi, driver_options, latency_trace.none);
    var driver_m: App.Driver = .{ .threaded = threaded_driver };
    defer driver_m.deinit();

    try testing.expectEqual(@as(posix.pid_t, -1), driver_m.getPid());
    try testing.expect(!driver_m.getModes().cursor_keys);
    try testing.expect(!driver_s.hasNewFrame());
    try testing.expect(!driver_m.hasNewFrame());
    _ = driver_m.getFrame();
}

test "App: a config reload starts from the defaults, in its own arena" {
    // reloadConfig builds every config as: base defaults + file, all
    // allocations in a fresh arena. Check both properties on that recipe:
    // the file's allocations are owned by the arena (testing.allocator
    // reports any leak), and a setting removed from the file falls back
    // to the default instead of keeping the previous value.
    const testing = std.testing;
    const gpa = testing.allocator;

    const base: Config = .{
        .font = .{
            .faces = .{ .regular = "/base/regular.ttf" },
            .size = 20,
            .max_size = 96,
            .min_size = 6,
        },
        .keymap = sagara.input.default_keymap,
        .theme = Theme.default,
        .window = .default,
        .scroll = .{},
        .selection = .default,
        .environments = &.{},
    };

    // First load: the file sets the font and rebinds Ctrl+= to quit.
    const family = "/user/font.ttf";
    var first = try Loaded.load(gpa, testing.io, &base, null, &.{.{
        .label = "config",
        .from = .{ .text = .{ .bytes = "[font]\nfile = " ++ family ++ "\n[keybinds]\nctrl+equal = quit\n", .dir = "/" } },
    }});
    defer first.deinit(gpa);
    try testing.expectEqual(null, first.firstError());
    try testing.expectEqualStrings(family, std.mem.span(first.config.font.faces.regular));
    var ctrl_equal_quits = false;
    for (first.config.keymap) |b| {
        if (b.key == .equal and b.mods.ctrl and !b.mods.shift) ctrl_equal_quits = b.action == .quit;
    }
    try testing.expect(ctrl_equal_quits);

    // Reload: the settings were removed from the file. Built from the base
    // again, the config is back to the defaults.
    var second = try Loaded.load(gpa, testing.io, &base, null, &.{.{
        .label = "config",
        .from = .{ .text = .{ .bytes = "", .dir = "/" } },
    }});
    defer second.deinit(gpa);
    try testing.expectEqualStrings("/base/regular.ttf", std.mem.span(second.config.font.faces.regular));
    try testing.expectEqual(base.keymap.ptr, second.config.keymap.ptr);
}

/// Readies the shared GL context used by display tests. A platform value is
/// needed only to reach the backend helper; no GLFW type appears here.
fn readyTestGlContext() !void {
    const probe: Platform = .{ .choice = .{ .system = .x11, .forced = false } };
    try probe.testGlContext();
}

/// A single driver on a socket pair and a real platform window, for OSC 52
/// round trips through `App.serveClipboard`. `child` is the program's end of the
/// pty.
const ClipboardRig = struct {
    driver: App.Driver,
    child: posix.fd_t,
    platform: Platform,
    window: Window,
    buf: *[Modal.max_clipboard_bytes + 1]u8,

    fn init() !ClipboardRig {
        // The backend context helper skips when there is no display.
        try readyTestGlContext();
        const session_type = if (std.c.getenv("XDG_SESSION_TYPE")) |v| std.mem.span(v) else "";
        const wayland_session = std.c.getenv("WAYLAND_DISPLAY") != null or
            std.mem.eql(u8, session_type, "wayland");
        const choice: Choice = Platform.choose(.auto, wayland_session);
        var app_platform: Platform = try .init(choice);
        errdefer app_platform.deinit();
        var win: Window = try app_platform.createWindow(.{ .width = 1, .height = 1, .title = "test" });
        errdefer win.deinit();
        var sv: [2]posix.fd_t = undefined;
        try sagara.termio.pipe.openSocketPair(&sv, .{ .NONBLOCK = true });
        errdefer _ = system.close(sv[1]);
        const pty: sagara.termio.pty.Posix = .{ .master = sv[0], .pid = -1, .stdout_read_fd = -1, .error_read_fd = -1 };
        var driver: App.Driver = .{ .single = try .create(std.testing.allocator, std.testing.io, pty, .{ .theme = .default, .sync_output_timeout_ms = 150 }) };
        errdefer driver.deinit();
        return .{
            .driver = driver,
            .child = sv[1],
            .platform = app_platform,
            .window = win,
            .buf = try std.testing.allocator.create([Modal.max_clipboard_bytes + 1]u8),
        };
    }

    fn deinit(self: *ClipboardRig) void {
        std.testing.allocator.destroy(self.buf);
        self.driver.deinit();
        _ = system.close(self.child);
        self.window.deinit();
        self.platform.deinit();
    }

    /// The program writes `bytes`; returns the request the terminal made.
    fn program(self: *ClipboardRig, bytes: []const u8) !sagara.driver.ClipboardRequest {
        var done: usize = 0;
        var tries: usize = 0;
        while (tries < 10_000) : (tries += 1) {
            if (done < bytes.len) {
                const n = system.write(self.child, bytes[done..].ptr, bytes.len - done);
                if (n > 0) done += @intCast(n);
            }
            const events = try self.driver.pollAndDrain();
            if (events.has(.clipboard)) {
                if (self.driver.takeClipboard(self.buf[0..Modal.max_clipboard_bytes])) |request| return request;
            }
        }
        return error.NoClipboardRequest;
    }

    /// Everything the terminal sent the program, until `len` bytes or none
    /// arrive for a while.
    fn reply(self: *ClipboardRig, out: []u8, len: usize) ![]const u8 {
        var got: usize = 0;
        var idle: usize = 0;
        while (got < len and idle < 1000) {
            const n = system.read(self.child, out[got..].ptr, out.len - got);
            if (n > 0) {
                got += @intCast(n);
                idle = 0;
            } else {
                idle += 1;
                _ = try self.driver.pollAndDrain(); // flushes pending output
            }
        }
        return out[0..got];
    }
};

const clipboard_texts = [_][]const u8{
    "a",
    "hello",
    "line one\nline two\ttabbed",
    "h\u{e9}llo \u{2014} \u{4e16}\u{754c} \u{1f642}",
    "x" ** 10_000,
};

test "OSC 52 ask: Deny replies empty while Allow Once and Always Allow answer or set clipboard" {
    const testing = std.testing;
    var rig: ClipboardRig = try .init();
    defer rig.deinit();
    if (rig.platform.choice.system != .x11) return error.SkipZigTest;
    const kit = try KitOverlay.create(testing.allocator, .{
        .regular = "assets/fonts/Inter-Regular.ttf",
        .medium = "assets/fonts/Inter-Medium.ttf",
        .semibold = "assets/fonts/Inter-SemiBold.ttf",
    }, 1);
    defer kit.destroy(testing.allocator);

    rig.window.setClipboard("secret");
    var body_buf: [alert_dialog.body_capacity]u8 = undefined;
    var out: [64]u8 = undefined;

    // 1. Read under ask -> Deny / Esc returns empty reply immediately.
    const read_1 = try rig.program("\x1b]52;c;?\x07");
    var pending: Modal.PendingClipboard = .{
        .read = .{ .targets = read_1.read.targets, .control_format = read_1.read.control_format },
    };
    try testing.expect(kit.openDialog(Modal.clipboardAskDialogRequest(pending, .warning, null, &body_buf)));
    try testing.expectEqual(Modal.clipboard_deny, kit.dialog.focus);
    try testing.expectEqual(alert_dialog.Outcome.redraw, kit.dialogInput(.dismiss));
    try testing.expect(!kit.dialogTakesInput());
    App.denyPendingClipboard(pending, &rig.driver);
    pending = .none;
    try testing.expectEqualStrings("\x1b]52;c;\x1b\\", try rig.reply(&out, "\x1b]52;c;\x1b\\".len));

    // Finish closing the fading dialog before opening the next one cleanly.
    _ = kit.tick(500);

    // 2. Read under ask -> Allow Once replies with clipboard content without granting session.
    var session: Modal.ClipboardSession = .empty;
    const read_2 = try rig.program("\x1b]52;c;?\x07");
    pending = .{ .read = .{ .targets = read_2.read.targets, .control_format = read_2.read.control_format } };
    try testing.expect(kit.openDialog(Modal.clipboardAskDialogRequest(pending, .warning, "nvim", &body_buf)));
    try testing.expectEqual(
        alert_dialog.Outcome{ .chosen = Modal.clipboard_allow_once },
        kit.dialogInput(.{ .take = Modal.clipboard_allow_once }),
    );
    App.allowPendingClipboard(testing.allocator, pending, rig.buf, &rig.window, &rig.driver);
    try testing.expect(!session.allow_read);
    const want_reply = "\x1b]52;c;c2VjcmV0\x1b\\"; // base64("secret")
    try testing.expectEqualStrings(want_reply, try rig.reply(&out, want_reply.len));

    // 3. Read under ask -> Always Allow grants session permission for future reads.
    const read_3 = try rig.program("\x1b]52;c;?\x07");
    pending = .{ .read = .{ .targets = read_3.read.targets, .control_format = read_3.read.control_format } };
    try testing.expect(kit.openDialog(Modal.clipboardAskDialogRequest(pending, .warning, "nvim", &body_buf)));
    try testing.expectEqual(
        alert_dialog.Outcome{ .chosen = Modal.clipboard_allow_always },
        kit.dialogInput(.{ .take = Modal.clipboard_allow_always }),
    );
    session.grant(pending);
    App.allowPendingClipboard(testing.allocator, pending, rig.buf, &rig.window, &rig.driver);
    try testing.expect(session.allow_read);
    try testing.expect(!session.allow_write);
    try testing.expectEqualStrings(want_reply, try rig.reply(&out, want_reply.len));

    // 4. Write under ask -> Deny keeps clipboard; Allow Once writes staged payload.
    const write_deny = try rig.program("\x1b]52;c;bm9wZQ==\x07"); // "nope"
    pending = .{ .write = .{ .targets = write_deny.write.targets, .len = @intCast(write_deny.write.data.len) } };
    try testing.expect(kit.openDialog(Modal.clipboardAskDialogRequest(pending, .info, null, &body_buf)));
    try testing.expectEqual(alert_dialog.Outcome.redraw, kit.dialogInput(.dismiss));
    App.denyPendingClipboard(pending, &rig.driver);
    try testing.expectEqualStrings("secret", rig.window.getClipboard().?);

    _ = kit.tick(500);
    const write_ok = try rig.program("\x1b]52;c;b2s=\x07"); // "ok"
    pending = .{ .write = .{ .targets = write_ok.write.targets, .len = @intCast(write_ok.write.data.len) } };
    try testing.expect(kit.openDialog(Modal.clipboardAskDialogRequest(pending, .info, null, &body_buf)));
    try testing.expectEqual(
        alert_dialog.Outcome{ .chosen = Modal.clipboard_allow_once },
        kit.dialogInput(.{ .take = Modal.clipboard_allow_once }),
    );
    App.allowPendingClipboard(testing.allocator, pending, rig.buf, &rig.window, &rig.driver);
    try testing.expectEqualStrings("ok", rig.window.getClipboard().?);
}

test "OSC 52 copy: the program's text reaches CLIPBOARD and PRIMARY unchanged" {
    const base64_encoder = std.base64.standard.Encoder;
    var rig: ClipboardRig = try .init();
    defer rig.deinit();
    if (rig.platform.choice.system != .x11) return error.SkipZigTest;
    const allow: Config.Clipboard = .{ .osc52_write = .allow, .osc52_read = .allow };
    var seq: [16 + base64_encoder.calcSize(10_000)]u8 = undefined;

    for (clipboard_texts) |text| for ("cp") |selection| {
        errdefer std.debug.print("selection {c} text {d} bytes\n", .{ selection, text.len });
        const head = try std.fmt.bufPrint(&seq, "\x1b]52;{c};", .{selection});
        const encoded = base64_encoder.encode(seq[head.len..], text);
        seq[head.len + encoded.len] = 0x07;
        const request = try rig.program(seq[0 .. head.len + encoded.len + 1]);
        App.serveClipboard(std.testing.allocator, allow, request, &rig.window, &rig.driver, rig.buf);
        const got = if (selection == 'c') rig.window.getClipboard() else rig.window.getPrimarySelection();
        try std.testing.expectEqualStrings(text, got.?);
    };

    // Refused writes leave the clipboard as it was; so does a NUL byte.
    rig.window.setClipboard("kept");
    const deny: Config.Clipboard = .{ .osc52_write = .deny };
    App.serveClipboard(std.testing.allocator, deny, try rig.program("\x1b]52;c;aGk=\x07"), &rig.window, &rig.driver, rig.buf);
    try std.testing.expectEqualStrings("kept", rig.window.getClipboard().?);
    // The NUL write is refused with a warning, which this test expects.
    const shown = std.testing.log_level;
    std.testing.log_level = .err;
    defer std.testing.log_level = shown;
    App.serveClipboard(std.testing.allocator, allow, try rig.program("\x1b]52;c;aABp\x07"), &rig.window, &rig.driver, rig.buf); // "h\x00i"
    try std.testing.expectEqualStrings("kept", rig.window.getClipboard().?);
}

test "OSC 52 paste: the reply carries the selection's text unchanged" {
    const base64_encoder = std.base64.standard.Encoder;
    var rig: ClipboardRig = try .init();
    defer rig.deinit();
    if (rig.platform.choice.system != .x11) return error.SkipZigTest;
    const allow: Config.Clipboard = .{ .osc52_write = .allow, .osc52_read = .allow };
    var text_z: [10_001]u8 = undefined;
    var out: [32 + base64_encoder.calcSize(10_000)]u8 = undefined;
    var decoded: [10_000]u8 = undefined;

    for (clipboard_texts) |text| for ("cp") |selection| {
        errdefer std.debug.print("selection {c} text {d} bytes\n", .{ selection, text.len });
        @memcpy(text_z[0..text.len], text);
        text_z[text.len] = 0;
        if (selection == 'c') rig.window.setClipboard(text_z[0..text.len :0]) else _ = rig.window.setPrimarySelection(text_z[0..text.len :0]);
        const query = if (selection == 'c') "\x1b]52;c;?\x07" else "\x1b]52;p;?\x07";
        App.serveClipboard(std.testing.allocator, allow, try rig.program(query), &rig.window, &rig.driver, rig.buf);

        const want_len = Modal.readReplyLen(.s7c1t, text.len);
        const reply = try rig.reply(&out, want_len);
        try std.testing.expectEqual(want_len, reply.len);
        const head = if (selection == 'c') "\x1b]52;c;" else "\x1b]52;p;";
        try std.testing.expectEqualStrings(head, reply[0..head.len]);
        try std.testing.expectEqualStrings("\x1b\\", reply[reply.len - 2 ..]);
        const payload = reply[head.len .. reply.len - 2];
        const size = try std.base64.standard.Decoder.calcSizeForSlice(payload);
        try std.base64.standard.Decoder.decode(decoded[0..size], payload);
        try std.testing.expectEqualStrings(text, decoded[0..size]);
    };

    // Refused reads get the empty reply, whatever is in the clipboard.
    rig.window.setClipboard("secret");
    App.serveClipboard(std.testing.allocator, .{}, try rig.program("\x1b]52;c;?\x07"), &rig.window, &rig.driver, rig.buf);
    try std.testing.expectEqualStrings("\x1b]52;c;\x1b\\", try rig.reply(&out, Modal.readReplyLen(.s7c1t, 0)));
}

test "focus gating: unfocused window skips toasts and defers banners until focused" {
    const testing = std.testing;
    try readyTestGlContext();
    const kit = try KitOverlay.create(testing.allocator, .{
        .regular = "assets/fonts/Inter-Regular.ttf",
        .medium = "assets/fonts/Inter-Medium.ttf",
        .semibold = "assets/fonts/Inter-SemiBold.ttf",
    }, 1);
    defer kit.destroy(testing.allocator);

    const toast_cfg: overlay_config.Toast = .{};
    // Unfocused: toast is dropped; banner is deferred rather than shown immediately.
    try testing.expect(!App.pushFocusedToast(kit, false, toast_cfg, "Configuration", "Configuration reloaded", .info));
    try testing.expectEqual(@as(usize, 0), kit.toasts.len);

    var modal: Modal = try .init(testing.allocator, null);
    defer modal.deinit(testing.allocator);
    try testing.expect(!modal.deferOrClearBanner(testing.allocator, false, true, .err, "Config error", "bad key"));
    try testing.expect(!kit.alertShown());
    try testing.expect(modal.pending_banner != null);

    // Gaining focus surfaces the deferred banner once and clears `pending_banner`.
    const banner = modal.takeDeferredBanner(testing.allocator, true, true).?;
    try testing.expect(kit.showAlert(banner.request()));
    try testing.expect(kit.alertShown());
    try testing.expect(modal.pending_banner == null);
    try testing.expectEqual(@as(?Modal.PendingAlert, null), modal.takeDeferredBanner(testing.allocator, true, true));

    // While focused, both toasts and banners show immediately.
    try testing.expect(App.pushFocusedToast(kit, true, toast_cfg, "Configuration", "Configuration reloaded", .info));
    try testing.expectEqual(@as(usize, 1), kit.toasts.len);

    // Disabling banners clears any deferred banner.
    try testing.expect(!modal.deferOrClearBanner(testing.allocator, false, true, .warn, "Config warning", "deprecated"));
    try testing.expect(modal.pending_banner != null);
    try testing.expect(!modal.deferOrClearBanner(testing.allocator, false, false, .warn, "Config warning", "deprecated"));
    try testing.expect(modal.pending_banner == null);
}

test "App: hyperlink scheme allowlist is case-insensitive and gates opening" {
    const testing = std.testing;
    const default_command = if (builtin.os.tag == .macos) "open" else "xdg-open";

    const base: Hyperlink = .{};
    try testing.expectEqualStrings(default_command, sagara.hyperlink.openCommand("https://example.com", base).?);
    try testing.expect(sagara.hyperlink.openCommand("file:///tmp/a", base) == null);
    try testing.expect(sagara.hyperlink.openCommand("ftp://example.com", base) == null);
    try testing.expect(sagara.hyperlink.openCommand("example.com", base) == null);

    var with_file = base;
    with_file.schemes.insert(.file);
    try testing.expectEqualStrings(default_command, sagara.hyperlink.openCommand("FILE:///tmp/a", with_file).?);
    try testing.expectEqualStrings(default_command, sagara.hyperlink.openCommand("HTTP://example.com", with_file).?);

    var disabled = with_file;
    disabled.enabled = false;
    try testing.expect(sagara.hyperlink.openCommand("http://example.com", disabled) == null);

    var custom = with_file;
    custom.open_command = "my-opener";
    try testing.expectEqualStrings("my-opener", sagara.hyperlink.openCommand("http://example.com", custom).?);
}
