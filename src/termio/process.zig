//! POSIX shell and detached child process spawning and background reaping.
//! Depends only on `std`, `builtin`, and `pty.zig`; never imports `config/` or GUI modules.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const posix = std.posix;
const system = posix.system;

const Pty = @import("pty.zig").Pty;
const SpawnFailure = @import("pty.zig").SpawnFailure;
const SpawnOption = @import("pty.zig").SpawnOption;

const log = std.log.scoped(.termio_process);
const is_posix = builtin.os.tag != .windows;

/// Parameters for launching a shell inside a PTY, decoupled from `config/`.
pub const ShellSpec = struct {
    program: ?[:0]const u8 = null,
    arguments: []const [:0]const u8 = &.{},
    working_directory: ?[:0]const u8 = null,

    /// Returns true when no custom program, arguments, or working directory are configured.
    pub fn isDefault(self: ShellSpec) bool {
        return self.program == null and self.arguments.len == 0 and self.working_directory == null;
    }
};

/// Starts `shell` in a new pty and waits until its program replaced the
/// child, so a failed `chdir` or `execve` is `error.SpawnFailed` here, with
/// the failed step in `failure`. The argv array is freed on return: the
/// child got its own copy at fork.
pub fn spawnShell(
    gpa: Allocator,
    io: std.Io,
    shell: ShellSpec,
    login_shell: [:0]const u8,
    envp: [*:null]const ?[*:0]const u8,
    failure: *?SpawnFailure,
) !Pty {
    const argv = try gpa.allocSentinel(?[*:0]const u8, 1 + shell.arguments.len, null);
    defer gpa.free(argv);
    argv[0] = shell.program orelse login_shell;
    for (shell.arguments, argv[1..]) |argument, *slot| slot.* = argument;

    const termio: SpawnOption = .default;
    var pty = try Pty.spawn(.{
        .argv = argv.ptr,
        .capture_stdout = termio.capture_stdout,
        .cols = termio.cols,
        .cwd = if (shell.working_directory) |dir| dir.ptr else null,
        .envp = envp,
        .o_flags = termio.o_flags,
        .rows = termio.rows,
    });
    errdefer pty.close(io);
    pty.waitForSpawn() catch |err| {
        failure.* = pty.failure;
        return err;
    };
    return pty;
}

/// The shell to start when `[shell] program` isn't set: `$SHELL`, else the
/// user's login shell from the passwd database, else `/bin/sh`. A relative or
/// empty path doesn't count.
pub fn defaultShell(env_shell: ?[]const u8, passwd_shell: ?[]const u8) []const u8 {
    for ([_]?[]const u8{ env_shell, passwd_shell }) |candidate| {
        const path = candidate orelse continue;
        if (std.fs.path.isAbsolute(path)) return path;
    }
    return "/bin/sh";
}

/// The current user's login shell, or null. Points into libc's static
/// passwd entry: valid until the next `getpw*` call, so copy it before then.
pub fn passwdShell() ?[]const u8 {
    if (!is_posix) return null;
    const entry = std.c.getpwuid(std.c.getuid()) orelse return null;
    return std.mem.span(entry.shell orelse return null);
}

/// Spawns a detached child process in its own process group with stdio ignored.
pub fn spawnDetached(io: std.Io, argv: []const []const u8, cwd: std.process.Child.Cwd) std.process.SpawnError!std.process.Child {
    return std.process.spawn(io, .{
        .argv = argv,
        .cwd = cwd,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        // Its own process group, so a hangup or Ctrl+C aimed at this
        // sagara's group does not reach the child.
        .pgid = 0,
    });
}

/// Reaps a detached child on a background thread, logging on thread-spawn failure.
pub fn reapDetached(child: std.process.Child, label: []const u8) void {
    const child_pid = child.id orelse return;
    reapInBackground(child_pid) catch |err| {
        log.warn("{s}: no reaper thread ({}); pid {d} stays a zombie until sagara exits", .{ label, err, child_pid });
    };
}

/// Waits for child `pid` on a detached thread, so it leaves no zombie.
/// If this process exits first, init adopts and reaps the child instead.
///
/// The thread keeps the default stack size. glibc puts static TLS on
/// each thread's stack, and sagara's TLS (about 256 KiB, mostly std's
/// signal stack) does not fit a small stack: pthread_create then fails
/// with EINVAL, which std.Thread.spawn treats as unreachable and panics.
pub fn reapInBackground(pid: posix.pid_t) std.Thread.SpawnError!void {
    const reaper = try std.Thread.spawn(.{}, reapChild, .{pid});
    reaper.detach();
}

fn reapChild(pid: posix.pid_t) void {
    var status: c_int = undefined;
    while (true) {
        const rc = system.waitpid(pid, &status, 0);
        if (rc == pid or posix.errno(rc) != .INTR) return;
    }
}
