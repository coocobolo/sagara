//! Modal dialog lifecycle (quit confirmation and OSC 52 clipboard prompts),
//! OSC 52 policy and reply framing, and deferred startup/config banners.
//! Pure state machine: owns no GL state, platform window handles, or I/O.

const std = @import("std");

const Config = @import("config/Config.zig");
const diagnostics = @import("config/diagnostics.zig");
const Loaded = @import("config/Loaded.zig");
const overlay_config = @import("config/overlay.zig");
const ClipboardRequest = @import("driver/root.zig").ClipboardRequest;
const key = @import("input/key.zig");
const kit_alert = @import("kit/alert.zig");
const alert_dialog = @import("kit/alert_dialog.zig");
const icons = @import("kit/icons.zig");
const term = @import("term/term.zig");

const Key = key.Key;
const Modifiers = key.Modifiers;

const Modal = @This();

/// Maximum OSC 52 payload size supported by the terminal.
pub const max_clipboard_bytes: usize = std.meta.fieldInfo(term.Option, .max_clipboard_bytes).defaultValue().?;

/// Main-thread copy of an OSC 52 write, with room for the trailing NUL byte.
/// Owned; lazily allocated on first OSC 52 use via `ensureClipboardBuf` and
/// freed in `deinit`.
clipboard_buf: ?*[max_clipboard_bytes + 1]u8 = null,
/// Config or startup banner deferred while the window was unfocused.
/// Lazily heap-allocated only on the cold unfocused-banner path; freed on
/// consume, clear, or `deinit`.
pending_banner: ?*PendingAlert = null,
/// OSC 52 request awaiting user confirmation under `ask`.
pending_clipboard: PendingClipboard = .none,
/// Active modal dialog / quit lifecycle phase.
phase: Phase = .none,
/// Per-window OSC 52 permissions granted via "Always Allow".
clipboard_session: ClipboardSession = .empty,
/// Suppresses the trailing text callback after a key was consumed by UI/encoding.
skip_next_char: bool = false,

comptime {
    std.debug.assert(@sizeOf(Phase) == 1);
    std.debug.assert(@sizeOf(ClipboardSession) == 1);
    std.debug.assert(@sizeOf(Modal) == 32);
}

/// Active modal dialog / quit lifecycle phase.
pub const Phase = enum(u8) {
    none,
    quit_confirm,
    quit_confirmed,
    clipboard_ask,
};

/// Per-window OSC 52 permissions granted via "Always Allow".
pub const ClipboardSession = packed struct(u8) {
    allow_write: bool = false,
    allow_read: bool = false,
    _pad: u6 = 0,

    /// Default session with no temporary permissions granted.
    pub const empty: ClipboardSession = .{};

    /// Grants session-wide permission matching the direction of `pending`.
    pub fn grant(self: *ClipboardSession, pending: PendingClipboard) void {
        switch (pending) {
            .none => {},
            .write => self.allow_write = true,
            .read => self.allow_read = true,
        }
    }

    /// Clears any session grants whose configured policy is no longer `.ask`.
    pub fn syncWithPolicy(self: *ClipboardSession, policy: Config.Clipboard) void {
        if (policy.osc52_write != .ask) self.allow_write = false;
        if (policy.osc52_read != .ask) self.allow_read = false;
    }
};

/// An OSC 52 request awaiting user confirmation under `ask`.
/// For `.write`, the decoded payload sits in `Modal.clipboard_buf[0..len]`
/// until resolved, so the caller leaves the next terminal request untouched
/// until this one completes.
pub const PendingClipboard = union(enum) {
    none,
    write: struct {
        targets: term.Clipboard.Targets,
        len: u32,
    },
    read: struct {
        targets: term.Clipboard.Targets,
        control_format: term.ControlFormat,
    },
};

/// Resolved action for an incoming OSC 52 request (ADR 0006).
pub const ClipboardAction = union(enum) {
    ignore,
    /// Set these selections to the write's data.
    set: term.Clipboard.Targets,
    /// Prompt before setting these selections.
    ask_write: term.Clipboard.Targets,
    /// Reply with the content of the first of these selections that has
    /// text: CLIPBOARD, then PRIMARY.
    reply_selection: term.Clipboard.Targets,
    /// Prompt before reading these selections.
    ask_read: term.Clipboard.Targets,
    /// Reply with no data, so a waiting program (Neovim waits up to 10 s)
    /// doesn't hang on a refused read.
    reply_empty,
};

/// Deferred alert banner copied into fixed buffers so it outlives its source.
pub const PendingAlert = struct {
    kind: kit_alert.Kind,
    title_buf: [kit_alert.title_capacity]u8 = undefined,
    title_len: u8 = 0,
    description_buf: [kit_alert.description_capacity]u8 = undefined,
    description_len: u16 = 0,

    /// Copies `title` and `description` into fixed internal storage, truncating if needed.
    pub fn init(kind: kit_alert.Kind, title: []const u8, description: []const u8) PendingAlert {
        var out: PendingAlert = .{ .kind = kind };
        const tlen = @min(title.len, out.title_buf.len);
        @memcpy(out.title_buf[0..tlen], title[0..tlen]);
        out.title_len = @intCast(tlen);
        const mlen = @min(description.len, out.description_buf.len);
        @memcpy(out.description_buf[0..mlen], description[0..mlen]);
        out.description_len = @intCast(mlen);
        return out;
    }

    /// Returns an alert request borrowing from `self`.
    pub fn request(self: *const PendingAlert) kit_alert.Request {
        return .{
            .kind = self.kind,
            .title = self.title_buf[0..self.title_len],
            .description = self.description_buf[0..self.description_len],
        };
    }
};

/// Side effect returned by `resolveDialogOutcome` for `App` to execute.
pub const DialogResult = union(enum) {
    none,
    confirm_quit,
    recheck_clipboard,
    allow_clipboard: PendingClipboard,
    deny_clipboard: PendingClipboard,
};

/// Side effect returned by `reconcilePendingClipboard` after a config reload.
pub const ReconcileResult = union(enum) {
    none,
    allow: struct {
        dismiss_dialog: bool,
        pending: PendingClipboard,
    },
    deny: struct {
        dismiss_dialog: bool,
        pending: PendingClipboard,
    },
};

/// The quit prompt's buttons in the kit dialog, and their indexes.
pub const quit_actions = [_]alert_dialog.Action{
    .{ .label = "Cancel", .role = .dismiss, .key_cap = "Esc" },
    .{ .label = "Close window", .variant = .destructive },
};
/// Button index for "Cancel" in `quit_actions`.
pub const quit_cancel: u8 = 0;
/// Button index for "Close window" in `quit_actions`.
pub const quit_close: u8 = 1;

/// The OSC 52 clipboard prompt's buttons in the kit dialog, and their indexes.
pub const clipboard_actions = [_]alert_dialog.Action{
    .{ .label = "Allow Once" },
    .{ .label = "Always Allow", .variant = .primary },
    .{ .label = "Deny", .role = .dismiss, .variant = .destructive },
};
/// Button index for "Allow Once" in `clipboard_actions`.
pub const clipboard_allow_once: u8 = 0;
/// Button index for "Always Allow" in `clipboard_actions`.
pub const clipboard_allow_always: u8 = 1;
/// Button index for "Deny" in `clipboard_actions`.
pub const clipboard_deny: u8 = 2;

const base64_encoder = std.base64.standard.Encoder;

/// Stores any initial deferred banner. The OSC 52 staging buffer is allocated
/// lazily on first clipboard use via `ensureClipboardBuf`.
pub fn init(gpa: std.mem.Allocator, initial_banner: ?PendingAlert) std.mem.Allocator.Error!Modal {
    var pending_banner: ?*PendingAlert = null;
    if (initial_banner) |banner| {
        const ptr = try gpa.create(PendingAlert);
        ptr.* = banner;
        pending_banner = ptr;
    }
    return .{
        .pending_banner = pending_banner,
    };
}

/// Frees the OSC 52 clipboard staging buffer (if allocated) and any deferred banner.
pub fn deinit(self: *Modal, gpa: std.mem.Allocator) void {
    self.clearBanner(gpa);
    if (self.clipboard_buf) |buf| {
        gpa.destroy(buf);
        self.clipboard_buf = null;
    }
}

/// Frees and clears any deferred banner.
pub fn clearBanner(self: *Modal, gpa: std.mem.Allocator) void {
    if (self.pending_banner) |ptr| {
        gpa.destroy(ptr);
        self.pending_banner = null;
    }
}

/// Returns the OSC 52 staging buffer (including the trailing NUL slot),
/// allocating it on first use. Owned by `self` and freed in `deinit`.
pub fn ensureClipboardBuf(self: *Modal, gpa: std.mem.Allocator) std.mem.Allocator.Error!*[max_clipboard_bytes + 1]u8 {
    if (self.clipboard_buf) |buf| return buf;
    const buf = try gpa.create([max_clipboard_bytes + 1]u8);
    self.clipboard_buf = buf;
    return buf;
}

/// Returns true once the user or close policy has confirmed window closure.
pub fn isQuitConfirmed(self: *const Modal) bool {
    return self.phase == .quit_confirmed;
}

/// Transitions to the confirmed-quit phase.
pub fn confirmQuit(self: *Modal) void {
    self.phase = .quit_confirmed;
}

/// Atomically takes and clears any pending OSC 52 clipboard request.
pub fn takePendingClipboard(self: *Modal) PendingClipboard {
    const pending = self.pending_clipboard;
    self.pending_clipboard = .none;
    return pending;
}

/// Returns whether a pending clipboard prompt is eligible to open right now.
pub fn canOpenClipboardDialog(self: *const Modal, focused: bool, locked: bool) bool {
    return self.pending_clipboard != .none and self.phase == .none and !locked and focused;
}

/// Maps a config icon enum to the kit dialog's media kind.
pub fn dialogMedia(icon: overlay_config.AlertDialog.Icon) alert_dialog.Media {
    return switch (icon) {
        .warning => .warning,
        .info => .info,
        .@"error" => .err,
        .none => .none,
    };
}

/// Builds the quit confirmation dialog request.
pub fn quitDialogRequest(
    icon: overlay_config.AlertDialog.Icon,
    default_focus: overlay_config.AlertDialog.DefaultFocus,
    running: bool,
    program: ?[]const u8,
    body_buf: []u8,
) alert_dialog.Request {
    return .{
        .media = dialogMedia(icon).codepoint(icons.none),
        .title = "Close this window?",
        .body = quitDialogBodyFor(running, program, body_buf),
        .actions = &quit_actions,
        .focus = switch (default_focus) {
            .confirm => quit_close,
            .cancel => quit_cancel,
        },
        // Leave null so live-reloaded `modal.backdrop_opacity` updates open dialogs.
        .scrim_alpha = null,
    };
}

/// The body of the quit dialog. `running` is whether a program other than
/// the shell is in the foreground, and `program` its name, when that could
/// be read. The result is a literal or lies in `buf`.
pub fn quitDialogBodyFor(running: bool, program: ?[]const u8, buf: []u8) []const u8 {
    if (!running) return "This will end the active shell session.";
    const name = program orelse return "A program is still running. Closing this window will end it.";
    return std.fmt.bufPrint(buf, "{s} is still running. Closing this window will end it.", .{name}) catch
        "A program is still running. Closing this window will end it.";
}

/// Combines configured OSC 52 policy with per-window "Always Allow" grants.
pub fn effectiveClipboardPolicy(policy: Config.Clipboard, session: ClipboardSession) Config.Clipboard {
    return .{
        .osc52_write = if (policy.osc52_write == .ask and session.allow_write) .allow else policy.osc52_write,
        .osc52_read = if (policy.osc52_read == .ask and session.allow_read) .allow else policy.osc52_read,
    };
}

/// Determines the action for an incoming OSC 52 request under `policy`.
pub fn clipboardAction(policy: Config.Clipboard, request: ClipboardRequest) ClipboardAction {
    return switch (request) {
        .write => |w| switch (policy.osc52_write) {
            .allow => .{ .set = w.targets },
            .ask => .{ .ask_write = w.targets },
            .deny => .ignore,
        },
        .read => |r| switch (policy.osc52_read) {
            .allow => .{ .reply_selection = r.targets },
            .ask => .{ .ask_read = r.targets },
            .deny => .reply_empty,
        },
    };
}

/// Builds the descriptive body string for an OSC 52 confirmation dialog.
pub fn clipboardAskBodyFor(pending: PendingClipboard, program: ?[]const u8, buf: []u8) []const u8 {
    switch (pending) {
        .none => return "",
        .read => {
            if (program) |name| {
                return std.fmt.bufPrint(buf, "{s} is asking to read your clipboard via OSC 52.", .{name}) catch
                    "A program is asking to read your clipboard via OSC 52.";
            }
            return "A program in this terminal is asking to read your clipboard via OSC 52.";
        },
        .write => |w| {
            if (w.len == 0) {
                if (program) |name| {
                    return std.fmt.bufPrint(buf, "{s} is asking to clear your clipboard via OSC 52.", .{name}) catch
                        "A program is asking to clear your clipboard via OSC 52.";
                }
                return "A program in this terminal is asking to clear your clipboard via OSC 52.";
            }
            const unit = if (w.len == 1) "byte" else "bytes";
            if (program) |name| {
                return std.fmt.bufPrint(buf, "{s} is asking to copy {d} {s} to your clipboard via OSC 52.", .{ name, w.len, unit }) catch
                    "A program is asking to write to your clipboard via OSC 52.";
            }
            return std.fmt.bufPrint(buf, "A program in this terminal is asking to copy {d} {s} to your clipboard via OSC 52.", .{ w.len, unit }) catch
                "A program in this terminal is asking to write to your clipboard via OSC 52.";
        },
    }
}

/// Builds the kit dialog request for a pending OSC 52 clipboard prompt.
pub fn clipboardAskDialogRequest(
    pending: PendingClipboard,
    icon: overlay_config.AlertDialog.Icon,
    program: ?[]const u8,
    body_buf: []u8,
) alert_dialog.Request {
    const title = switch (pending) {
        .read => "Allow clipboard read?",
        .write, .none => "Allow clipboard write?",
    };
    const fallback_icon: u21 = switch (pending) {
        .read => icons.alert_triangle,
        .write, .none => icons.info,
    };
    return .{
        .media = dialogMedia(icon).codepoint(fallback_icon),
        .title = title,
        .body = clipboardAskBodyFor(pending, program, body_buf),
        .actions = &clipboard_actions,
        // Always focus Deny so stray terminal input cannot accidentally
        // grant clipboard access if an OSC 52 arrives while typing.
        .focus = clipboard_deny,
        .scrim_alpha = null,
    };
}

/// Maps a physical key press to an `alert_dialog.Event` for the active modal phase.
pub fn dialogKeyEvent(self: *const Modal, k: Key, mods: Modifiers) ?alert_dialog.Event {
    return switch (self.phase) {
        .none, .quit_confirmed => null,
        .quit_confirm => switch (k) {
            .tab => .{ .focus = if (mods.shift) .previous else .next },
            .left, .up => .{ .focus = .previous },
            .right, .down => .{ .focus = .next },
            .enter, .kp_enter, .space => .activate,
            // Y, Q, N and Backspace are the quit prompt's own shortcuts.
            .y, .q => .{ .take = quit_close },
            .escape, .n, .backspace => .dismiss,
            else => null,
        },
        // Do not bind bare letter keys to allow in clipboard prompts: an async
        // OSC 52 can open while the user is typing.
        .clipboard_ask => switch (k) {
            .tab => .{ .focus = if (mods.shift) .previous else .next },
            .left, .up => .{ .focus = .previous },
            .right, .down => .{ .focus = .next },
            .enter, .kp_enter, .space => .activate,
            .escape => .dismiss,
            else => null,
        },
    };
}

/// Applies a dialog outcome to the modal phase and returns the action for `App`.
pub fn resolveDialogOutcome(self: *Modal, outcome: alert_dialog.Outcome, dialog_still_active: bool) DialogResult {
    switch (outcome) {
        .quiet => return .none,
        .redraw => if (dialog_still_active) return .none,
        .closed, .chosen => {},
    }

    const prev_phase = self.phase;
    self.phase = .none;

    return switch (prev_phase) {
        .none, .quit_confirmed => .none,
        .quit_confirm => switch (outcome) {
            .chosen => |action| if (action == quit_close) blk: {
                self.phase = .quit_confirmed;
                break :blk .confirm_quit;
            } else .recheck_clipboard,
            .redraw, .closed => .recheck_clipboard,
            .quiet => unreachable,
        },
        .clipboard_ask => switch (outcome) {
            .chosen => |action| {
                const pending = self.takePendingClipboard();
                if (action == clipboard_allow_always) {
                    self.clipboard_session.grant(pending);
                }
                if (action == clipboard_allow_once or action == clipboard_allow_always) {
                    return .{ .allow_clipboard = pending };
                }
                return .{ .deny_clipboard = pending };
            },
            .redraw, .closed => .{ .deny_clipboard = self.takePendingClipboard() },
            .quiet => unreachable,
        },
    };
}

/// Reconciles session grants and any pending OSC 52 request against a reloaded policy.
pub fn reconcilePendingClipboard(self: *Modal, policy: Config.Clipboard) ReconcileResult {
    self.clipboard_session.syncWithPolicy(policy);
    if (self.pending_clipboard == .none) return .none;
    const eff = effectiveClipboardPolicy(policy, self.clipboard_session);
    const direction_policy = switch (self.pending_clipboard) {
        .none => return .none,
        .write => eff.osc52_write,
        .read => eff.osc52_read,
    };
    switch (direction_policy) {
        .ask => return .none,
        .allow => {
            const dismiss = self.phase == .clipboard_ask;
            if (dismiss) self.phase = .none;
            return .{ .allow = .{
                .dismiss_dialog = dismiss,
                .pending = self.takePendingClipboard(),
            } };
        },
        .deny => {
            const dismiss = self.phase == .clipboard_ask;
            if (dismiss) self.phase = .none;
            return .{ .deny = .{
                .dismiss_dialog = dismiss,
                .pending = self.takePendingClipboard(),
            } };
        },
    }
}

/// Returns the alert banner for the first error of `loaded`, else its first warning.
pub fn configBanner(loaded: *const Loaded) ?PendingAlert {
    if (loaded.firstError()) |problem| switch (problem) {
        .unreadable => |u| {
            var buf: [128]u8 = undefined;
            const name = std.fs.path.basename(u.layer.source.label);
            const message = std.fmt.bufPrint(&buf, "cannot read {s}: {s}", .{ name, @errorName(u.err) }) catch "cannot read a config file";
            return .init(.err, "Config error", message);
        },
        .syntax => |e| return diagnosticBanner(&e.layer.state.loaded, .{ .syntax = e.err }),
    };
    if (loaded.firstWarning()) |w| return diagnosticBanner(&w.layer.state.loaded, .{ .sema = w.err });
    return null;
}

fn diagnosticBanner(file: *const diagnostics.File, d: diagnostics.Diagnostic) PendingAlert {
    const kind: kit_alert.Kind, const prefix: []const u8 = switch (d.severity()) {
        .err => .{ .err, "Config error" },
        .warn => .{ .warn, "Config warning" },
    };
    const loc = file.tree.tokenLocation(d.token());
    var title_buf: [64]u8 = undefined;
    const title = std.fmt.bufPrint(&title_buf, "{s} (line {d}, col {d})", .{ prefix, loc.line + 1, loc.column + 1 }) catch prefix;
    var message_buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&message_buf);
    diagnostics.renderMessage(file, d, &w) catch {};
    return .init(kind, title, w.buffered());
}

/// Decides whether to show a banner immediately (`true`) or defer/suppress it (`false`).
/// On allocation failure while deferring, drops the banner rather than crashing.
pub fn deferOrClearBanner(
    self: *Modal,
    gpa: std.mem.Allocator,
    focused: bool,
    banner_enabled: bool,
    kind: kit_alert.Kind,
    title: []const u8,
    description: []const u8,
) bool {
    if (!banner_enabled) {
        self.clearBanner(gpa);
        return false;
    }
    if (!focused) {
        const ptr = self.pending_banner orelse (gpa.create(PendingAlert) catch return false);
        ptr.* = .init(kind, title, description);
        self.pending_banner = ptr;
        return false;
    }
    self.clearBanner(gpa);
    return true;
}

/// Takes and frees any deferred banner when the window is focused and banners are enabled.
pub fn takeDeferredBanner(self: *Modal, gpa: std.mem.Allocator, focused: bool, banner_enabled: bool) ?PendingAlert {
    if (!focused or !banner_enabled) return null;
    const ptr = self.pending_banner orelse return null;
    const banner = ptr.*;
    gpa.destroy(ptr);
    self.pending_banner = null;
    return banner;
}

/// Length of an OSC 52 read reply carrying `text_len` bytes.
pub fn readReplyLen(format: term.ControlFormat, text_len: usize) usize {
    return term.seqIntroducer(.osc, format).len + "52;c;".len +
        base64_encoder.calcSize(text_len) + term.seqIntroducer(.st, format).len;
}

/// Writes `OSC 52 ; selection ; base64(text) ST` into `dest`, which holds
/// exactly `readReplyLen(format, text.len)` bytes. Empty text is the empty
/// reply.
pub fn writeReadReply(dest: []u8, format: term.ControlFormat, selection: u8, text: []const u8) []const u8 {
    std.debug.assert(dest.len == readReplyLen(format, text.len));
    var w: std.Io.Writer = .fixed(dest);
    w.print("{s}52;{c};", .{ term.seqIntroducer(.osc, format), selection }) catch unreachable; // sized above
    const encoded = base64_encoder.encode(dest[w.end..][0..base64_encoder.calcSize(text.len)], text);
    w.end += encoded.len;
    w.writeAll(term.seqIntroducer(.st, format)) catch unreachable; // sized by readReplyLen
    return w.buffered();
}
