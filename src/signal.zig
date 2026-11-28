//! Process-wide SIGHUP latch owned by no subsystem. The handler only sets an
//! atomic so it stays async-signal-safe; the main thread consumes the latch
//! and decides what the signal means.

const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;

var hup_pending = std.atomic.Value(bool).init(false);

fn onHup(_: posix.SIG) callconv(.c) void {
    hup_pending.store(true, .release); // the only async-signal-safe operation here
}

/// Idempotent; call once when the application starts.
pub fn install() void {
    if (builtin.os.tag == .windows) return;
    posix.sigaction(.HUP, &.{
        .handler = .{ .handler = onHup },
        .mask = posix.sigemptyset(),
        .flags = 0,
    }, null);
}

/// True at most once per signal, consumed on the main thread.
pub fn takeHup() bool {
    if (builtin.os.tag == .windows) return false;
    return hup_pending.swap(false, .acq_rel);
}
