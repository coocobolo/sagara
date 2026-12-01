//! Unit tests for `Modal` — quit confirmation, OSC 52 clipboard policy and
//! reply framing, dialog key routing, outcome transitions, and banner deferral.
//! Pure state machine tests: need no window or GL context.

const std = @import("std");

const Config = @import("config/Config.zig");
const ClipboardRequest = @import("driver/root.zig").ClipboardRequest;
const kit_alert = @import("kit/alert.zig");
const alert_dialog = @import("kit/alert_dialog.zig");
const icons = @import("kit/icons.zig");
const Modal = @import("Modal.zig");

test "Modal.clipboardAction: writes and reads follow the policy" {
    const write: ClipboardRequest = .{ .write = .{ .targets = .{ .clipboard = true }, .data = "hi" } };
    const primary: ClipboardRequest = .{ .write = .{ .targets = .{ .primary = true }, .data = "hi" } };
    const both: ClipboardRequest = .{ .write = .{ .targets = .{ .clipboard = true, .primary = true }, .data = "" } };
    const read: ClipboardRequest = .{ .read = .{ .targets = .{ .clipboard = true }, .control_format = .s7c1t } };
    const allow_all: Config.Clipboard = .{ .osc52_write = .allow, .osc52_read = .allow };
    const deny_all: Config.Clipboard = .{ .osc52_write = .deny, .osc52_read = .deny };
    const ask_all: Config.Clipboard = .{ .osc52_write = .ask, .osc52_read = .ask };

    try std.testing.expectEqual(Modal.ClipboardAction{ .set = .{ .clipboard = true } }, Modal.clipboardAction(allow_all, write));
    try std.testing.expectEqual(Modal.ClipboardAction{ .set = .{ .primary = true } }, Modal.clipboardAction(allow_all, primary));
    try std.testing.expectEqual(Modal.ClipboardAction{ .set = .{ .clipboard = true, .primary = true } }, Modal.clipboardAction(allow_all, both));
    try std.testing.expectEqual(Modal.ClipboardAction.ignore, Modal.clipboardAction(deny_all, write));
    try std.testing.expectEqual(Modal.ClipboardAction{ .ask_write = .{ .clipboard = true } }, Modal.clipboardAction(ask_all, write));
    try std.testing.expectEqual(Modal.ClipboardAction{ .reply_selection = .{ .clipboard = true } }, Modal.clipboardAction(allow_all, read));
    try std.testing.expectEqual(Modal.ClipboardAction.reply_empty, Modal.clipboardAction(deny_all, read));
    try std.testing.expectEqual(Modal.ClipboardAction.reply_empty, Modal.clipboardAction(.{}, read)); // the default
    try std.testing.expectEqual(Modal.ClipboardAction{ .ask_read = .{ .clipboard = true } }, Modal.clipboardAction(ask_all, read));

    // Per-window session permission promotes `.ask` -> `.allow` per direction,
    // without overriding explicit `.deny`.
    const session_read: Modal.ClipboardSession = .{ .allow_read = true };
    try std.testing.expectEqual(
        Config.Clipboard{ .osc52_write = .ask, .osc52_read = .allow },
        Modal.effectiveClipboardPolicy(ask_all, session_read),
    );
    try std.testing.expectEqual(
        Config.Clipboard{ .osc52_write = .deny, .osc52_read = .deny },
        Modal.effectiveClipboardPolicy(deny_all, .{ .allow_write = true, .allow_read = true }),
    );
}

test "Modal.clipboardAskDialogRequest: copy, focus safety, and icons" {
    const testing = std.testing;
    var buf: [alert_dialog.body_capacity]u8 = undefined;

    const read_req: Modal.PendingClipboard = .{ .read = .{ .targets = .{ .clipboard = true }, .control_format = .s7c1t } };
    try testing.expectEqualStrings(
        "nvim is asking to read your clipboard via OSC 52.",
        Modal.clipboardAskBodyFor(read_req, "nvim", &buf),
    );
    try testing.expectEqualStrings(
        "A program in this terminal is asking to read your clipboard via OSC 52.",
        Modal.clipboardAskBodyFor(read_req, null, &buf),
    );

    const clear_req: Modal.PendingClipboard = .{ .write = .{ .targets = .{ .clipboard = true }, .len = 0 } };
    try testing.expectEqualStrings(
        "tmux is asking to clear your clipboard via OSC 52.",
        Modal.clipboardAskBodyFor(clear_req, "tmux", &buf),
    );

    const write_one: Modal.PendingClipboard = .{ .write = .{ .targets = .{ .clipboard = true }, .len = 1 } };
    try testing.expectEqualStrings(
        "A program in this terminal is asking to copy 1 byte to your clipboard via OSC 52.",
        Modal.clipboardAskBodyFor(write_one, null, &buf),
    );

    const req = Modal.clipboardAskDialogRequest(read_req, .warning, "nvim", &buf);
    try testing.expectEqualStrings("Allow clipboard read?", req.title);
    try testing.expectEqual(icons.alert_triangle, req.media);
    try testing.expectEqual(Modal.clipboard_deny, req.focus);
    try testing.expectEqual(@as(usize, 3), req.actions.len);
}

test "Modal.writeReadReply: exact bytes in 7-bit and 8-bit form, empty and not" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("\x1b]52;c;aGVsbG8=\x1b\\", Modal.writeReadReply(buf[0..Modal.readReplyLen(.s7c1t, 5)], .s7c1t, 'c', "hello"));
    try std.testing.expectEqualStrings("\x9d52;p;aGk=\x9c", Modal.writeReadReply(buf[0..Modal.readReplyLen(.s8c1t, 2)], .s8c1t, 'p', "hi"));
    try std.testing.expectEqualStrings("\x1b]52;c;\x1b\\", Modal.writeReadReply(buf[0..Modal.readReplyLen(.s7c1t, 0)], .s7c1t, 'c', ""));
}

test "Modal.quitDialogBodyFor: the running program, or the idle ask" {
    const testing = std.testing;
    var buf: [alert_dialog.body_capacity]u8 = undefined;
    try testing.expectEqualStrings("This will end the active shell session.", Modal.quitDialogBodyFor(false, null, &buf));
    try testing.expectEqualStrings("A program is still running. Closing this window will end it.", Modal.quitDialogBodyFor(true, null, &buf));
    try testing.expectEqualStrings(
        "nvim is still running. Closing this window will end it.",
        Modal.quitDialogBodyFor(true, "nvim", &buf),
    );
}

test "Modal.PendingAlert: copies title and description into fixed buffers" {
    const testing = std.testing;
    const alert: Modal.PendingAlert = .init(.warn, "Config warning (line 2, col 1)", "unknown key");
    const req = alert.request();
    try testing.expectEqual(kit_alert.Kind.warn, req.kind);
    try testing.expectEqualStrings("Config warning (line 2, col 1)", req.title);
    try testing.expectEqualStrings("unknown key", req.description);
}

test "Modal.dialogKeyEvent: quit shortcuts vs clipboard focus safety" {
    const testing = std.testing;
    var modal: Modal = try .init(testing.allocator, null);
    defer modal.deinit(testing.allocator);

    try testing.expectEqual(@as(?alert_dialog.Event, null), modal.dialogKeyEvent(.y, .{}));

    modal.phase = .quit_confirm;
    try testing.expectEqual(@as(?alert_dialog.Event, .{ .take = Modal.quit_close }), modal.dialogKeyEvent(.y, .{}));
    try testing.expectEqual(@as(?alert_dialog.Event, .{ .take = Modal.quit_close }), modal.dialogKeyEvent(.q, .{}));
    try testing.expectEqual(@as(?alert_dialog.Event, .dismiss), modal.dialogKeyEvent(.n, .{}));
    try testing.expectEqual(@as(?alert_dialog.Event, .dismiss), modal.dialogKeyEvent(.escape, .{}));

    // Bare letter keys must not trigger actions in clipboard prompts.
    modal.phase = .clipboard_ask;
    try testing.expectEqual(@as(?alert_dialog.Event, null), modal.dialogKeyEvent(.y, .{}));
    try testing.expectEqual(@as(?alert_dialog.Event, null), modal.dialogKeyEvent(.q, .{}));
    try testing.expectEqual(@as(?alert_dialog.Event, .dismiss), modal.dialogKeyEvent(.escape, .{}));
    try testing.expectEqual(@as(?alert_dialog.Event, .activate), modal.dialogKeyEvent(.enter, .{}));
}

test "Modal.resolveDialogOutcome: quit confirmation and clipboard allow/deny transitions" {
    const testing = std.testing;
    var modal: Modal = try .init(testing.allocator, null);
    defer modal.deinit(testing.allocator);

    // Quit dialog -> Cancel returns recheck_clipboard and clears phase.
    modal.phase = .quit_confirm;
    try testing.expectEqual(Modal.DialogResult.recheck_clipboard, modal.resolveDialogOutcome(.{ .chosen = Modal.quit_cancel }, false));
    try testing.expectEqual(Modal.Phase.none, modal.phase);
    try testing.expect(!modal.isQuitConfirmed());

    // Quit dialog -> Close confirms quit.
    modal.phase = .quit_confirm;
    try testing.expectEqual(Modal.DialogResult.confirm_quit, modal.resolveDialogOutcome(.{ .chosen = Modal.quit_close }, false));
    try testing.expect(modal.isQuitConfirmed());

    // Clipboard prompt -> Always Allow grants session permission and returns pending payload.
    modal.phase = .clipboard_ask;
    modal.pending_clipboard = .{ .read = .{ .targets = .{ .clipboard = true }, .control_format = .s7c1t } };
    const allow_res = modal.resolveDialogOutcome(.{ .chosen = Modal.clipboard_allow_always }, false);
    try testing.expect(allow_res == .allow_clipboard);
    try testing.expect(modal.clipboard_session.allow_read);
    try testing.expect(!modal.clipboard_session.allow_write);
    try testing.expectEqual(Modal.PendingClipboard.none, modal.pending_clipboard);
    try testing.expectEqual(Modal.Phase.none, modal.phase);

    // Clipboard prompt -> Dismiss denies pending payload.
    modal.phase = .clipboard_ask;
    modal.pending_clipboard = .{ .write = .{ .targets = .{ .clipboard = true }, .len = 4 } };
    const deny_res = modal.resolveDialogOutcome(.closed, false);
    try testing.expect(deny_res == .deny_clipboard);
    try testing.expectEqual(Modal.PendingClipboard.none, modal.pending_clipboard);
}

test "Modal.reconcilePendingClipboard: config reload resolves pending request and clears grants" {
    const testing = std.testing;
    var modal: Modal = try .init(testing.allocator, null);
    defer modal.deinit(testing.allocator);

    modal.clipboard_session = .{ .allow_write = true, .allow_read = true };
    modal.phase = .clipboard_ask;
    modal.pending_clipboard = .{ .read = .{ .targets = .{ .clipboard = true }, .control_format = .s7c1t } };

    // Switching read to deny dismisses the dialog, denies pending, and clears the read grant.
    const res = modal.reconcilePendingClipboard(.{ .osc52_write = .ask, .osc52_read = .deny });
    try testing.expect(res == .deny);
    try testing.expect(res.deny.dismiss_dialog);
    try testing.expectEqual(Modal.Phase.none, modal.phase);
    try testing.expectEqual(Modal.PendingClipboard.none, modal.pending_clipboard);
    try testing.expect(modal.clipboard_session.allow_write);
    try testing.expect(!modal.clipboard_session.allow_read);
}

test "Modal: banner deferral while unfocused and flush on focus" {
    const testing = std.testing;
    var modal: Modal = try .init(testing.allocator, null);
    defer modal.deinit(testing.allocator);

    // Unfocused: defers banner instead of showing immediately.
    try testing.expect(!modal.deferOrClearBanner(testing.allocator, false, true, .err, "Config error", "bad key"));
    try testing.expect(modal.pending_banner != null);

    // Still unfocused: takeDeferredBanner returns null.
    try testing.expectEqual(@as(?Modal.PendingAlert, null), modal.takeDeferredBanner(testing.allocator, false, true));

    // Focus gained: surfaces once and clears.
    const banner = modal.takeDeferredBanner(testing.allocator, true, true).?;
    try testing.expectEqualStrings("Config error", banner.request().title);
    try testing.expectEqual(@as(?Modal.PendingAlert, null), modal.takeDeferredBanner(testing.allocator, true, true));
    try testing.expect(modal.pending_banner == null);

    // Disabling banners clears and frees any deferred banner.
    try testing.expect(!modal.deferOrClearBanner(testing.allocator, false, true, .warn, "Config warning", "deprecated"));
    try testing.expect(modal.pending_banner != null);
    try testing.expect(!modal.deferOrClearBanner(testing.allocator, false, false, .warn, "Config warning", "deprecated"));
    try testing.expect(modal.pending_banner == null);
}

test "Modal: clipboard staging buffer is allocated lazily on first use" {
    const testing = std.testing;

    // Without an initial banner, init performs zero allocations.
    var modal: Modal = try .init(testing.failing_allocator, null);
    try testing.expect(modal.clipboard_buf == null);
    modal.deinit(testing.failing_allocator);

    // First ensureClipboardBuf allocates once; subsequent calls reuse the same buffer.
    var lazy: Modal = try .init(testing.allocator, null);
    defer lazy.deinit(testing.allocator);
    try testing.expect(lazy.clipboard_buf == null);

    const first = try lazy.ensureClipboardBuf(testing.allocator);
    const second = try lazy.ensureClipboardBuf(testing.allocator);
    try testing.expectEqual(first, second);
}
