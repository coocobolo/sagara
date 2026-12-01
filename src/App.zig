pub const std_options: std.Options = .{ .log_level = .debug };

const std = @import("std");
const builtin = @import("builtin");

const posix = std.posix;
const system = posix.system;
const native_os = builtin.os.tag;

const log = std.log.scoped(.app);

const sagara = @import("root.zig");
const chrome = @import("chrome.zig");
const signal = @import("signal.zig");
const titlebar = @import("kit/titlebar.zig");

pub const KitOverlay = @import("KitOverlay.zig");
pub const Modal = @import("Modal.zig");
pub const Pacing = @import("Pacing.zig");
pub const Pointer = @import("Pointer.zig");

const kit = sagara.kit;
const unicode = sagara.unicode;
const render = sagara.renderer;
const Choice = sagara.platform.Choice;
const Window = sagara.platform.Window;

const Platform = @import("platform/Platform.zig");

const Atlas = render.Atlas;
const Background = render.Background;
const Cursor = render.Cursor;
const Scrollbar = render.Scrollbar;
const SelectionState = render.Selection.State;
const Renderer = render.Renderer;
const FrameBuilder = render.frame.Builder;
const AsciiOverlay = render.AsciiOverlay;
const alphaByte = render.frame.alphaByte;
const view_options = render.view_options;

const PlatformEvent = @import("platform/Event.zig").Event;
const PlatformKeyEvent = @import("platform/Event.zig").KeyEvent;
const PlatformMouseButton = @import("platform/Event.zig").MouseButton;
const PlatformMouseButtonEvent = @import("platform/Event.zig").MouseButtonEvent;

const Framebuffer = @import("dimension.zig").Framebuffer;
const UrlTable = @import("term/UrlTable.zig");

const Freetype = sagara.FreeType;
const Rasterizer = sagara.FreeType.Rasterizer;

const input = sagara.input;
const Binding = input.Binding;

const Pty = sagara.termio.Pty;
const process = @import("termio/process.zig");
const latency_trace = sagara.driver.latency_trace;

const Theme = sagara.terminal.Theme;
const Color = sagara.terminal.cell.Color;
const Terminal = sagara.terminal.Terminal;
const TermName = sagara.terminal.term.TermName;
const TerminalOption = sagara.terminal.Option;
const Screen = sagara.terminal.screen.Screen;
const Response = sagara.terminal.Response;

const wellbeing = sagara.builtin.wellbeing;
const FileWatch = @import("tool/FileWatch.zig");

/// Largest selection copied to the clipboard, in bytes.
const max_copy_size: usize = std.math.maxInt(u16) - 1;

const Config = sagara.config.Config;
const Loaded = sagara.config.Loaded;
const diagnostics = sagara.config.diagnostics;

/// How long a synchronized update (DEC mode 2026) may hold frames back.
const sync_output_timeout_ms = 150;

/// Grid limits and identity the screen, frame and renderer types are
/// built with, at compile time; no key sets them. 200 rows plus 3896 lines
/// of scrollback fill a 4096 row ring, so it wastes nothing (see
/// `TerminalOption.optimized`).
pub const terminal_option: TerminalOption = .{
    .max_rows = 200,
    .max_cols = 220,
    .tab_width = 8,
    .max_scrollback = 3896,
    .name = "sagara",
    .version = "0.1.0",
};

pub const FrameBuilderType = FrameBuilder(terminal_option);
pub const FrameType = sagara.terminal.Frame(terminal_option);
comptime {
    if (@sizeOf(FrameType) != 36520)
        @compileError("production Frame layout changed; update the frame size budget and snapshot tests");
    if (@alignOf(FrameType) != 8)
        @compileError("production Frame alignment changed");
}
pub const RendererType = Renderer(terminal_option);
pub const ScreenType = Screen(terminal_option);
pub const TerminalType = Terminal(terminal_option);

pub const Driver = sagara.driver.Driver(terminal_option);
pub const SingleDriverType = sagara.driver.SingleDriver(terminal_option);
pub const ThreadedDriverType = sagara.driver.ThreadedDriver(terminal_option);
pub const Events = sagara.driver.Events;
pub const SharedModes = sagara.driver.SharedModes;
pub const InputEvent = sagara.driver.InputEvent;
pub const resolveAnchor = sagara.driver.resolveAnchor;

/// Cold startup, environment, and config-reload metadata kept off `App`'s
/// hot per-frame layout. Heap-allocated in `init` and destroyed in `deinit`.
const Cold = struct {
    /// XDG / platform application directories. Owned, released in `deinit`.
    dirs: sagara.dirs.Application,
    /// Watches the user config file for live reload.
    config_watcher: ?sagara.config.Watcher = null,
    /// Arena holding strings and merged keymaps allocated during config load;
    /// swapped wholesale on reload and freed in `deinit`.
    config_arena: std.heap.ArenaAllocator,
    /// The user config file: the `--config` path, else `<config dir>/config`.
    /// Owned, freed in `deinit`.
    config_path: []const u8,
    /// `$HOME`, for `~/` paths in config files. Owned, freed in `deinit`.
    home_dir: []const u8,
    /// How sagara was started, for when `/proc/self/exe` cannot be read.
    argv0: []const u8,
    /// Built-in defaults every config is built from. Static, owned by the
    /// caller of `init`.
    base_config: *const Config,
};

const App = @This();

allocator: std.mem.Allocator,
atlas: Atlas,

/// The active config: `cold.base_config` with the system and user config
/// files applied. Everything applying the files allocates (the font path,
/// the merged keymap) lives in `cold.config_arena`.
config: Config,
/// Cold startup, environment, and reload metadata; owned and freed in `deinit`.
cold: *Cold,
background_color: [4]f32,

rasterizer: Rasterizer,
frame_builder: FrameBuilderType,

io: std.Io,
renderer: RendererType,
driver: Driver,

/// Input latency trace (`-Dtrace-latency`), created in `init` and written
/// to `latency_path` in `deinit` once the driver has stopped.
latency: latency_trace.Handle = latency_trace.none,
/// Where the trace goes: `$SAGARA_LATENCY_TRACE`, or `latency-<pid>.csv` in
/// the state directory. Owned, freed in `deinit`.
latency_path: if (latency_trace.enabled) []u8 else void =
    if (latency_trace.enabled) &.{} else {},

word_classifier: unicode.Classifier,

// Wellbeing & Focus state
/// Heap-allocated so the 6.6 KB wellbeing state (5.8 KB of cold disk
/// snapshots) stays off `App`; owned and destroyed in `deinit`.
wellbeing_state: *wellbeing.Wellbeing,
/// Owned, destroyed in `deinit` and restarted on a config reload; see
/// `startWellbeingWatch`.
wellbeing_watch: ?*FileWatch = null,
local_clock: wellbeing.localtime.Clock = .{},
/// Serial of the toast currently representing a non-locking wellbeing alert,
/// so dismissing either side keeps the other in sync.
wellbeing_toast_serial: ?u32 = null,
/// Null only if the bundled UI fonts could not be loaded on startup.
kit_overlay: ?*KitOverlay = null,
/// Lazily created instanced renderer for the fullscreen wellbeing ASCII overlay.
ascii_overlay: ?*AsciiOverlay = null,
/// Pre-parsed UTF-8 frame animation loaded from `[wellbeing.ascii] file`, when set.
ascii_frames: ?kit.AsciiCanvas.Frames = null,
/// Monotonic animation clock and redraw pacer for the fullscreen ASCII overlay.
ascii_state: wellbeing.Overlay = .{},

window: Window,
/// Owns the native platform process for this application's lifetime.
platform: Platform,

// Pointer, hover, scroll, and selection state
pointer: Pointer = .{},
selection: sagara.Selection = .empty,

// Font state
/// Current font size, in logical pixels (pixels at 100% scale).
font_size: u32,
/// Queued logical font size to apply on the next loop turn; `0` means none.
font_size_pending: u32 = 0,
/// The window's display scale (1.0 at 100%). Every size in logical pixels
/// is multiplied by it on the way to the screen: today the font, later UI
/// geometry too.
content_scale: f32,
/// Scale reported by the content-scale callback, applied by
/// `applyContentScale` from the framebuffer-size callback that follows it,
/// or from the event loop when no size change follows; `0` means none.
content_scale_pending: f32 = 0,

// Modal dialog, OSC 52 clipboard, and banner state
modal: Modal,

// Frame pacing, blink timers, focus and size tracking
pacing: Pacing,
window_focused: bool = true,
decoration_mode: chrome.Decoration.Mode = .server,
window_state: chrome.State = .empty,
wm_capabilities: chrome.Capabilities = .default,
chrome_insets: chrome.Insets = .zero,
titlebar_double_click: titlebar.DoubleClick = .empty,
titlebar_pressed: ?titlebar.ButtonKind = null,
/// The last wellbeing sync error, so a failure that repeats every second is
/// reported once and its end is reported too; null while syncs succeed.
wellbeing_sync_error: ?wellbeing.Wellbeing.SyncError = null,
frame_buffer_size: Framebuffer,
/// Top-left pixel origin of cell `(0, 0)` within the framebuffer (scaled inner padding).
grid_origin: [2]f32 = .{ 0.0, 0.0 },

fn awakeNs(io: std.Io) u64 {
    return @intCast(std.Io.Clock.Timestamp.now(io, .awake).raw.toNanoseconds());
}

pub fn init(
    self: *App,
    gpa: std.mem.Allocator,
    io: std.Io,
    environ: *const std.process.Environ,
    argv0: []const u8,
    config: *const Config,
    custom_config_path: ?[]const u8,
) !void {
    log.debug("envi.block.len: {d}", .{environ.block.slice.len});

    const home_dir = try environ.getAlloc(gpa, "HOME");
    errdefer gpa.free(home_dir);
    if (!std.fs.path.isAbsolute(home_dir)) {
        return error.InvalidHomeDir;
    }

    log.debug("envi $HOME: '{s}'", .{home_dir});

    var envmap = try environ.createMap(gpa);
    defer envmap.deinit();

    const wayland_session = envmap.get("WAYLAND_DISPLAY") != null or
        std.mem.eql(u8, envmap.get("XDG_SESSION_TYPE") orelse "", "wayland");

    var dirs = try sagara.dirs.Application.resolve(
        gpa,
        terminal_option.name,
        home_dir,
        &envmap,
    );
    errdefer dirs.deinit(gpa);

    log.debug("dirs: {f}", .{dirs});

    // The user file: the --config path, else <config dir>/config.
    const user_cfg_path: []const u8 = if (custom_config_path) |ccp|
        try gpa.dupe(u8, ccp)
    else
        try sagara.config.paths.user(gpa, &dirs);
    errdefer gpa.free(user_cfg_path);

    // At startup a file with errors still applies its valid entries; the
    // banner names the first problem (decision P4).
    var loaded = try Loaded.load(gpa, io, config, home_dir, &.{ .file(sagara.config.paths.system), .file(user_cfg_path) });
    defer loaded.deinit(gpa);
    logConfigDiagnostics(gpa, &loaded);
    // Before takeArena: the filled paths live in this arena.
    useBuiltinFonts(io, loaded.arena.allocator(), &loaded, argv0) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadExePath => {
            log.err("no font: set `file` in [font] of {s}; the executable path is not usable", .{user_cfg_path});
            return error.NoFontFile;
        },
        error.BuiltinFontMissing => {
            log.err("no font: set `file` in [font] of {s}; missing {s}", .{ user_cfg_path, missingBuiltinFace(io, loaded.arena.allocator(), argv0) });
            return error.NoFontFile;
        },
    };
    var startup_banner = Modal.configBanner(&loaded);
    var config_arena = loaded.takeArena();
    errdefer config_arena.deinit();
    var active_config = loaded.config;
    // Clamped like every later size change (setFontSize).
    active_config.font.size = @max(active_config.font.min_size, @min(active_config.font.size, active_config.font.max_size));
    if (!hasFontFile(active_config.font)) {
        log.err("no font: set `file` in [font] of {s}", .{user_cfg_path});
        return error.NoFontFile;
    }

    // apply user's overrides environment values
    for (active_config.environments) |*envp| {
        try envmap.put(envp.key, envp.value);
    }

    const block: std.process.Environ.Block = switch (native_os) {
        .windows => try envmap.createWindowsBlock(gpa, .{}),
        else => try envmap.createPosixBlock(gpa, .{}),
    };
    defer block.deinit(gpa);

    // Without a configured program, the user's shell, like other terminals.
    const login_shell = try gpa.dupeSentinel(u8, process.defaultShell(envmap.get("SHELL"), process.passwdShell()), 0);
    defer gpa.free(login_shell);

    // A [shell] setting that can't start (a missing program or directory)
    // must not keep Sagara from starting: fall back to the login shell in
    // Sagara's own directory, and say so.
    const shell_spec: process.ShellSpec = .{
        .program = active_config.shell.program,
        .arguments = active_config.shell.arguments,
        .working_directory = active_config.shell.working_directory,
    };
    var failure: ?sagara.termio.pty.SpawnFailure = null;
    var pty = process.spawnShell(gpa, io, shell_spec, login_shell, block.slice, &failure) catch |err| switch (err) {
        error.SpawnFailed => if (shell_spec.isDefault()) {
            if (failure) |f| log.err("the shell failed to start: {f}", .{f}) else log.err("the shell failed to start: {}", .{err});
            return err;
        } else blk: {
            var message_buf: [256]u8 = undefined;
            const message = if (failure) |f|
                std.fmt.bufPrint(&message_buf, "[shell]: {f}; started {s} instead", .{ f, login_shell }) catch "[shell] failed to start; started the login shell instead"
            else
                "[shell] failed to start; started the login shell instead";
            log.err("{s}", .{message});
            startup_banner = .init(.err, "Shell error", message);
            break :blk try process.spawnShell(gpa, io, .{}, login_shell, block.slice, &failure);
        },
        else => return err,
    };
    errdefer pty.close(io);

    log.debug("termio.pty: {f}", .{pty});

    const platform_choice: Choice = Platform.choose(active_config.window.platform, wayland_session);
    log.debug("platform: {f}, forced: {}", .{ platform_choice, platform_choice.forced });

    var app_platform: Platform = try .init(platform_choice);
    errdefer app_platform.deinit();
    var win: Window = try app_platform.createWindow(.{
        .width = active_config.window.size.width,
        .height = active_config.window.size.height,
        .title = active_config.window.title orelse Config.Window.default_title,
        .decorations = active_config.window.decorations,
    });
    errdefer win.deinit();

    // The font is rasterized at the display's scale; the config's size is
    // in logical pixels.
    const content_scale = win.contentScale().width;
    const font_pixels: Freetype.FontConfig = .{
        .faces = active_config.font.faces,
        .height = Freetype.FontConfig.pixelSize(active_config.font.size, content_scale),
    };
    log.info("display scale {d:.2}, font {d} px for size {d}", .{
        content_scale,
        font_pixels.height,
        active_config.font.size,
    });
    var rasterizer: Rasterizer = try .init(gpa, font_pixels);
    errdefer rasterizer.deinit(gpa);

    var atlas: Atlas = try .init(gpa, .{});
    errdefer atlas.deinit();

    const decoration_option = view_options.decoration(&active_config);
    var frame_builder: FrameBuilderType = try .init(gpa, .{
        .dim_alpha = active_config.window.dim_alpha,
        .decoration = decoration_option,
    });
    errdefer frame_builder.deinit(gpa);

    atlas.preRasterize(gpa, &rasterizer, .{ .start = 0x20, .end = 0x7F });

    var renderer: RendererType = try .init(.{
        .background = active_config.window.background,
        .font_metrics = rasterizer.metrics,
        .cursor = view_options.cursor(active_config.cursor),
        .decoration = decoration_option,
        .scrollbar = view_options.scrollbar(active_config.scrollbar),
        .selection = view_options.selection(active_config.selection),
        .modal_blur = active_config.window.modal.blur,
        .modal_blur_radius = active_config.window.modal.blur_radius,
        // The renderer stores the configured effects; `draw` applies the
        // current focus itself, so query the helpers as if unfocused.
        .inactive_blur = active_config.window.effectiveInactiveBlur(false),
        .inactive_blur_radius = active_config.window.inactive_blur_radius,
        .inactive_dim_alpha = alphaByte(active_config.window.effectiveInactiveDimAlpha(false)),
    });
    errdefer renderer.deinit();

    const wellbeing_state = try gpa.create(wellbeing.Wellbeing);
    errdefer gpa.destroy(wellbeing_state);
    wellbeing_state.* = .init(active_config.wellbeing);
    const open_ms: i64 = @intCast(std.Io.Clock.Timestamp.now(io, .real).raw.toMilliseconds());
    wellbeing_state.open(io, dirs.state, open_ms) catch |err| {
        log.warn("cannot read wellbeing state in {s}: {t}; starting empty", .{ wellbeing_state.stateDir(dirs.state), err });
    };
    errdefer wellbeing_state.close(io);
    const wellbeing_watch = startWellbeingWatch(gpa, wellbeing_state, dirs.state);
    errdefer if (wellbeing_watch) |watch| watch.destroy(gpa);

    // Created before the driver, which writes to it, and destroyed after it.
    const latency: latency_trace.Handle = if (latency_trace.enabled) try latency_trace.Trace.create(gpa) else {};
    errdefer if (latency_trace.enabled) latency.?.destroy(gpa);
    const latency_path = if (latency_trace.enabled) environ.getAlloc(gpa, "SAGARA_LATENCY_TRACE") catch |err| switch (err) {
        error.EnvironmentVariableMissing => try std.fmt.allocPrint(gpa, "{s}/latency-{d}.csv", .{ dirs.state, std.c.getpid() }),
        else => |e| return e,
    } else {};
    errdefer if (latency_trace.enabled) gpa.free(latency_path);
    if (latency_trace.enabled) {
        log.info("latency trace: writing to {s} on exit", .{latency_path});
    }

    // XTGETTCAP reports the TERM the shell got, config override included.
    const term_name: TermName = TermName.init(envmap.get("TERM") orelse "") catch blk: {
        log.warn("TERM is longer than {d} bytes; XTGETTCAP will not report it", .{sagara.terminal.term.max_term_name_len});
        break :blk .empty;
    };
    const resolved_theme = active_config.resolvedTheme();
    const driver_options: sagara.driver.Options = .{
        .theme = resolved_theme,
        .sync_output_timeout_ms = sync_output_timeout_ms,
        .term_name = term_name,
        .wakeup_fn = Platform.postWakeup,
    };
    // The single-threaded driver is for tests.
    var driver: Driver = .{ .threaded = try ThreadedDriverType.create(gpa, io, pty, driver_options, latency) };
    errdefer driver.deinit();

    const background_alpha = active_config.window.background.alpha;

    const classifier = try unicode.Classifier.init(active_config.selection.classifier);
    const now_ns = awakeNs(io);

    const watcher: ?sagara.config.Watcher = sagara.config.Watcher.init(
        std.fs.path.dirname(user_cfg_path) orelse dirs.config,
        std.fs.path.basename(user_cfg_path),
    );

    signal.install();

    const overlay = createKit(gpa, io, argv0, content_scale, active_config.font.faces.regular);
    errdefer if (overlay) |k| k.destroy(gpa);
    var ascii_frames = loadAsciiFrames(gpa, io, active_config.window.wellbeing_ascii.file);
    errdefer if (ascii_frames) |*frames| frames.deinit(gpa);
    var initial_pending_banner: ?Modal.PendingAlert = null;
    if (overlay) |k| {
        k.configure(.fromConfig(active_config.ui, active_config.window));
        if (active_config.wellbeing.enabled and active_config.window.wellbeing_widget.default_visible) {
            _ = k.toggleWellbeingWidget();
            _ = k.syncWellbeingWidget(wellbeingWidgetSnapshot(wellbeing_state));
        }
        if (active_config.window.banner.enabled) {
            if (startup_banner) |b| {
                if (win.focused()) {
                    _ = k.showAlert(b.request());
                } else {
                    initial_pending_banner = b;
                }
            }
        }
    }

    var modal: Modal = try .init(gpa, initial_pending_banner);
    errdefer modal.deinit(gpa);

    const cold = try gpa.create(Cold);
    errdefer gpa.destroy(cold);
    cold.* = .{
        .dirs = dirs,
        .config_watcher = watcher,
        .config_arena = config_arena,
        .config_path = user_cfg_path,
        .home_dir = home_dir,
        .argv0 = argv0,
        .base_config = config,
    };

    self.* = .{
        .io = io,
        .driver = driver,
        .latency = latency,
        .latency_path = latency_path,
        .window = win,
        .platform = app_platform,
        .modal = modal,
        .pacing = .init(
            active_config.cursor.blink_interval_ms,
            active_config.cursor.rapid_blink_interval_ms,
            app_platform.primaryRefreshHz(),
            now_ns,
        ),
        .background_color = resolved_theme.background.toNormalizedRgba(background_alpha),
        .allocator = gpa,
        .renderer = renderer,
        .rasterizer = rasterizer,
        .atlas = atlas,
        .frame_builder = frame_builder,
        .config = active_config,
        .cold = cold,
        .font_size = active_config.font.size,
        .content_scale = content_scale,
        .wellbeing_state = wellbeing_state,
        .wellbeing_watch = wellbeing_watch,
        .kit_overlay = overlay,
        .ascii_frames = ascii_frames,
        .frame_buffer_size = .empty,
        .word_classifier = classifier,
    };

    const raw_mode = win.decorationMode();
    self.decoration_mode = if (raw_mode == .client and self.kit_overlay == null) blk: {
        log.warn("client decoration panel unavailable without KitOverlay; falling back to borderless", .{});
        break :blk .none;
    } else raw_mode;
    self.window_state = win.windowState();
    self.wm_capabilities = win.wmCapabilities();
    self.chrome_insets = win.chromeInsets();
    self.syncTitleBarOverlay();
    if (self.kit_overlay) |kit_ov| {
        _ = kit_ov.titlebar.setTitle(active_config.window.title orelse Config.Window.default_title);
    }
}

pub fn deinit(self: *App, gpa: std.mem.Allocator) void {
    // First: background threads (wellbeing watch and driver worker) wake the
    // platform, so both must be joined before window/platform teardown.
    if (self.wellbeing_watch) |watch| watch.destroy(gpa);
    self.wellbeing_watch = null;
    if (self.cold.config_watcher) |*w| w.deinit();
    gpa.free(self.cold.config_path);
    gpa.free(self.cold.home_dir);

    if (self.ascii_frames) |*frames| frames.deinit(gpa);
    self.ascii_frames = null;
    if (self.ascii_overlay) |ao| ao.destroy(gpa);
    self.ascii_overlay = null;
    if (self.kit_overlay) |overlay| overlay.destroy(gpa);
    self.renderer.deinit();
    self.frame_builder.deinit(gpa);
    self.atlas.deinit();
    self.rasterizer.deinit(gpa);
    self.driver.deinit();
    self.window.deinit();
    self.platform.deinit();
    self.modal.deinit(gpa);
    if (latency_trace.enabled) {
        // The driver's worker has been joined, so the trace is complete.
        if (self.latency.?.writeFile(self.io, self.latency_path)) {
            log.info("latency trace written to {s}", .{self.latency_path});
        } else |err| {
            log.err("cannot write the latency trace to {s}: {}", .{ self.latency_path, err });
        }
        self.latency.?.destroy(gpa);
        gpa.free(self.latency_path);
    }

    // No toast: the window is closing.
    self.wellbeing_state.sync(self.io, self.cold.dirs.state, self.wallSeconds(), .merge) catch |err| {
        log.err("cannot save wellbeing state in {s}: {t}", .{ self.wellbeing_state.stateDir(self.cold.dirs.state), err });
    };
    self.wellbeing_state.close(self.io);
    gpa.destroy(self.wellbeing_state);
    self.cold.dirs.deinit(gpa);
    // Last: the window, rasterizer and driver above were set up from config
    // values that live here.
    self.cold.config_arena.deinit();
    gpa.destroy(self.cold);
}

fn applyEffects(self: *App, effects: Pacing.Effects) void {
    self.pacing.mark(effects);
    if (effects.has(.pointer_visibility)) self.window.setPointerVisible(self.pointer.isVisible());
    if (effects.has(.recheck_clipboard)) self.maybeOpenClipboardDialog();
}

pub fn run(self: *App) !void {
    // initialize window size and pty window size
    {
        const frame_buffer_size = self.window.framebufferSize(u16);
        self.handleResize(frame_buffer_size);
    }

    // The platform backend installs the window callbacks when it creates the
    // window; events are drained from its ring after each event-loop wait.
    // A window can open unfocused and then never get a focus event. Both
    // flags start true, so that window would count screen time and fire
    // reminders. Assigning the flag skips `windowFocusChanged`, which would
    // count the open itself as activity.
    const focused_now = self.window.focused();
    self.window_focused = focused_now;
    self.wellbeing_state.window_focused = focused_now;
    self.syncWindowEffects();
    if (focused_now) self.applyPendingBanner();

    start: while (true) {
        if (self.window.shouldClose()) {
            if (self.config.window.on_close == .close or self.modal.isQuitConfirmed()) break :start;
            self.requestQuit();
        }
        const dt_ms = self.pacing.advanceClock(awakeNs(self.io));
        const dt_clamped: u64 = @min(dt_ms, 500);

        const blink_effects = self.pacing.tick(dt_clamped);
        const blink_changed = blink_effects.has(.redraw);
        self.applyEffects(blink_effects);
        var title_updated = false;

        const now_real = std.Io.Clock.Timestamp.now(self.io, .real);
        const local_s = self.local_clock.localSeconds(@intCast(now_real.raw.toSeconds()));

        const wb_res = self.wellbeing_state.tick(dt_clamped, self.driver.getMasterFd(), local_s, @intCast(now_real.raw.toMilliseconds()));
        if (self.renderer.grayscale != wb_res.grayscale or !std.meta.eql(self.renderer.color_tint, wb_res.tint)) {
            self.renderer.grayscale = wb_res.grayscale;
            self.renderer.color_tint = wb_res.tint;
            self.applyEffects(.initMany(&.{ .redraw, .renderer_dirty }));
        }
        if (wb_res.needs_redraw) {
            self.applyEffects(.initMany(&.{ .redraw, .renderer_dirty }));
        }
        self.syncWellbeing(@intCast(now_real.raw.toSeconds()));
        if (wb_res.phase_changed or wb_res.alert != null) self.ringBell();
        self.syncWellbeingKit(wb_res.alert != null);
        if (self.ascii_state.tick(
            dt_clamped,
            self.wellbeingOverlayMode().showsAscii(),
            self.frame_buffer_size.hasArea(),
            self.config.ui.motion != .none,
            self.config.window.wellbeing_ascii.fps,
        )) {
            self.applyEffects(.initMany(&.{ .redraw, .renderer_dirty }));
        }

        var had_data = false;
        const driver_events = try self.driver.pollAndDrain();
        const f = driver_events.bits();

        if (f.had_data) {
            had_data = true;
            self.applyEffects(.of(.redraw));
        }

        if (f.bell) self.ringBell();

        if (driver_events.getResize()) |resize| {
            self.driver.sendInput(.{
                .resize = .{
                    .rows = resize.rows,
                    .cols = resize.cols,
                    .pixel_width = self.frame_buffer_size.width,
                    .pixel_height = self.frame_buffer_size.height,
                },
            }) catch |err| {
                log.err("driver resize failed: {}", .{err});
            };
            self.applyEffects(.of(.redraw));
        }

        if (f.hard_reset) {
            self.selection = .empty;
            self.frame_buffer_size = .empty;
            self.handleResize(self.window.framebufferSize(u16));
        }

        if (f.selection_reset) {
            self.selection = .empty;
            self.applyEffects(.of(.redraw));
        }

        if (f.clipboard) self.handleClipboard();

        if (f.title or f.hard_reset) {
            title_updated = true;
            self.updateWindowTitle();
        }

        if (f.child_closed) {
            break :start;
        }

        if (self.content_scale_pending != 0) {
            const scale = self.content_scale_pending;
            self.content_scale_pending = 0;
            self.applyContentScale(scale);
        }

        if (self.font_size_pending != 0) {
            const size = self.font_size_pending;
            self.font_size_pending = 0;
            self.setFontSize(size);
        }

        if (self.kit_overlay) |overlay| {
            // The real time: a toast whose wakeup is seconds away must not
            // have that sleep clamped, or it would stay several times as long.
            if (overlay.tick(dt_ms)) self.applyEffects(.of(.redraw));
            self.syncWellbeingKit(false);
        }
        self.tickPointerIdle(dt_ms);
        if (self.renderer.tick(dt_clamped)) {
            self.applyEffects(.initMany(&.{ .redraw, .renderer_dirty }));
        }

        if (signal.takeHup()) self.reloadConfig();

        if (self.cold.config_watcher) |*w| {
            if (w.checkChanged()) {
                self.reloadConfig();
            }
        }

        if (had_data or self.pacing.hasRedraw() or self.driver.hasNewFrame()) {
            // Events keep flowing while this sleeps, so a key is queued and
            // its echo can be published before the draw latches the frame.
            self.waitUntilFrame();
            if (latency_trace.enabled) self.latency.?.setCause(blink_changed, title_updated);
            _ = self.pacing.consumeRedraw();
            _ = try self.renderFrame();
        }

        self.waitForNextEvent(had_data);
        if (latency_trace.enabled) self.latency.?.eventsHandled();
        self.flushScroll();
    }
}

fn syncWindowEffects(self: *App) void {
    const win_cfg = &self.config.window;
    self.background_color[3] = win_cfg.effectiveBackgroundAlpha(self.window_focused);
    self.renderer.background.option.alpha = self.background_color[3];
    // As in init: the renderer stores configured effects; draw applies focus.
    self.renderer.setInactiveEffects(
        win_cfg.effectiveInactiveBlur(false),
        win_cfg.inactive_blur_radius,
        alphaByte(win_cfg.effectiveInactiveDimAlpha(false)),
    );
}

fn showPointer(self: *App) void {
    self.applyEffects(self.pointer.show());
}

fn hidePointerOnTyping(self: *App) void {
    if (self.hasModalOverlay()) return;
    self.applyEffects(self.pointer.onTyping(
        .{
            .mode = self.config.window.mouse_auto_hide,
            .timeout_ms = self.config.window.mouse_idle_timeout_ms,
        },
        .{ .focused = self.window_focused },
    ));
}

fn tickPointerIdle(self: *App, dt_ms: u64) void {
    self.applyEffects(self.pointer.tickIdle(
        dt_ms,
        .{
            .mode = self.config.window.mouse_auto_hide,
            .timeout_ms = self.config.window.mouse_idle_timeout_ms,
        },
        .{
            .focused = self.window_focused,
            .modal_active = self.hasModalOverlay(),
        },
    ));
}

/// The link id under the pointer in `frame`, or 0 for no linked cell.
fn hoveredLinkId(self: *App, frame: *const FrameType) u16 {
    const col, const row = self.mouseCellPos(self.pointer.x, self.pointer.y, frame.active_cols, frame.active_rows);
    return frame.styleOf(frame.cellAt(row, col)).linkId();
}

/// Whether the configured modifier for `show_targets` is down.
fn linkHintEnabled(self: *App) bool {
    return self.pointer.linkHintEnabled(self.config.hyperlink);
}

fn chromeTopInsetPx(self: *const App) u16 {
    if (self.kit_overlay == null) return 0;
    const logical_h = titlebar.effectiveHeight(self.decoration_mode, self.window_state, self.chrome_insets);
    if (logical_h <= 0) return 0;
    const scale = if (self.content_scale > 0) self.content_scale else 1.0;
    return @intFromFloat(@round(logical_h * scale));
}

fn scrollbarTrackTop(self: *const App) f32 {
    return @floatFromInt(self.chromeTopInsetPx());
}

fn scrollbarTrackHeight(self: *const App) f32 {
    return @max(0, self.frame_buffer_size.toF32().height - self.scrollbarTrackTop());
}

fn syncTitleBarOverlay(self: *App) void {
    const overlay = self.kit_overlay orelse return;
    overlay.titlebar.mode = self.decoration_mode;
    overlay.titlebar.state = self.window_state;
    overlay.titlebar.capabilities = self.wm_capabilities;
    overlay.titlebar.insets = self.chrome_insets;
    overlay.titlebar.pressed = self.titlebar_pressed;
}

fn updatePointerShape(self: *App, shift_held: bool) void {
    if (self.kit_overlay != null and !self.hasModalOverlay() and
        self.selection.phase != .dragging and !self.pointer.scrollbar_dragging)
    {
        const scale = if (self.content_scale > 0) self.content_scale else 1.0;
        const lx: f32 = @floatCast(self.pointer.x / scale);
        const ly: f32 = @floatCast(self.pointer.y / scale);
        const win_w: f32 = @as(f32, @floatFromInt(self.frame_buffer_size.width)) / scale;
        const win_h: f32 = @as(f32, @floatFromInt(self.frame_buffer_size.height)) / scale;
        switch (titlebar.hitTest(lx, ly, win_w, win_h, self.decoration_mode, self.window_state, self.wm_capabilities, self.chrome_insets)) {
            .resize => |edge| {
                if (self.kit_overlay) |overlay| {
                    if (overlay.titlebar.hovered != null) {
                        overlay.titlebar.hovered = null;
                        self.applyEffects(.of(.redraw));
                    }
                }
                self.window.setPointerShape(.fromResizeEdge(edge));
                return;
            },
            .button => |kind| {
                if (self.kit_overlay) |overlay| {
                    if (overlay.titlebar.hovered != kind) {
                        overlay.titlebar.hovered = kind;
                        self.applyEffects(.of(.redraw));
                    }
                }
                self.window.setPointerShape(.hand);
                return;
            },
            .drag_area => {
                if (self.kit_overlay) |overlay| {
                    if (overlay.titlebar.hovered != null) {
                        overlay.titlebar.hovered = null;
                        self.applyEffects(.of(.redraw));
                    }
                }
                self.window.setPointerShape(.arrow);
                return;
            },
            .content => {
                if (self.kit_overlay) |overlay| {
                    if (overlay.titlebar.hovered != null) {
                        overlay.titlebar.hovered = null;
                        self.applyEffects(.of(.redraw));
                    }
                }
            },
        }
    }
    const kit_pointer = if (self.kit_overlay) |overlay|
        overlay.pointerShape(self.pointer.x / self.content_scale, self.pointer.y / self.content_scale)
    else
        null;
    const scrollbar_active = self.pointer.scrollbar_dragging or self.renderer.scrollbar.hover;
    const mouse_reporting = self.driver.getModes().mouse_reporting;
    const frame = self.driver.getFrame();
    const link = self.hoveredLinkId(frame);
    const link_hover = link != 0 and frame.hyperlink(link) != null;
    const hint_visible = link_hover and self.linkHintEnabled() and
        !self.hasModalOverlay() and !scrollbar_active;
    self.applyEffects(self.pointer.updateLinkHint(link, hint_visible));
    const shape = Pointer.resolveShape(
        kit_pointer,
        self.hasModalOverlay(),
        scrollbar_active,
        mouse_reporting,
        shift_held,
        link_hover,
    );
    // The renderer and platform shapes share their order and values.
    self.window.setPointerShape(shape);
}

/// Starts tracing bytes about to go to the driver; pair with
/// `latencyQueued`. Only with `-Dtrace-latency`.
fn latencyBeginSend(self: *App) u32 {
    return self.latency.?.beginSend(latency_trace.now(self.io));
}

/// The bytes traced as `seq` were pushed to the driver.
fn latencyQueued(self: *App, seq: u32) void {
    self.latency.?.stamp(seq, .queued, latency_trace.now(self.io));
}

fn renderFrame(self: *App) !bool {
    const render_enter = awakeNs(self.io);
    const atlas = &self.atlas;
    const current_frame = self.driver.getFrame();
    if (latency_trace.enabled) {
        self.latency.?.framePicked(self.driver.latencyFrameSeq(), latency_trace.now(self.io));
    }

    const selection_state = self.buildSelectionState(current_frame);

    // Resolve the link under the pointer before building the frame so the
    // decoration pass can underline it. A modal or the scrollbar takes the
    // hover away, matching the tooltip and the pointer shape.
    const hovered_link = self.hoveredLinkId(current_frame);
    // A link without a snapshot URI cannot be opened or shown, so it gets
    // no hover underline either.
    const clickable_hover = if (current_frame.hyperlink(hovered_link) != null) hovered_link else 0;
    self.frame_builder.hovered_link = if (self.hasModalOverlay() or
        self.pointer.scrollbar_dragging or self.renderer.scrollbar.hover) 0 else clickable_hover;

    var frame = try self.frame_builder.build(
        self.allocator,
        current_frame,
        atlas,
        &self.rasterizer,
        self.pacing.blink_on,
        self.pacing.blink_rapid_on,
        selection_state,
        null,
    );

    const fb_width: f32 = self.frame_buffer_size.toF32().width;
    const fb_height: f32 = self.frame_buffer_size.toF32().height;
    var background: [3]u8 = undefined;
    for (&background, self.background_color[0..3]) |*out, channel| {
        out.* = @intFromFloat(@round(std.math.clamp(channel, 0, 1) * 255));
    }

    const overlay_mode = self.wellbeingOverlayMode();
    var ascii_ready = false;
    if (overlay_mode.showsAscii()) {
        if (self.ensureAsciiOverlay()) |ao| {
            const theme = self.config.ui.color_scheme.variant(background).theme();
            const accent = self.wellbeingAccent(theme);
            const backdrop: kit.Theme.Color = .{
                .r = theme.background.r,
                .g = theme.background.g,
                .b = theme.background.b,
                .a = 242, // FIXME opt in/out
            };
            ao.prepare(self.allocator, atlas, &self.rasterizer, .{
                .source = self.asciiSource(),
                .aspect = self.config.window.wellbeing_ascii.cell_aspect,
                .time_s = self.ascii_state.timeSeconds(),
                .progress = self.ascii_state.progress(self.wellbeing_state),
                .palette = kit.AsciiCanvas.Palette.fromTheme(theme, accent),
                .backdrop = backdrop,
                .screen_w = fb_width,
                .screen_h = fb_height,
                .bottom_reserve_px = 0,
            }) catch |err| {
                log.err("cannot prepare ASCII overlay: {t}", .{err});
            };
            ascii_ready = true;
            if (!self.ascii_state.drawn_last) frame.dirty.overlay = true;
        }
    } else if (self.ascii_state.drawn_last) {
        frame.dirty.overlay = true;
    }

    var link_hint: ?KitOverlay.LinkHint = null;
    if (self.linkHintEnabled() and !self.hasModalOverlay() and
        (if (self.kit_overlay) |overlay| !overlay.linkMenuOpen() else true) and
        !self.pointer.scrollbar_dragging and !self.renderer.scrollbar.hover and !ascii_ready)
    {
        if (hovered_link != 0) if (current_frame.hyperlink(hovered_link)) |uri| {
            link_hint = .{
                .uri = uri,
                .style = self.config.hyperlink.target_style,
                .layout = self.config.hyperlink.tooltip,
                .x = self.pointer.x / self.content_scale,
                .y = self.pointer.y / self.content_scale,
            };
        };
    }

    if (self.kit_overlay) |overlay| {
        // The size `handleResize` last saw: asking the window is a
        // round trip to the X server on every frame.
        if (overlay.buildFrame(atlas, fb_width / self.content_scale, fb_height / self.content_scale, background, link_hint)) {
            frame.dirty.overlay = true;
        }
        frame.overlay_has_modal = overlay.hasScrim() and !ascii_ready;
    }
    const shift_held = self.platform.isKeyDown(self.window, .left_shift) or
        self.platform.isKeyDown(self.window, .right_shift);
    self.updatePointerShape(shift_held);

    if (!frame.dirty.any() and !self.pacing.hasRendererDirty()) {
        self.pacing.cancelPrediction();
        return false;
    }
    _ = self.pacing.consumeRendererDirty();

    if (latency_trace.enabled) self.latency.?.frameBuilt(latency_trace.now(self.io));

    const dimension = self.window.framebufferSize(f32);
    self.renderer.scrollbar.track_top = self.scrollbarTrackTop();
    self.renderer.draw(
        frame,
        atlas,
        dimension,
        self.background_color,
        self.window_focused,
        if (selection_state) |state| state.bg else null,
        .{ .blink_on = self.pacing.blink_on, .blink_rapid_on = self.pacing.blink_rapid_on },
    );
    if (ascii_ready) {
        if (self.ascii_overlay) |ao| ao.draw(atlas, dimension.width, dimension.height);
    }
    self.ascii_state.drawn_last = ascii_ready;
    if (self.kit_overlay) |overlay| overlay.draw(atlas, dimension.width, dimension.height);

    const swapped_seq = if (latency_trace.enabled) self.latency.?.frameDrawn(latency_trace.now(self.io)) else {};
    const swap_enter = awakeNs(self.io);
    self.window.swapBuffers();
    const swap_return = awakeNs(self.io);
    self.pacing.observeSwap(swap_enter, swap_return, swap_enter -| render_enter);
    if (latency_trace.enabled and swapped_seq != 0) {
        self.latency.?.stamp(swapped_seq, .swapped, latency_trace.now(self.io));
    }
    return true;
}

/// Delivers every queued platform event in order, then reports any the
/// bounded ring had to drop.
fn drainPlatformEvents(self: *App) void {
    var event: PlatformEvent = undefined;
    while (self.platform.nextEvent(&event)) {
        switch (event) {
            .key => |e| self.onKey(e),
            .text => |e| self.onText(e.codepoint),
            .preedit => {},
            .mouse_button => |e| self.onMouseButton(e),
            .cursor_pos => |e| self.onCursorPos(e.x, e.y),
            .scroll => |e| self.onScroll(e.dx, e.dy),
            .cursor_enter => |e| self.onCursorEnter(e.entered),
            .focus => |e| self.onFocus(e.focused),
            .framebuffer_size => |e| self.onFramebufferSize(e.width, e.height),
            .content_scale => |e| self.onContentScale(e.x, e.y),
            .close => self.onClose(),
            .window_state => |e| self.onWindowState(e.state, e.capabilities),
            .decoration_mode => |e| self.onDecorationMode(e.mode),
        }
    }
    const dropped = self.platform.takeDropped();
    if (dropped > 0) log.warn("dropped {} platform events", .{dropped});
}

fn onWindowState(self: *App, next_state: chrome.State, next_caps: chrome.Capabilities) void {
    const inset_before = self.chromeTopInsetPx();
    self.window_state = next_state;
    self.wm_capabilities = next_caps;
    self.chrome_insets = self.window.chromeInsets();
    self.syncTitleBarOverlay();
    if (self.chromeTopInsetPx() != inset_before) {
        self.frame_buffer_size = .empty;
        self.handleResize(self.window.framebufferSize(u16));
    }
    self.applyEffects(.of(.redraw));
}

fn onDecorationMode(self: *App, next_mode: chrome.Decoration.Mode) void {
    const resolved: chrome.Decoration.Mode = if (next_mode == .client and self.kit_overlay == null) blk: {
        log.warn("client decoration panel unavailable without KitOverlay; falling back to borderless", .{});
        break :blk .none;
    } else next_mode;
    if (resolved == self.decoration_mode) return;
    self.decoration_mode = resolved;
    self.chrome_insets = self.window.chromeInsets();
    self.syncTitleBarOverlay();
    self.frame_buffer_size = .empty;
    self.handleResize(self.window.framebufferSize(u16));
    self.applyEffects(.of(.redraw));
}

/// Sleeps until this frame's draw should start. The long gap is one sleep:
/// the event wait returns on the worker's empty event and was ending the
/// wait early. The last 1.5 ms is polled in short slices so a key and its
/// character are delivered while the echo can still publish.
fn waitUntilFrame(self: *App) void {
    self.pacing.beginWait(awakeNs(self.io));
    self.platform.pollEvents();
    self.drainPlatformEvents();
    while (true) {
        const sleep = self.pacing.sleepNs(awakeNs(self.io));
        if (sleep == 0) break;
        const slice: i96 = @intCast(if (sleep > 1_500_000) sleep - 1_500_000 else @min(sleep, 250_000));
        std.Io.sleep(self.io, .fromNanoseconds(slice), .awake) catch |err| switch (err) {
            // The Io is shutting down: stop waiting and draw now.
            error.Canceled => break,
        };
        self.platform.pollEvents();
        self.drainPlatformEvents();
    }
}

/// Polls when pty data arrived or a new frame is ready, else sleeps until the next blink or
/// focus tick or an input event (capped to 8ms if a redraw is pending).
fn waitForNextEvent(self: *App, had_data: bool) void {
    if (had_data or self.driver.hasNewFrame()) {
        self.platform.pollEvents();
        self.drainPlatformEvents();
        return;
    }

    const alert = self.wellbeing_state.current_alert;
    const animating = alert.kind != .none and alert.remaining_s > 0 and alert.show_animation and alert.animation != .none;
    const lock_active = self.wellbeing_state.input_locked and self.wellbeing_state.option.lock_screen.enabled;

    var other_ms = @min(
        self.wellbeing_state.focus_state.msUntilTick(),
        self.wellbeing_state.msUntilSync(self.wallMs()),
    );
    other_ms = @min(
        other_ms,
        self.pointer.wakeMs(
            .{
                .timeout_ms = self.config.window.mouse_idle_timeout_ms,
                .mode = self.config.window.mouse_auto_hide,
            },
            .{
                .focused = self.window_focused,
                .modal_active = self.hasModalOverlay(),
            },
        ),
    );
    if (self.kit_overlay) |overlay| {
        if (overlay.wakeMs()) |wake| other_ms = @min(other_ms, wake);
    }
    const ascii_active = self.wellbeingOverlayMode().showsAscii();
    if (self.ascii_state.wakeMs(
        ascii_active,
        self.frame_buffer_size.hasArea(),
        self.config.ui.motion != .none,
        self.config.window.wellbeing_ascii.fps,
    )) |ascii_wake| {
        other_ms = @min(other_ms, ascii_wake);
    }
    if ((lock_active or ascii_active) and alert.remaining_s > 0) other_ms = @min(other_ms, 1000);
    if (animating and !ascii_active) other_ms = @min(other_ms, 33);

    const ms = self.pacing.nextWakeMs(other_ms);
    self.platform.waitEvents(@as(f64, @floatFromInt(ms)));
    self.drainPlatformEvents();
}

fn buildSelectionState(self: *App, frame: *const FrameType) ?SelectionState {
    if (self.selection.phase == .none) return null;

    const is_primary = !frame.is_alternate;

    const active_rows: i64 = @intCast(frame.active_rows);
    const active_cols: u16 = frame.active_cols;
    const total_lines_scrolled = frame.total_lines_scrolled;
    const scrollback_used: i64 = @intCast(frame.scrollback_used);

    const start_anchor = resolveAnchor(self.selection.range.start, total_lines_scrolled, scrollback_used) orelse return null;
    const end_anchor = resolveAnchor(self.selection.range.end, total_lines_scrolled, scrollback_used) orelse return null;
    const viewport_offset: i64 = @intCast(frame.viewport_offset);

    const start_row_i = start_anchor + viewport_offset;
    const end_row_i = end_anchor + viewport_offset;

    // Determine which raw endpoint is "lo" (topmost) vs "hi" (bottommost) in
    // display-row space, since start/end roles can be swapped for .word/.line.
    const start_is_lo = start_row_i <= end_row_i;

    const lo_row_i = if (start_is_lo) start_row_i else end_row_i;
    const hi_row_i = if (start_is_lo) end_row_i else start_row_i;

    const lo_col_raw = sagara.Selection.clampColumn(if (start_is_lo) self.selection.range.start.col else self.selection.range.end.col, active_cols);
    const hi_col_raw = sagara.Selection.clampColumn(if (start_is_lo) self.selection.range.end.col else self.selection.range.start.col, active_cols);

    // Both endpoints scrolled entirely out of view, nothing to draw.
    if (hi_row_i < 0 or lo_row_i > active_rows - 1) return null;

    // If the lo endpoint is clipped off the top, its column no longer means
    // anything (the actual row isn't visible), force it to column 0 so the
    // clipped row renders as a full-width band from the left edge.
    const lo_col: u16 = if (lo_row_i < 0) 0 else lo_col_raw;

    // Same for the hi endpoint clipped off the bottom, force to the last column.
    const hi_col: u16 = if (hi_row_i > active_rows - 1) active_cols - 1 else hi_col_raw;

    const lo_row: u16 = @intCast(std.math.clamp(lo_row_i, 0, active_rows - 1));
    const hi_row: u16 = @intCast(std.math.clamp(hi_row_i, 0, active_rows - 1));

    // Re-map back into start/end (preserving whichever role was actually "lo").
    const start_row, const start_col, const end_row, const end_col = if (start_is_lo)
        .{ lo_row, lo_col, hi_row, hi_col }
    else
        .{ hi_row, hi_col, lo_row, lo_col };

    // On the alternate buffer, apps manage their own selection highlighting.
    // Only apply the theme selection color on the primary buffer.

    const sel_theme = self.config.resolvedTheme();
    const foreground = blk: {
        if (frame.selection_foreground) |fg| break :blk fg;
        if (is_primary) break :blk sel_theme.selection_foreground.toArray();
        break :blk null;
    };

    const background = blk: {
        if (frame.selection_background) |bg| break :blk bg;
        if (is_primary) break :blk sel_theme.selection_background.toArray();
        break :blk null;
    };

    const fg_alpha: u8 = @intFromFloat(@round(self.config.selection.foreground_opacity * 255.0));

    return .{
        .active = true,
        .start_row = start_row,
        .start_col = start_col,
        .end_row = end_row,
        .end_col = end_col,
        .bg = background,
        .fg = foreground,
        .fg_alpha = fg_alpha,
        .kind = self.selection.kind,
    };
}

fn updateWindowTitle(self: *App) void {
    var buf: [sagara.terminal.max_title_len:0]u8 = undefined;
    const title = windowTitle(self.config.window.title, self.driver.copyTitle(&buf));
    self.window.setTitle(title);
    if (self.kit_overlay) |kit_ov| {
        if (kit_ov.titlebar.setTitle(title)) {
            self.applyEffects(.initMany(&.{ .redraw, .renderer_dirty }));
        }
    }
}

/// The title to show: the configured text when it is set, else the title
/// the program set, else `Config.Window.default_title`.
pub fn windowTitle(configured: ?[:0]const u8, program: [:0]const u8) [:0]const u8 {
    if (configured) |text| return text;
    return if (program.len > 0) program else Config.Window.default_title;
}

/// Rings the X bell at the configured volume (window attention only where
/// there is no audible bell), unless the bell is off or muted by wellbeing.
fn ringBell(self: *App) void {
    if (!self.config.window.bell.enabled) return;
    if (self.wellbeing_state.mute_audio_bell) return;
    self.window.ringBell(self.config.window.bell.volume);
}

pub fn handleResize(self: *App, dimension: Framebuffer) void {
    const frame_buffer_width = dimension.width;
    const frame_buffer_height = dimension.height;

    if (self.frame_buffer_size.eql(dimension)) return;

    self.frame_buffer_size = dimension;

    const cell_width = self.rasterizer.cell_width;
    const cell_height = self.rasterizer.cell_height;
    if (cell_width == 0 or cell_height == 0) return;

    const pad_x = Pointer.scaledPaddingPx(self.config.window.padding_x, self.content_scale);
    const pad_y = Pointer.scaledPaddingPx(self.config.window.padding_y, self.content_scale);
    const top_inset = self.chromeTopInsetPx();
    const layout = Pointer.gridLayout(
        frame_buffer_width,
        frame_buffer_height,
        cell_width,
        cell_height,
        pad_x,
        pad_y,
        top_inset,
        terminal_option.max_cols,
        terminal_option.max_rows,
    );
    const new_cols = layout.cols;
    const new_rows = layout.rows;
    if (new_rows == 0 or new_cols == 0) return;

    self.grid_origin = .{ @floatFromInt(layout.origin_x), @floatFromInt(layout.origin_y) };
    self.renderer.setGridOrigin(self.grid_origin[0], self.grid_origin[1]);

    const eff_y = layout.origin_y -| top_inset;
    const usable_h = frame_buffer_height -| top_inset;
    self.driver.sendInput(.{
        .resize = .{
            .rows = new_rows,
            .cols = new_cols,
            .pixel_width = frame_buffer_width -| layout.origin_x *| 2,
            .pixel_height = usable_h -| eff_y *| 2,
        },
    }) catch |err| {
        log.err("handleResize: driver sendInput failed: {}", .{err});
    };

    log.debug("fb={}x{} pad={}x{} cell={}x{} grid={}cols {}rows (unused: {}px right, {}px bottom)", .{
        frame_buffer_width,                                                     frame_buffer_height,
        layout.origin_x,                                                        layout.origin_y,
        cell_width,                                                             cell_height,
        new_cols,                                                               new_rows,
        (frame_buffer_width -| layout.origin_x *| 2) -| new_cols *| cell_width, (frame_buffer_height -| layout.origin_y *| 2) -| new_rows *| cell_height,
    });

    self.renderer.setViewport(frame_buffer_width, frame_buffer_height);

    self.selection = .empty; // clear selection on resize
    self.applyEffects(.of(.redraw));
}

fn pasteFromClipboard(self: *App) void {
    const text: []const u8 = self.window.getClipboard() orelse return;

    self.selection = .empty;
    self.driver.writePaste(text) catch |err| {
        log.err("pasteFromClipboard: writePaste failed: {}", .{err});
    };
    self.snapToLiveView();
}

/// Synchronizes wellbeing alerts and lock screen state with the UI overlay overlay.
fn syncWellbeingKit(self: *App, new_alert_fired: bool) void {
    const overlay = self.kit_overlay orelse return;
    const wb = self.wellbeing_state;

    // If the toast tracking the active wellbeing alert was dismissed or expired,
    // clear the underlying alert (unless a fresh alert replaced it this tick).
    if (self.wellbeing_toast_serial) |serial| {
        if (!overlay.hasToast(serial)) {
            self.wellbeing_toast_serial = null;
            if (!new_alert_fired and
                wb.current_alert.kind != .none and
                !(wb.input_locked and wb.option.lock_screen.enabled))
            {
                wb.dismissAlert();
            }
        }
    }

    const has_active_alert = wb.current_alert.kind != .none and wb.current_alert.remaining_s > 0;
    self.ascii_state.syncFocusPhase(
        wb.focus_state.phase,
        wb.option.enabled and wb.focus_state.option.on_break.contains(.animation),
        self.window_focused,
    );
    if (!has_active_alert or wb.input_locked) {
        self.ascii_state.reminder_active = false;
        self.ascii_state.alert_total_s = 0;
    } else if (new_alert_fired) {
        self.ascii_state.reminder_active = self.window_focused;
        self.ascii_state.alert_total_s = 0;
    }

    const overlay_mode = self.wellbeingOverlayMode();
    if (overlay_mode.showsLockSurface()) {
        if (self.wellbeing_toast_serial) |serial| {
            if (overlay.dismissToast(serial)) self.applyEffects(.of(.redraw));
            self.wellbeing_toast_serial = null;
        }
        const hud_layout: kit.lock_screen.Layout = if (overlay_mode.showsAscii()) .hud else .card;
        if (overlay_mode == .ascii_reminder) {
            if (self.ascii_state.break_overlay == .active) {
                const is_long = wb.focus_state.phase == .long_break;
                const title: []const u8 = if (is_long) "Long Rest Break" else "Short Rest Break";
                const tone: kit.lock_screen.Tone = if (wb.isFocusPausedByAlert() or wb.focus_state.paused) .warning else .healthy;
                const prompt_text = if (wb.current_alert.remaining_s > 0 and wb.current_alert.prompt.len > 0)
                    wb.current_alert.prompt
                else
                    "Step away from the screen and recharge.";
                const rem_s: u32 = @intCast((wb.focus_state.remaining_ms + 999) / 1000);
                const break_ms = if (is_long) wb.focus_state.option.long_break_ms else wb.focus_state.option.short_break_ms;
                const total_s: u32 = @intCast(@max(@as(u64, 1), break_ms / 1000));
                const steps_total = wb.focus_state.option.tasks_before_long_break;
                const steps_done = if (is_long) steps_total else wb.focus_state.tasks_in_cycle;
                if (overlay.syncLockScreen(.{
                    .tone = tone,
                    .layout = hud_layout,
                    .action = .dismiss,
                    .title = title,
                    .subtitle = "",
                    .prompt = prompt_text,
                    .remaining_s = rem_s,
                    .total_s = @max(total_s, rem_s),
                    .steps_total = steps_total,
                    .steps_done = steps_done,
                    .scrim_alpha = 0,
                })) self.applyEffects(.of(.redraw));
                return;
            }
            self.ascii_state.reminder_active = true;
            const title: []const u8, const tone: kit.lock_screen.Tone, const default_total_s: u32 = switch (wb.current_alert.kind) {
                .eyesight => .{ "Rest your eyes", .healthy, @intCast(@max(@as(u64, 1), wb.option.eyesight.duration_ms / 1000)) },
                .movement => .{ "Stretch and move", .healthy, @intCast(@max(@as(u64, 1), wb.option.movement.duration_ms / 1000)) },
                .healthy_break => .{ "Time for a healthy break", .healthy, 30 },
                .screen_limit => .{ "Screen limit reached", .critical, 20 },
                .none => return,
            };
            const rem_s = wb.current_alert.remaining_s;
            if (self.ascii_state.alert_total_s == 0 or rem_s > self.ascii_state.alert_total_s) {
                self.ascii_state.alert_total_s = @max(default_total_s, rem_s);
            }
            if (overlay.syncLockScreen(.{
                .tone = tone,
                .layout = hud_layout,
                .action = .dismiss,
                .title = title,
                .subtitle = "",
                .prompt = wb.current_alert.prompt,
                .remaining_s = rem_s,
                .total_s = self.ascii_state.alert_total_s,
                .steps_total = 0,
                .steps_done = 0,
                .scrim_alpha = 0,
            })) self.applyEffects(.of(.redraw));
            return;
        }
        self.ascii_state.reminder_active = false;
        self.ascii_state.alert_total_s = 0;

        const in_break = wb.focus_state.phase == .short_break or wb.focus_state.phase == .long_break;
        const is_paused = wb.isFocusPausedByAlert() or !in_break or wb.focus_state.paused;
        const tone: kit.lock_screen.Tone = if (is_paused) .warning else .healthy;
        const header_text: []const u8 = if (!in_break)
            "HEALTH REMINDER"
        else if (is_paused)
            "BREAK PAUSED"
        else
            "BREAK IN PROGRESS";
        const subtitle_text: []const u8 = if (wb.focus_state.phase == .task)
            "Focus paused for a health reminder."
        else if (!in_break)
            "Take a brief pause before continuing."
        else if (is_paused)
            "A health alert temporarily interrupted your break."
        else switch (wb.focus_state.phase) {
            .short_break => "Short Rest Break",
            .long_break => "Long Rest Break",
            else => "Rest & Recharge",
        };
        const prompt_text = if (wb.current_alert.remaining_s > 0 and wb.current_alert.prompt.len > 0)
            wb.current_alert.prompt
        else
            "Roll your shoulders backward and release tension in your neck.";
        const rem_s: u32 = if (wb.focus_state.phase == .short_break or wb.focus_state.phase == .long_break)
            @intCast((wb.focus_state.remaining_ms + 999) / 1000)
        else
            wb.current_alert.remaining_s;
        const total_s: u32 = if (wb.focus_state.phase == .short_break)
            @intCast(wb.focus_state.option.short_break_ms / 1000)
        else if (wb.focus_state.phase == .long_break)
            @intCast(wb.focus_state.option.long_break_ms / 1000)
        else
            30;
        const dim_byte: u8 = @intFromFloat(std.math.clamp(wb.option.lock_screen.dim_strength, 0.0, 1.0) * 255.0);
        if (overlay.syncLockScreen(.{
            .tone = tone,
            .layout = hud_layout,
            .action = .unlock,
            .title = header_text,
            .subtitle = subtitle_text,
            .prompt = prompt_text,
            .remaining_s = rem_s,
            .total_s = total_s,
            .steps_total = wb.focus_state.option.tasks_before_long_break,
            .steps_done = wb.focus_state.tasks_in_cycle,
            .scrim_alpha = dim_byte,
        })) self.applyEffects(.of(.redraw));
        return;
    }

    if (overlay.lockScreenShown()) {
        if (overlay.closeLockScreen()) self.applyEffects(.of(.redraw));
    }

    if (!wb.option.enabled) {
        if (overlay.hideWellbeingWidget()) self.applyEffects(.of(.redraw));
    } else if (overlay.wellbeingWidgetShown()) {
        if (overlay.syncWellbeingWidget(wellbeingWidgetSnapshot(wb))) self.applyEffects(.of(.redraw));
    }

    if (wb.current_alert.kind == .none) {
        if (self.wellbeing_toast_serial) |serial| {
            if (overlay.dismissToast(serial)) self.applyEffects(.of(.redraw));
            self.wellbeing_toast_serial = null;
        }
        return;
    }

    if (new_alert_fired or self.wellbeing_toast_serial == null) {
        if (self.wellbeing_toast_serial) |serial| {
            _ = overlay.dismissToast(serial);
            self.wellbeing_toast_serial = null;
        }
        if (!self.window_focused or !self.config.window.toast.enabled) return;
        const title: []const u8, const kind: kit.toast.Kind = switch (wb.current_alert.kind) {
            .eyesight => .{ "Rest your eyes", .success },
            .movement => .{ "Stretch and move", .success },
            .healthy_break => .{ "Time for a healthy break", .success },
            .screen_limit => .{ "Screen limit reached", .err },
            .none => return,
        };
        const duration_ms: u32 = if (wb.current_alert.remaining_s > 0)
            wb.current_alert.remaining_s *| 1000
        else
            self.config.window.toast.duration_ms;
        const tracked = overlay.pushTracked(.{
            .title = title,
            .description = wb.current_alert.prompt,
            .kind = kind,
            .duration_ms = @max(duration_ms, 1000),
        });
        self.wellbeing_toast_serial = tracked.serial;
        if (tracked.changed) self.applyEffects(.of(.redraw));
    }
}

fn wellbeingWidgetSnapshot(wb: *const wellbeing.Wellbeing) kit.wellbeing_widget.Snapshot {
    const timer = wb.timer();
    const view_now = wb.focus_state;
    const option = wb.option.focus;
    const phase: wellbeing.focus.Phase = switch (timer.run) {
        .waiting => switch (timer.phase) {
            .idle => .idle,
            .task => if (timer.tasks_in_cycle + 1 >= option.tasks_before_long_break) .long_break else .short_break,
            .short_break, .long_break => .task,
        },
        .running, .paused => timer.phase,
    };
    const duration_ms = view_now.getDuration(if (phase == .idle) .task else phase);
    const started = timer.phase != .idle and timer.run != .waiting;
    const left_ms = if (started) @min(view_now.remaining_ms, duration_ms) else duration_ms;
    const fraction: f32 = if (started and duration_ms > 0)
        1.0 - @as(f32, @floatFromInt(left_ms)) / @as(f32, @floatFromInt(duration_ms))
    else
        0.0;
    const seconds: u64 = switch (option.timer) {
        .countdown => left_ms / std.time.ms_per_s + @intFromBool(left_ms % std.time.ms_per_s != 0),
        .countup => (duration_ms - left_ms) / std.time.ms_per_s,
    };
    return .{
        .phase = switch (phase) {
            .idle => .idle,
            .task => .task,
            .short_break => .short_break,
            .long_break => .long_break,
        },
        .run = switch (timer.run) {
            .paused => .paused,
            .running => .running,
            .waiting => .waiting,
        },
        .fraction = fraction,
        .seconds = seconds,
        .tasks_in_cycle = timer.tasks_in_cycle,
        .tasks_before_long_break = option.tasks_before_long_break,
    };
}

/// Linux only: wakes the loop when another process saves the wellbeing
/// state, so a press in the wellbeing window shows here at once rather
/// than at the next once-a-second poll. Null elsewhere, while wellbeing is
/// disabled, or when the watch cannot start; the poll runs either way.
fn startWellbeingWatch(gpa: std.mem.Allocator, state: *const wellbeing.Wellbeing, default_state_dir: []const u8) ?*FileWatch {
    if (comptime builtin.os.tag != .linux) return null;
    if (!state.option.enabled) return null;
    const dir = state.stateDir(default_state_dir);
    return FileWatch.create(gpa, dir, state.option.privacy.state_filename, Platform.postWakeup) catch |err| {
        log.warn("not watching {s} for wellbeing changes ({t}); checking once a second", .{ dir, err });
        return null;
    };
}

/// Polls the shared wellbeing state (at most once a second, see
/// `Wellbeing.sync`), or reads it at once after the watch saw a save. A
/// failure is reported when it starts or changes, not on every retry, and
/// the return to working is reported too.
fn syncWellbeing(self: *App, utc_s: i64) void {
    const saved_elsewhere = if (self.wellbeing_watch) |watch| watch.takeChanged() else false;
    const mode: wellbeing.Wellbeing.SyncMode = if (saved_elsewhere) .changed else .poll;
    if (self.wellbeing_state.sync(self.io, self.cold.dirs.state, utc_s, mode)) |_| {
        if (self.wellbeing_sync_error != null) {
            log.info("wellbeing state in {s} is saved again", .{self.wellbeing_state.stateDir(self.cold.dirs.state)});
            self.notifySimple("Wellbeing data", "Saved again", .success);
        }
        self.wellbeing_sync_error = null;
    } else |err| {
        const changed = if (self.wellbeing_sync_error) |previous| previous != err else true;
        if (changed) self.reportWellbeingError("save", err);
        self.wellbeing_sync_error = err;
    }
}

/// Clears the wellbeing data and deletes its state file. Returns false and
/// reports the error when the file could not be deleted.
fn purgeWellbeingHistory(self: *App) bool {
    self.wellbeing_state.purgeHistory(self.io, self.cold.dirs.state, self.wallSeconds()) catch |err| {
        self.reportWellbeingError("delete", err);
        return false;
    };
    return true;
}

/// Wall-clock seconds since the epoch, for the wellbeing state file.
fn wallSeconds(self: *const App) i64 {
    return @intCast(std.Io.Clock.Timestamp.now(self.io, .real).raw.toSeconds());
}

/// Wall-clock milliseconds since the epoch, for the shared focus timer.
fn wallMs(self: *const App) i64 {
    return @intCast(std.Io.Clock.Timestamp.now(self.io, .real).raw.toMilliseconds());
}

/// Logs a failed write of the wellbeing state file and shows it as a toast,
/// so the user learns that their data was not written. The error name
/// comes first because the toast truncates long descriptions.
fn reportWellbeingError(
    self: *App,
    action: []const u8,
    err: wellbeing.Wellbeing.SyncError,
) void {
    const dir = self.wellbeing_state.stateDir(self.cold.dirs.state);
    log.err("cannot {s} wellbeing state in {s}: {t}", .{ action, dir, err });
    var title_buf: [64]u8 = undefined;
    const title = std.fmt.bufPrint(&title_buf, "Couldn't {s} wellbeing data", .{action}) catch "Wellbeing data error";
    var desc_buf: [256]u8 = undefined;
    const desc = std.fmt.bufPrint(&desc_buf, "{t} in {s}", .{ err, dir }) catch @errorName(err);
    self.notifySimple(title, desc, .err);
}

/// Pushes a toast notification when the window is focused and toasts are enabled.
pub fn pushFocusedToast(
    overlay: *KitOverlay,
    focused: bool,
    toast_cfg: @import("config/overlay.zig").Toast,
    title: []const u8,
    description: []const u8,
    kind: kit.toast.Kind,
) bool {
    if (!focused or !toast_cfg.enabled) return false;
    return overlay.push(.{
        .title = title,
        .description = description,
        .kind = kind,
        .duration_ms = toast_cfg.duration_ms,
    });
}

/// Pushes a concise toast notification into the UI overlay stack when focused.
fn notifySimple(self: *App, title: []const u8, description: []const u8, kind: kit.toast.Kind) void {
    const overlay = self.kit_overlay orelse return;
    if (pushFocusedToast(overlay, self.window_focused, self.config.window.toast, title, description, kind)) {
        self.applyEffects(.of(.redraw));
    }
}

fn showAlert(self: *App, kind: kit.alert.Kind, title: []const u8, description: []const u8) void {
    if (self.modal.deferOrClearBanner(self.allocator, self.window_focused, self.config.window.banner.enabled, kind, title, description)) {
        if (self.kit_overlay) |overlay| {
            if (overlay.showAlert(.{ .kind = kind, .title = title, .description = description })) {
                self.applyEffects(.of(.redraw));
            }
        }
    }
}

/// Surfaces a banner deferred while unfocused when this window gains focus.
fn applyPendingBanner(self: *App) void {
    const banner = self.modal.takeDeferredBanner(self.allocator, self.window_focused, self.config.window.banner.enabled) orelse return;
    if (self.kit_overlay) |overlay| {
        if (overlay.showAlert(banner.request())) {
            self.applyEffects(.of(.redraw));
        }
    }
}

/// Sets the font size in logical pixels, clamped to the configured bounds,
/// and reports the result in a toast.
fn setFontSize(self: *App, new_size: u32) void {
    const clamped_size: u32 = @max(self.config.font.min_size, @min(new_size, self.config.font.max_size));
    if (clamped_size == self.font_size) return;
    if (!self.rebuildFont(clamped_size, self.content_scale)) return;

    var toast_buf: [64]u8 = undefined;
    const toast_msg = std.fmt.bufPrint(&toast_buf, "Font: {d} ({d} px at {d}%, cell {d}x{d})", .{
        clamped_size,
        Freetype.FontConfig.pixelSize(clamped_size, self.content_scale),
        @as(u32, @intFromFloat(@round(self.content_scale * 100))),
        self.rasterizer.cell_width,
        self.rasterizer.cell_height,
    }) catch "Font size updated";
    self.notifySimple(toast_msg, "", .info);
}

/// True when `scale` is a strictly positive finite display scale factor.
pub fn isValidContentScale(scale: f32) bool {
    return std.math.isFinite(scale) and scale > 0;
}

/// The one place that reacts to a new display scale. Today it rebuilds the
/// terminal font at the same logical size; UI layout hooks in here too.
fn applyContentScale(self: *App, scale: f32) void {
    if (!isValidContentScale(scale) or scale == self.content_scale) return;
    log.info("display scale {d:.2} -> {d:.2}", .{ self.content_scale, scale });
    // On failure rebuildFont has logged why and the old font and scale stay.
    _ = self.rebuildFont(self.font_size, scale);
}

/// Recreates the rasterizer for `size` logical pixels at display `scale`,
/// clears the glyph atlas and recomputes the grid. Shared by font-size and
/// scale changes. Returns false, keeping the old font, if the new one
/// can't be created.
fn rebuildFont(self: *App, size: u32, scale: f32) bool {
    if (!isValidContentScale(scale)) return false;
    const font_config: Freetype.FontConfig = .{
        .faces = self.config.font.faces,
        .height = Freetype.FontConfig.pixelSize(size, scale),
    };
    // Initialize new rasterizer BEFORE deiniting old one (avoid dangling ptr on failure)
    const new_rasterizer = Rasterizer.init(self.allocator, font_config) catch |err| {
        log.err("rebuildFont: rasterizer.init failed: {}", .{err});
        return false;
    };
    self.rasterizer.deinit(self.allocator);
    self.rasterizer = new_rasterizer;
    self.renderer.setFontMetrics(self.rasterizer.metrics);

    // Invalidate atlas, all cached glyphs are wrong size now
    self.atlas.invalidate();
    if (self.kit_overlay) |overlay| overlay.glyphsLost(scale);

    // Invalidate frame builder cached generation
    self.frame_builder.last_generation = null;

    self.font_size = size;
    self.content_scale = scale;
    self.applyEffects(.of(.redraw));

    // Reset cached fb size to force handleResize to recompute rows/cols
    self.frame_buffer_size = .empty;

    const fb = self.window.framebufferSize(u16);
    self.handleResize(fb);
    return true;
}

pub fn reloadConfig(self: *App) void {
    // Built from the defaults, not on top of the current config, so a
    // setting removed from a file falls back to its default. The current
    // config stays valid until the swap below.
    var loaded = Loaded.load(self.allocator, self.io, self.cold.base_config, self.cold.home_dir, &.{
        .file(sagara.config.paths.system),
        .file(self.cold.config_path),
    }) catch |err| {
        var err_buf: [128]u8 = undefined;
        const err_msg = std.fmt.bufPrint(&err_buf, "Failed to apply: {}", .{err}) catch "Apply failed";
        self.showAlert(.err, "Config error", err_msg);
        return;
    };

    defer loaded.deinit(self.allocator);
    logConfigDiagnostics(self.allocator, &loaded);

    if (!loaded.found()) {
        self.notifySimple("Configuration", "No config file found", .default);
        return;
    }

    // A running session keeps its config when a file has errors (decision
    // P4); a config with only warnings applies, and the banner shows the
    // first warning after `self.config` is swapped so changes to `[banner]`
    // take effect immediately.
    if (loaded.firstError() != null) {
        if (Modal.configBanner(&loaded)) |*banner| {
            const req = banner.request();
            self.showAlert(req.kind, req.title, req.description);
        }
        return;
    }
    useBuiltinFonts(self.io, loaded.arena.allocator(), &loaded, self.cold.argv0) catch |err| switch (err) {
        error.OutOfMemory => {
            self.showAlert(.err, "Config error", "Out of memory");
            return;
        },
        error.BadExePath => {
            self.showAlert(.err, "Config error", "font.file is not set, and the executable path is not usable");
            return;
        },
        error.BuiltinFontMissing => {
            var buf: [128]u8 = undefined;
            const face = missingBuiltinFace(self.io, loaded.arena.allocator(), self.cold.argv0);
            log.err("no font: set `file` in [font]; missing {s}", .{face});
            const name = std.fs.path.basename(face);
            const msg = std.fmt.bufPrint(&buf, "{s} is missing; set `file` in [font]", .{name}) catch "the built-in face is missing; set `file` in [font]";
            self.showAlert(.err, "Config error", msg);
            return;
        },
    };
    if (!hasFontFile(loaded.config.font)) {
        self.showAlert(.err, "Config error", "font.file is not set");
        return;
    }
    const new_config = loaded.config;
    const faces_changed = !self.config.font.faces.eql(new_config.font.faces);
    const decorations_changed = new_config.window.decorations != self.config.window.decorations;
    const padding_changed = new_config.window.padding_x != self.config.window.padding_x or
        new_config.window.padding_y != self.config.window.padding_y;

    if (new_config.window.platform != self.config.window.platform) {
        log.info("window.platform takes effect on the next start", .{});
    }

    // Freeing the old arena leaves the rasterizer with a dangling font path:
    // FreeType keeps the path pointer in its stream (src/base/ftsystem.c:252)
    // but never reads it after opening the file, so this is safe. A new
    // rasterizer (font size change below) gets the new path.
    const widget_default_visible_changed = self.config.window.wellbeing_widget.default_visible != new_config.window.wellbeing_widget.default_visible;
    self.cold.config_arena.deinit();
    self.cold.config_arena = loaded.takeArena();
    self.config = new_config;

    // Live update renderer background color, alpha, and terminal theme
    const resolved_theme = self.config.resolvedTheme();
    self.background_color = resolved_theme.background.toNormalizedRgba(
        self.config.window.effectiveBackgroundAlpha(self.window_focused),
    );
    self.renderer.setSelectionOption(view_options.selection(self.config.selection));
    self.renderer.setScrollbarOption(view_options.scrollbar(self.config.scrollbar));
    self.renderer.setCursorOption(view_options.cursor(self.config.cursor));
    self.pacing.setBlinkPeriods(
        self.config.cursor.blink_interval_ms,
        self.config.cursor.rapid_blink_interval_ms,
    );
    self.updateScrollbarHover();
    if (self.kit_overlay) |overlay| {
        overlay.configure(.fromConfig(self.config.ui, self.config.window));
        if (!self.config.window.banner.enabled) {
            self.modal.clearBanner(self.allocator);
            if (overlay.dismissAlert()) self.applyEffects(.of(.redraw));
        } else if (Modal.configBanner(&loaded)) |*banner| {
            const req = banner.request();
            self.showAlert(req.kind, req.title, req.description);
        } else {
            self.modal.clearBanner(self.allocator);
            if (overlay.dismissAlert()) self.applyEffects(.of(.redraw));
        }
    } else if (!self.config.window.banner.enabled or Modal.configBanner(&loaded) == null) {
        self.modal.clearBanner(self.allocator);
    }
    self.reconcilePendingClipboard();
    self.syncWindowEffects();
    self.renderer.setModalBlur(self.config.window.modal.blur, self.config.window.modal.blur_radius);
    self.tickPointerIdle(0);
    self.driver.setTheme(resolved_theme);
    self.updateWindowTitle();
    if (decorations_changed) {
        self.window.setDecorations(self.config.window.decorations);
        self.onDecorationMode(self.window.decorationMode());
    }
    self.frame_builder.last_generation = null;
    self.applyEffects(.of(.renderer_dirty));

    self.frame_builder.dim_alpha = alphaByte(self.config.window.dim_alpha);
    const decoration_option = view_options.decoration(&self.config);
    self.frame_builder.decoration = decoration_option;
    self.renderer.setDecoration(decoration_option, self.rasterizer.metrics);

    // A size change rebuilds the rasterizer with the new faces; a face
    // change at the same size needs its own rebuild.
    const size_before = self.font_size;
    if (self.config.font.size != self.font_size) {
        self.setFontSize(self.config.font.size);
    }
    if (faces_changed and self.font_size == size_before and !self.rebuildFont(self.font_size, self.content_scale)) {
        self.showAlert(.err, "Config error", "the new font could not be loaded; the previous one stays");
    }
    if (padding_changed) {
        self.frame_buffer_size = .empty;
        self.handleResize(self.window.framebufferSize(u16));
    }

    self.wellbeing_state.applyOption(self.config.wellbeing);
    if (self.ascii_frames) |*frames| frames.deinit(self.allocator);
    self.ascii_frames = loadAsciiFrames(self.allocator, self.io, self.config.window.wellbeing_ascii.file);
    if (self.kit_overlay) |overlay| {
        if (widget_default_visible_changed) {
            if (self.config.window.wellbeing_widget.default_visible and self.wellbeing_state.option.enabled) {
                if (!overlay.wellbeingWidgetShown()) _ = overlay.toggleWellbeingWidget();
            } else {
                _ = overlay.hideWellbeingWidget();
            }
        }
        self.syncWellbeingKit(false);
    }
    // The state directory, file name or `enabled` may have changed.
    if (self.wellbeing_watch) |watch| watch.destroy(self.allocator);
    self.wellbeing_watch = startWellbeingWatch(self.allocator, self.wellbeing_state, self.cold.dirs.state);
    // The keys accept only ASCII, so this fails only on a broken invariant;
    // keep the previous classifier then rather than lose word selection.
    if (unicode.Classifier.init(self.config.selection.classifier)) |classifier| {
        self.word_classifier = classifier;
    } else |err| {
        log.err("word characters not applied: {}", .{err});
    }

    self.applyEffects(.of(.redraw));
    self.notifySimple("Configuration", "Configuration reloaded", .info);
}

fn handleAction(self: *App, action: sagara.input.Action) void {
    switch (action) {
        .paste_clipboard => self.pasteFromClipboard(),
        .copy_selection => {
            if (self.selection.phase != .none) {
                self.copySelectionToClipboard();
                self.selection = .empty;
                self.applyEffects(.of(.redraw));
            }
        },
        .scroll_up => {
            self.sendViewportInput(.{
                .viewport_scroll = .{ .lines = -@as(i32, @intCast(self.config.scroll.lines)) },
            });
            self.applyEffects(.of(.redraw));
        },
        .scroll_down => {
            self.sendViewportInput(.{
                .viewport_scroll = .{ .lines = @as(i32, @intCast(self.config.scroll.lines)) },
            });
            self.applyEffects(.of(.redraw));
        },
        .increase_font_size => {
            const base = if (self.font_size_pending != 0) self.font_size_pending else self.font_size;
            const target = base +| self.config.font.size_step;
            self.font_size_pending = @min(target, self.config.font.max_size);
        },
        .decrease_font_size => {
            const base = if (self.font_size_pending != 0) self.font_size_pending else self.font_size;
            const target = base -| self.config.font.size_step;
            self.font_size_pending = @max(target, self.config.font.min_size);
        },
        .reset_font_size => {
            self.font_size_pending = self.config.font.size;
        },
        .new_window => self.openNewWindow(),
        .quit => self.requestQuit(),
        .focus_toggle => {
            self.wellbeing_state.toggleFocus(self.wallMs());
            self.ringBell();
            self.syncWellbeingKit(false);
        },
        .focus_reset => {
            self.wellbeing_state.resetFocus(self.wallMs());
            self.syncWellbeingKit(false);
        },
        .focus_skip => {
            self.wellbeing_state.skipFocus(self.wallMs());
            self.ringBell();
            self.syncWellbeingKit(false);
        },
        .focus_toggle_phase_end => {
            self.wellbeing_state.toggleFocusPhaseEnd();
        },
        .wellbeing_dashboard => if (self.wellbeing_state.option.enabled) {
            self.openToolWindow("wellbeing", "wellbeing dashboard");
        },
        .wellbeing_widget => if (self.wellbeing_state.option.enabled) {
            if (self.kit_overlay) |overlay| {
                if (overlay.toggleWellbeingWidget()) self.applyEffects(.of(.redraw));
                self.syncWellbeingKit(false);
            }
        },
        .wellbeing_clear => {
            if (self.purgeWellbeingHistory()) {
                self.wellbeing_state.current_alert = .{
                    .kind = .healthy_break,
                    .prompt = "Wellbeing history cleared.",
                    .remaining_s = 10,
                };
                self.syncWellbeingKit(true);
            }
        },
        .wellbeing_dismiss => {
            self.wellbeing_state.dismissAlert();
            self.wellbeing_toast_serial = null;
            if (self.kit_overlay) |overlay| {
                _ = overlay.dismissAll();
                _ = overlay.dismissAlert();
                _ = overlay.dialogInput(.dismiss);
            }
            self.applyEffects(.of(.redraw));
            self.syncWellbeingKit(false);
        },
        .toast_dismiss => {
            if (self.kit_overlay != null and self.kit_overlay.?.dismissOldest()) {
                self.applyEffects(.of(.redraw));
                self.syncWellbeingKit(false);
            } else if (self.wellbeing_state.current_alert.kind != .none) {
                self.wellbeing_state.dismissAlert();
                self.applyEffects(.of(.redraw));
                self.syncWellbeingKit(false);
            } else if (self.kit_overlay != null and self.kit_overlay.?.dismissAlert()) {
                self.applyEffects(.of(.redraw));
            }
        },
        .toast_activate => {
            const dismissed = self.kit_overlay != null and self.kit_overlay.?.dismissOldest();
            if (self.wellbeing_state.current_alert.kind != .none) {
                self.wellbeing_state.skipFocus(self.wallMs());
                self.ringBell();
                self.applyEffects(.of(.redraw));
                self.syncWellbeingKit(false);
            } else if (dismissed) {
                self.applyEffects(.of(.redraw));
            }
        },
        .reload_config => self.reloadConfig(),
        .open_settings => self.openToolWindow("settings", "settings window"),
        .send_to_pty => |seq| {
            self.driver.sendBytes(seq) catch |err| {
                log.err("handleAction: send to pty write failed: {}", .{err});
            };
        },
    }
}

fn resolveExe(self: *const App, buf: *[std.fs.max_path_bytes]u8, label: []const u8) []const u8 {
    // Linux reads /proc/self/exe here, which works whatever PATH and
    // the working directory have become since sagara started.
    const len = std.process.executablePath(self.io, buf) catch |err| {
        log.warn("{s}: executable path unavailable ({}), using argv[0]", .{ label, err });
        return self.cold.argv0;
    };
    return buf[0..len];
}

/// Starts a tool window (`sagara <subcommand>`) as a separate process. A second
/// start hits the tool's lock and exits; `reapDetached` collects it.
fn openToolWindow(self: *App, subcommand: []const u8, label: []const u8) void {
    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const exe = self.resolveExe(&exe_buf, label);
    const child = process.spawnDetached(self.io, &.{ exe, subcommand }, .inherit) catch |err| {
        log.err("{s}: cannot start {s}: {}", .{ label, exe, err });
        return;
    };
    process.reapDetached(child, label);
}

/// Starts another sagara as a separate process in the shell's working
/// directory. The new window does not depend on this one: it has its
/// own process group and null stdio, and outlives this process. A
/// failure is logged and this window carries on.
fn openNewWindow(self: *App) void {
    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const exe = self.resolveExe(&exe_buf, "new window");

    // chdir follows the /proc/<pid>/cwd link to wherever the shell is.
    var cwd_buf: [32]u8 = undefined;
    const pid = self.driver.getPid();
    const shell_cwd: ?[]const u8 = if (pid > 0)
        std.fmt.bufPrint(&cwd_buf, "/proc/{d}/cwd", .{pid}) catch null
    else
        null;

    const child = process.spawnDetached(self.io, &.{exe}, if (shell_cwd) |path| .{ .path = path } else .inherit) catch |err| retry: {
        if (shell_cwd == null) break :retry err;
        log.warn("new window: cannot start in the shell's directory ({}), retrying here", .{err});
        break :retry process.spawnDetached(self.io, &.{exe}, .inherit);
    } catch |err| {
        log.err("new window: cannot start {s}: {}", .{ exe, err });
        return;
    };

    process.reapDetached(child, "new window");
}

/// Returns the terminal view to the live position after input is written to
/// the PTY.
///
/// When the active buffer is the primary screen buffer and its viewport is
/// scrolled back, the viewport is reset to the live position and the current
/// selection is cleared. A redraw is always requested because PTY input may
/// produce terminal output that changes the displayed state.
fn snapToLiveView(self: *App) void {
    const frame = self.driver.getFrame();
    if (!frame.is_alternate and frame.viewport_offset > 0) {
        self.selection = .empty;
        self.sendViewportInput(.{ .set_viewport_offset = 0 });
    }

    self.applyEffects(.of(.redraw));
}

/// Whether the config names a font. The built-in defaults don't: Sagara has no
/// bundled font yet (#20).
fn hasFontFile(font: Config.Font) bool {
    return font.faces.regular[0] != 0;
}

/// Points faces the config left unset at the faces installed next to
/// this executable. A key the config set, including `none`, stays.
fn useBuiltinFonts(io: std.Io, arena: std.mem.Allocator, loaded: *sagara.config.Loaded, argv0: []const u8) !void {
    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const exe: []const u8 = if (std.process.executablePath(io, &exe_buf)) |len|
        exe_buf[0..len]
    else |_|
        argv0;
    try sagara.config.builtin_font.apply(io, arena, loaded, exe);
}

/// The UI overlay for a window at display `scale`, with the UI font installed
/// next to this executable, or null with an error log when it cannot be set
/// up. Needs a current GL context.
fn createKit(gpa: std.mem.Allocator, io: std.Io, argv0: []const u8, scale: f32, terminal_face: [*:0]const u8) ?*KitOverlay {
    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const exe: []const u8 = if (std.process.executablePath(io, &exe_buf)) |len|
        exe_buf[0..len]
    else |_|
        argv0;
    return createKitFrom(gpa, exe, scale, terminal_face) catch |err| {
        log.err("cannot initialize the UI overlay ({t}); overlays are disabled", .{err});
        return null;
    };
}

fn createKitFrom(gpa: std.mem.Allocator, exe: []const u8, scale: f32, terminal_face: [*:0]const u8) !*KitOverlay {
    const names = sagara.config.font_files;
    const dir = try names.fontDir(gpa, exe);
    defer gpa.free(dir);
    // FreeType opens the files in `create`; the paths are not kept.
    const regular = try std.fs.path.joinZ(gpa, &.{ dir, names.ui_regular_name });
    defer gpa.free(regular);
    const medium = try std.fs.path.joinZ(gpa, &.{ dir, names.ui_medium_name });
    defer gpa.free(medium);
    const semibold = try std.fs.path.joinZ(gpa, &.{ dir, names.ui_semibold_name });
    defer gpa.free(semibold);
    return try KitOverlay.create(gpa, .{
        .regular = regular,
        .medium = medium,
        .semibold = semibold,
        // The face the terminal started with; a later `[font] file`
        // change does not reach the overlay.
        .fallback = if (terminal_face[0] != 0) terminal_face else null,
    }, scale);
}

/// The shipped regular face this process would load, or its file name when
/// the executable path cannot be resolved.
fn missingBuiltinFace(io: std.Io, allocator: std.mem.Allocator, argv0: []const u8) []const u8 {
    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const exe: []const u8 = if (std.process.executablePath(io, &exe_buf)) |len|
        exe_buf[0..len]
    else |_|
        argv0;
    return sagara.config.builtin_font.regularPath(allocator, exe) catch sagara.config.font_files.regular_name;
}

/// Logs every config problem in full: the banner shows only the first one,
/// and cuts long messages.
fn logConfigDiagnostics(gpa: std.mem.Allocator, loaded: *const Loaded) void {
    const counts = loaded.counts();
    if (counts.errors == 0 and counts.warnings == 0) return;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    loaded.writeDiagnostics(&out.writer, .{}) catch {
        log.warn("config: {d} errors and {d} warnings, out of memory listing them", .{ counts.errors, counts.warnings });
        return;
    };
    const text = std.mem.trimEnd(u8, out.written(), "\n");
    if (counts.errors > 0) log.err("config problems:\n{s}", .{text}) else log.warn("config warnings:\n{s}", .{text});
}

/// Requests closing the terminal window, opening the quit confirmation modal
/// when `on_close` asks for it.
pub fn requestQuit(self: *App) void {
    const ask = switch (self.config.window.on_close) {
        .ask => true,
        .ask_if_running => self.programRunning(),
        .close => false,
    };
    const overlay = self.kit_overlay orelse {
        self.confirmQuit();
        return;
    };
    if (!ask or self.modal.phase == .quit_confirm) {
        self.confirmQuit();
        return;
    }
    if (self.modal.phase == .clipboard_ask) {
        // Window close takes precedence over an open clipboard prompt.
        _ = overlay.dialogInput(.dismiss);
        self.modal.phase = .none;
        denyPendingClipboard(self.modal.takePendingClipboard(), &self.driver);
    }
    self.window.setShouldClose(false);
    // The body names the program that closing would end, and says
    // nothing of one when `ask` asks at an idle shell.
    var name_buf: [32]u8 = undefined;
    const running = switch (self.config.window.on_close) {
        .close => false,
        // `ask` above was true, so `programRunning` already was.
        .ask_if_running => true,
        .ask => self.programRunning(),
    };
    const program = if (running) self.foregroundProgram(&name_buf) else null;
    var body_buf: [kit.alert_dialog.body_capacity]u8 = undefined;
    if (overlay.openDialog(Modal.quitDialogRequest(
        self.config.window.alert_dialog.icon,
        self.config.window.alert_dialog.default_focus,
        running,
        program,
        &body_buf,
    ))) {
        self.modal.phase = .quit_confirm;
        self.showPointer();
        self.updatePointerShape(false);
    }
    self.applyEffects(.of(.redraw));
}

/// The name of the program in the terminal's foreground, in `buf`, or
/// null when that is the shell, cannot be read, or is not printable ASCII.
fn foregroundProgram(self: *const App, buf: []u8) ?[]const u8 {
    const group = sagara.termio.pty.foregroundGroup(self.driver.getMasterFd()) orelse return null;
    if (group == self.driver.getPid()) return null;
    const name = sagara.termio.pty.foregroundCommForGroup(group, buf) orelse return null;
    for (name) |byte| if (byte < 0x20 or byte > 0x7e) return null;
    return name;
}

/// Applies an outcome of the overlay's dialog across quit and clipboard prompts.
fn applyDialogOutcome(self: *App, outcome: kit.alert_dialog.Outcome) void {
    if (outcome == .quiet) return;
    self.applyEffects(.of(.redraw));
    switch (self.modal.resolveDialogOutcome(outcome, self.dialogTakesInput())) {
        .none => {},
        .confirm_quit => self.confirmQuit(),
        .recheck_clipboard => self.maybeOpenClipboardDialog(),
        .allow_clipboard => |pending| {
            allowPendingClipboard(self.allocator, pending, self.modal.clipboard_buf, &self.window, &self.driver);
            self.handleClipboard();
        },
        .deny_clipboard => |pending| {
            denyPendingClipboard(pending, &self.driver);
            self.handleClipboard();
        },
    }
}

fn dialogTakesInput(self: *const App) bool {
    const overlay = self.kit_overlay orelse return false;
    return overlay.dialogTakesInput();
}

/// Whether a program other than the shell is in the terminal's foreground.
/// When that can't be read, true: better to ask once too often.
fn programRunning(self: *const App) bool {
    const group = sagara.termio.pty.foregroundGroup(self.driver.getMasterFd()) orelse return true;
    return group != self.driver.getPid();
}

/// Marks the quit prompt as confirmed and signals the window to close on the next event loop iteration.
fn confirmQuit(self: *App) void {
    self.modal.confirmQuit();
    self.window.setShouldClose(true);
}

fn hasModalOverlay(self: *const App) bool {
    if (self.wellbeing_state.input_locked) return true;
    if (self.kit_overlay) |overlay| return overlay.hasScrim();
    return false;
}

fn unlockLockScreen(self: *App) void {
    self.wellbeing_state.skipFocus(self.wallMs());
    self.ringBell();
    self.syncWellbeingKit(false);
    self.maybeOpenClipboardDialog();
    self.applyEffects(.of(.redraw));
}

fn dismissWellbeingOverlay(self: *App) void {
    if (self.wellbeing_state.input_locked) {
        self.unlockLockScreen();
        return;
    }
    if (self.ascii_state.break_overlay == .active) {
        self.ascii_state.break_overlay = .dismissed;
    }
    self.ascii_state.reminder_active = false;
    self.ascii_state.alert_total_s = 0;
    self.wellbeing_state.dismissAlert();
    self.syncWellbeingKit(false);
    self.maybeOpenClipboardDialog();
    self.applyEffects(.initMany(&.{ .redraw, .renderer_dirty }));
}

/// Routes physical key events to active UI modals, overlays, and application keybindings.
/// Returns true when the event was consumed by the UI layer, signaling the input callback
/// to bypass terminal key encoding and suppress trailing text input callbacks.
fn routeKeyToUi(self: *App, maybe_key: ?sagara.input.Key, mods: sagara.input.Modifiers) bool {
    const k = maybe_key orelse return false;

    if (self.dialogTakesInput()) {
        self.handleDialogKey(k, mods);
        return true;
    }

    if (self.wellbeing_state.input_locked) {
        self.handleLockScreenKey(k, mods);
        return true;
    }

    if (self.kit_overlay) |overlay| {
        if (overlay.lockScreenTakesInput()) {
            if (!k.isModifier()) self.dismissWellbeingOverlay();
            return true;
        }
    }

    if (sagara.input.matchBinding(self.config.keymap, k, mods)) |act| {
        self.handleAction(act);
        return true;
    }

    return false;
}

fn handleLockScreenKey(self: *App, k: sagara.input.Key, mods: sagara.input.Modifiers) void {
    // Ctrl+Shift+D is the emergency unlock shortcut alongside unlock keybindings.
    const ctrl_shift_d = mods.ctrl and mods.shift and !mods.alt and !mods.super and k == .d;
    const is_unlock_binding = if (sagara.input.matchBinding(self.config.keymap, k, mods)) |act| switch (act) {
        .focus_skip, .wellbeing_dismiss, .toast_dismiss, .toast_activate => true,
        else => false,
    } else false;
    if (ctrl_shift_d or is_unlock_binding) {
        self.unlockLockScreen();
        return;
    }

    const overlay = self.kit_overlay orelse return;
    if (!overlay.lockScreenTakesInput() or mods.ctrl or mods.alt or mods.super) return;
    const event: kit.lock_screen.Event = switch (k) {
        .tab => .focus,
        .enter, .kp_enter, .space => .activate,
        else => return,
    };
    switch (overlay.lockScreenInput(event)) {
        .quiet => {},
        .redraw => self.applyEffects(.of(.redraw)),
        .unlocked => self.unlockLockScreen(),
    }
}

fn handleDialogKey(self: *App, k: sagara.input.Key, mods: sagara.input.Modifiers) void {
    const overlay = self.kit_overlay orelse {
        if (self.modal.phase == .quit_confirm) self.confirmQuit();
        return;
    };
    if (self.modal.dialogKeyEvent(k, mods)) |ev| self.applyDialogOutcome(overlay.dialogInput(ev));
}

fn onText(self: *App, codepoint: u21) void {
    if (self.modal.skip_next_char) {
        self.modal.skip_next_char = false;
        return;
    }
    if (self.dialogTakesInput() or self.wellbeing_state.input_locked) return;
    self.wellbeing_state.recordActivity();
    self.selection = .empty;
    self.applyEffects(.of(.redraw));

    if (codepoint == 0) return;

    var buf: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(codepoint, &buf) catch return;
    if (len > 0) {
        self.hidePointerOnTyping();
        const seq = if (latency_trace.enabled) self.latencyBeginSend() else {};
        self.driver.sendBytes(buf[0..len]) catch |err| {
            log.err("charCallback: driver sendBytes failed: {}", .{err});
            return;
        };
        if (latency_trace.enabled) self.latencyQueued(seq);
        self.snapToLiveView();
    }
}

fn onKey(self: *App, event: PlatformKeyEvent) void {
    // Every key event carries the modifiers held at that moment, including
    // modifier releases. Keep our own copy for the link tooltip and repaint
    // when it changes.
    self.applyEffects(self.pointer.updateMods(event));
    if (event.action == .release) return;
    const pressed_at = if (latency_trace.enabled) latency_trace.now(self.io) else {};
    self.wellbeing_state.recordActivity();

    // The backend drops keys Sagara has no name for, so this is always present.
    const maybe_key: ?input.Key = event.key;
    const key_mods = event.mods;

    if (self.routeKeyToUi(maybe_key, key_mods)) {
        self.modal.skip_next_char = true;
        return;
    }
    self.modal.skip_next_char = false;

    // A bare modifier keeps the selection, since it may start a
    // combination such as Ctrl+Shift+C.
    if (maybe_key == null or !maybe_key.?.isModifier()) {
        self.selection = .empty;
        self.applyEffects(.of(.redraw));
        if (maybe_key != null) self.hidePointerOnTyping();
        // Its bytes may come from here or from the char callback.
        if (latency_trace.enabled) self.latency.?.keyPressed(pressed_at);
    }

    // Terminal key encoding
    const driver_modes = self.driver.getModes();
    const key_modes: input.encode.Modes = .{
        .modify_other_keys = driver_modes.modify_other_keys,
        .cursor_keys = driver_modes.cursor_keys,
        .keypad_app = driver_modes.keypad_app,
        .eight_bit_controls = driver_modes.eight_bit_controls,
    };

    var buf: [input.encode.max_len]u8 = undefined;
    // A key Sagara has no name for sends nothing by itself.
    const bytes = if (maybe_key) |k| input.encode.encode(k, key_mods, key_modes, &buf) else "";
    if (bytes.len > 0) {
        // The key went out encoded, so its character must not follow
        // (Shift+letter under modifyOtherKeys 2). The next key event
        // clears the flag if no character comes.
        self.modal.skip_next_char = true;
        const seq = if (latency_trace.enabled) self.latencyBeginSend() else {};
        self.driver.sendBytes(bytes) catch |err| {
            log.err("keyCallback: driver sendBytes failed: {}", .{err});
            return;
        };
        if (latency_trace.enabled) self.latencyQueued(seq);
        self.snapToLiveView();
    }
}

fn mouseCellPos(self: *App, xpos: f32, ypos: f32, grid_cols: u16, grid_rows: u16) struct { u16, u16 } {
    return Pointer.cellPosAt(
        xpos,
        ypos,
        self.grid_origin[0],
        self.grid_origin[1],
        self.rasterizer.cell_width,
        self.rasterizer.cell_height,
        grid_cols,
        grid_rows,
    );
}

/// Applies or answers the pending OSC 52 request.
fn handleClipboard(self: *App) void {
    if (self.modal.pending_clipboard != .none) return;
    const request = self.driver.takeClipboard(self.modal.clipboardPayloadBuf()) orelse return;
    const policy = Modal.effectiveClipboardPolicy(self.config.clipboard, self.modal.clipboard_session);
    switch (Modal.clipboardAction(policy, request)) {
        .ignore => log.debug("OSC 52: ignored {t}", .{request}),
        .set => |targets| applyClipboardWrite(targets, request.write.data, &self.window, self.modal.clipboard_buf),
        .reply_selection => |targets| applyClipboardRead(self.allocator, targets, request.read.control_format, &self.window, &self.driver),
        .reply_empty => {
            const read = request.read;
            sendEmptyReply(&self.driver, read.control_format, if (read.targets.clipboard) 'c' else 'p');
        },
        .ask_write => |targets| {
            // Reject NUL-containing writes before prompting.
            if (std.mem.indexOfScalar(u8, request.write.data, 0) != null) {
                log.warn("OSC 52: ignored a {d}-byte write that contains a NUL byte", .{request.write.data.len});
                return;
            }
            self.modal.pending_clipboard = .{
                .write = .{ .targets = targets, .len = @intCast(request.write.data.len) },
            };
            self.maybeOpenClipboardDialog();
        },
        .ask_read => |targets| {
            self.modal.pending_clipboard = .{
                .read = .{ .targets = targets, .control_format = request.read.control_format },
            };
            self.maybeOpenClipboardDialog();
        },
    }
}

fn maybeOpenClipboardDialog(self: *App) void {
    if (!self.modal.canOpenClipboardDialog(self.window_focused, self.wellbeing_state.input_locked)) return;
    const overlay = self.kit_overlay orelse {
        denyPendingClipboard(self.modal.takePendingClipboard(), &self.driver);
        return;
    };
    var name_buf: [32]u8 = undefined;
    const program = self.foregroundProgram(&name_buf);
    var body_buf: [kit.alert_dialog.body_capacity]u8 = undefined;
    const req = Modal.clipboardAskDialogRequest(
        self.modal.pending_clipboard,
        self.config.window.alert_dialog.icon,
        program,
        &body_buf,
    );
    if (overlay.openDialog(req)) {
        self.modal.phase = .clipboard_ask;
        self.showPointer();
        self.updatePointerShape(false);
        self.applyEffects(.of(.redraw));
    }
}

/// Executes an approved OSC 52 pending clipboard request against `window` and `driver`.
pub fn allowPendingClipboard(
    gpa: std.mem.Allocator,
    req: Modal.PendingClipboard,
    buf: *[Modal.max_clipboard_bytes + 1]u8,
    window: *Window,
    driver: *Driver,
) void {
    switch (req) {
        .none => {},
        .write => |w| applyClipboardWrite(w.targets, buf[0..w.len], window, buf),
        .read => |r| applyClipboardRead(gpa, r.targets, r.control_format, window, driver),
    }
}

/// Denies a pending OSC 52 clipboard request, replying empty on reads so waiting programs do not hang.
pub fn denyPendingClipboard(req: Modal.PendingClipboard, driver: *Driver) void {
    switch (req) {
        .none => {},
        .write => log.debug("OSC 52: user denied write", .{}),
        .read => |r| sendEmptyReply(driver, r.control_format, if (r.targets.clipboard) 'c' else 'p'),
    }
}

fn reconcilePendingClipboard(self: *App) void {
    switch (self.modal.reconcilePendingClipboard(self.config.clipboard)) {
        .none => {},
        .allow => |res| {
            if (res.dismiss_dialog) {
                if (self.kit_overlay) |overlay| _ = overlay.dialogInput(.dismiss);
            }
            allowPendingClipboard(self.allocator, res.pending, self.modal.clipboard_buf, &self.window, &self.driver);
            self.applyEffects(.of(.redraw));
            self.handleClipboard();
        },
        .deny => |res| {
            if (res.dismiss_dialog) {
                if (self.kit_overlay) |overlay| _ = overlay.dialogInput(.dismiss);
            }
            denyPendingClipboard(res.pending, &self.driver);
            self.applyEffects(.of(.redraw));
            self.handleClipboard();
        },
    }
}

fn applyClipboardWrite(
    targets: sagara.terminal.term.Clipboard.Targets,
    data: []const u8,
    window: *Window,
    buf: *[Modal.max_clipboard_bytes + 1]u8,
) void {
    // GLFW takes a NUL-terminated string: refuse rather than cut.
    if (std.mem.indexOfScalar(u8, data, 0) != null) {
        log.warn("OSC 52: ignored a {d}-byte write that contains a NUL byte", .{data.len});
        return;
    }
    buf[data.len] = 0;
    const text = buf[0..data.len :0];
    if (targets.clipboard) window.setClipboard(text);
    if (targets.primary) _ = window.setPrimarySelection(text);
}

fn applyClipboardRead(
    gpa: std.mem.Allocator,
    targets: sagara.terminal.term.Clipboard.Targets,
    format: sagara.terminal.term.ControlFormat,
    window: *Window,
    driver: *Driver,
) void {
    var selection: u8 = 'c';
    var text: ?[:0]const u8 = null;
    if (targets.clipboard) text = window.getClipboard();
    if (text == null and targets.primary) {
        selection = 'p';
        text = window.getPrimarySelection();
    }
    const content = text orelse "";
    if (content.len > Modal.max_clipboard_bytes) {
        log.warn("OSC 52: the selection ({d} bytes) is over the {d}-byte limit; sent an empty reply", .{ content.len, Modal.max_clipboard_bytes });
        return sendEmptyReply(driver, format, selection);
    }
    const reply = gpa.alloc(u8, Modal.readReplyLen(format, content.len)) catch {
        log.err("OSC 52: out of memory for a {d}-byte reply; sent an empty reply", .{content.len});
        return sendEmptyReply(driver, format, selection);
    };
    defer gpa.free(reply);
    driver.sendReply(Modal.writeReadReply(reply, format, selection, content)) catch |err|
        log.err("OSC 52: cannot send the reply: {}", .{err});
}

/// Applies or answers one OSC 52 request synchronously (ADR 0006). A write's
/// data lives in `buf`, which has room for the NUL GLFW needs. Main thread only.
pub fn serveClipboard(
    gpa: std.mem.Allocator,
    policy: Config.Clipboard,
    request: sagara.driver.ClipboardRequest,
    window: *Window,
    driver: *Driver,
    buf: *[Modal.max_clipboard_bytes + 1]u8,
) void {
    switch (Modal.clipboardAction(policy, request)) {
        .ignore, .ask_write => log.debug("OSC 52: ignored {t}", .{request}),
        .set => |targets| applyClipboardWrite(targets, request.write.data, window, buf),
        .reply_selection => |targets| applyClipboardRead(gpa, targets, request.read.control_format, window, driver),
        .reply_empty, .ask_read => {
            const read = request.read;
            sendEmptyReply(driver, read.control_format, if (read.targets.clipboard) 'c' else 'p');
        },
    }
}

fn sendEmptyReply(driver: *Driver, format: sagara.terminal.term.ControlFormat, selection: u8) void {
    var buf: [16]u8 = undefined;
    const reply = Modal.writeReadReply(buf[0..Modal.readReplyLen(format, 0)], format, selection, "");
    driver.sendBytes(reply) catch |err| log.err("OSC 52: cannot send the empty reply: {}", .{err});
}

fn copySelectionToClipboard(self: *App) void {
    var buf: [max_copy_size]u8 = undefined;
    const len = self.driver.copySelectionText(self.selection, &buf);
    if (len == 0) return;
    buf[len] = 0; // null-terminate for the platform
    self.window.setClipboard(buf[0..len :0]);
}

/// Opens the link menu for the cell under the pointer. Returns false when the
/// cell has no link or the URI cannot be resolved.
fn openLinkMenuAt(self: *App, frame: *const FrameType, row: u16, col: u16, x: f32, y: f32) bool {
    if (!sagara.hyperlink.menuEnabled(self.config.hyperlink)) return false;
    const link_id = frame.styleOf(frame.cellAt(row, col)).linkId();
    var uri_buf: [UrlTable.max_len]u8 = undefined;
    var maybe_uri: ?[]const u8 = frame.hyperlink(link_id);
    if (maybe_uri == null) {
        const n = self.driver.copyLink(link_id, &uri_buf);
        if (n > 0) maybe_uri = uri_buf[0..n];
    }
    if (maybe_uri) |uri| {
        if (self.kit_overlay) |overlay| {
            overlay.openLinkMenu(uri, x, y);
            self.applyEffects(.of(.redraw));
            return true;
        }
    }
    return false;
}

/// Copies a pty-controlled URI to the host clipboard. Control bytes are
/// replaced so the pasted text cannot contain terminal commands; the URI is
/// never copied on hover, only from the menu's explicit action.
fn copyLinkToClipboard(self: *App, uri: []const u8) void {
    if (uri.len == 0 or uri.len > UrlTable.max_len) return;
    var buf: [UrlTable.max_len + 1]u8 = undefined;
    for (uri, 0..) |byte, i| buf[i] = if (byte < 0x20 or byte == 0x7f) '?' else byte;
    buf[uri.len] = 0;
    self.window.setClipboard(buf[0..uri.len :0]);
    self.applyEffects(.of(.redraw));
}

fn handleSelectionPress(self: *App, row: u16, col: u16, mods: input.Modifiers) void {
    const frame = self.driver.getFrame();
    const grid_col = sagara.Selection.clampColumn(col, frame.active_cols);
    const viewport_offset = @as(i32, @intCast(frame.viewport_offset));
    const anchor = @as(i32, row) - viewport_offset;
    const scroll_gen = frame.total_lines_scrolled;
    const scrollback_used = @as(i64, @intCast(frame.scrollback_used));

    const now_ms = self.platform.now(self.io) * 1000.0;
    self.selection.kind = self.pointer.detectClickKind(
        anchor,
        grid_col,
        now_ms,
        self.config.selection.mouse_double_click_interval_ms,
        scroll_gen,
        scrollback_used,
        mods.alt,
    );
    self.selection.phase = .dragging;

    switch (self.selection.kind) {
        .character, .block => {
            App.resetDragRange(&self.selection, anchor, grid_col, scroll_gen);
        },
        .word => {
            const left, const right = frame.wordsBoundsAt(&self.word_classifier, row, grid_col, self.word_classifier.option.join);
            self.selection.range.start.set(anchor, left, scroll_gen);
            self.selection.range.end.set(anchor, right, scroll_gen);
        },
        .line => {
            const last_col = frame.active_cols - 1;
            self.selection.range.start.set(anchor, 0, scroll_gen);
            self.selection.range.end.set(anchor, last_col, scroll_gen);
        },
    }

    self.applyEffects(.of(.redraw));
}

fn finishDrag(selection: *sagara.Selection) void {
    if (selection.phase == .dragging) {
        // log.debug("release: dragged={} phase_before={t}", .{ selection.dragged(), selection.phase });
        // log.debug("release: start={} end={} dragged={}", .{ selection.range.start, selection.range.end, selection.dragged() });
        selection.phase = if (selection.dragged()) .selected else .none;
    }
}

fn handleSelectionRelease(self: *App) void {
    finishDrag(&self.selection);
}

/// Finalizes a drag on focus loss and forgets held buttons: the window can no
/// longer observe their release. A mere cursor leave does not do this — the
/// button may still be held, and motion on re-entry extends the selection.
pub fn finalizeFocusLoss(selection: *sagara.Selection, pointer: *Pointer) void {
    finishDrag(selection);
    pointer.held = .{};
}

/// Whether pointer motion can still extend the current selection drag.
/// Without pointer capture, a release outside the window may go unobserved;
/// the next press replaces the stale range, so that residue lasts one click.
pub fn canExtendDrag(selection: *const sagara.Selection, pointer: *const Pointer) bool {
    return pointer.held.isHeld(.left) and selection.phase == .dragging;
}

/// Replaces both endpoints of a character or block drag with the new press
/// position. This also clears the range left by an unobserved release.
pub fn resetDragRange(selection: *sagara.Selection, anchor: i32, col: u16, scroll_gen: i64) void {
    selection.range.start.set(anchor, col, scroll_gen);
    selection.range.end.set(anchor, col, scroll_gen);
}

/// Opens an OSC 8 link with the configured command. The URI comes from pty
/// bytes, so its scheme is checked against the allowlist and it is passed as
/// a single argv element, never through a shell (ADR 0012).
fn activateHyperlink(self: *App, uri: []const u8) void {
    const command = sagara.hyperlink.openCommand(uri, self.config.hyperlink) orelse return;
    const child = process.spawnDetached(self.io, &.{ command, uri }, .inherit) catch |err| {
        log.err("hyperlink: cannot open {s}: {}", .{ command, err });
        return;
    };
    process.reapDetached(child, "hyperlink");
}

fn reportMouseButton(self: *App, col: u16, row: u16, button: PlatformMouseButton, mod_byte: u8, press: bool) void {
    const held = Pointer.mouseButtonOf(button);
    self.pointer.report_col = col;
    self.pointer.report_row = row;
    self.driver.sendInput(.{
        .mouse_button = .{
            .col = col,
            .row = row,
            .button = @intFromEnum(held),
            .mods = mod_byte,
            .press = press,
        },
    }) catch |err| {
        log.err("reportMouseButton: sendInput failed: {}", .{err});
    };
}

/// How a platform mouse event affects the terminal's selection.
pub const SelectionEvent = enum { ignore, press, release };

/// Classifies a mouse event for selection. A press starts a drag only on the
/// primary screen, without mouse reporting (or with Shift held), and without
/// an armed link. A release always finalizes a drag: reporting and Shift may
/// have changed since the press.
pub fn selectionAction(
    button: PlatformMouseButton,
    press: bool,
    is_primary: bool,
    mouse_reporting: bool,
    shift_held: bool,
    has_link: bool,
) SelectionEvent {
    if (!press) return .release;
    if (button != .left or !is_primary or has_link) return .ignore;
    return if (!mouse_reporting or shift_held) .press else .ignore;
}

fn onMouseButton(self: *App, event: PlatformMouseButtonEvent) void {
    self.wellbeing_state.recordActivity();
    self.showPointer();
    const press = (event.action == .press);

    self.pointer.trackButton(event.button, press);
    const mod_byte = Pointer.vtModByte(event.mods);
    const shift_held = event.mods.shift;
    defer self.updatePointerShape(shift_held);

    const frame = self.driver.getFrame();
    const col, const row = self.mouseCellPos(self.pointer.x, self.pointer.y, frame.active_cols, frame.active_rows);
    const driver_modes = self.driver.getModes();
    const mouse_reporting = driver_modes.mouse_reporting;
    const scrollback_used = frame.scrollback_used;

    const modal_active = self.hasModalOverlay();

    if (self.kit_overlay != null and !modal_active and
        self.selection.phase != .dragging and !self.pointer.scrollbar_dragging)
    {
        const scale = if (self.content_scale > 0) self.content_scale else 1.0;
        const lx: f32 = @floatCast(self.pointer.x / scale);
        const ly: f32 = @floatCast(self.pointer.y / scale);
        const win_w: f32 = @as(f32, @floatFromInt(self.frame_buffer_size.width)) / scale;
        const win_h: f32 = @as(f32, @floatFromInt(self.frame_buffer_size.height)) / scale;
        const hit = titlebar.hitTest(lx, ly, win_w, win_h, self.decoration_mode, self.window_state, self.wm_capabilities, self.chrome_insets);

        if (event.button == .left) {
            if (press) {
                switch (hit) {
                    .resize => |edge| {
                        self.titlebar_double_click.reset();
                        self.window.startResize(edge);
                        return;
                    },
                    .button => |kind| {
                        self.titlebar_double_click.reset();
                        self.titlebar_pressed = kind;
                        self.syncTitleBarOverlay();
                        self.applyEffects(.of(.redraw));
                        return;
                    },
                    .drag_area => {
                        const now_ms: u64 = @intFromFloat(@max(0.0, self.platform.now(self.io) * 1000.0));
                        if (self.wm_capabilities.maximize and
                            self.titlebar_double_click.record(now_ms, lx, ly, self.config.selection.mouse_double_click_interval_ms))
                        {
                            self.window.setMaximized(!self.window_state.maximized);
                        } else {
                            self.window.startMove();
                        }
                        return;
                    },
                    .content => {},
                }
            } else if (self.titlebar_pressed) |pressed_kind| {
                self.titlebar_pressed = null;
                self.syncTitleBarOverlay();
                self.applyEffects(.of(.redraw));
                if (hit == .button and hit.button == pressed_kind) {
                    switch (pressed_kind) {
                        .close => self.requestQuit(),
                        .minimize => self.window.minimize(),
                        .maximize => self.window.setMaximized(!self.window_state.maximized),
                    }
                }
                return;
            }
        } else if (event.button == .right and press and hit == .drag_area) {
            self.window.showWindowMenu(lx, ly);
            return;
        }
    }

    if (event.button == .right) {
        if (press) {
            if (self.kit_overlay) |overlay| {
                if (overlay.linkMenuOpen()) {
                    switch (overlay.press(self.pointer.x / self.content_scale, self.pointer.y / self.content_scale)) {
                        .changed => self.applyEffects(.of(.redraw)),
                        else => {},
                    }
                    return;
                }
            }
            if (!modal_active and
                self.openLinkMenuAt(frame, row, col, self.pointer.x / self.content_scale, self.pointer.y / self.content_scale))
            {
                return;
            }
        } else if (self.kit_overlay != null and self.kit_overlay.?.linkMenuOpen()) {
            return;
        }
    }

    if (event.button == .left) {
        if (press) {
            if (self.kit_overlay) |overlay| {
                const lx = self.pointer.x / self.content_scale;
                const ly = self.pointer.y / self.content_scale;
                if (!self.wellbeing_state.input_locked and overlay.lockScreenTakesInput() and overlay.lockScreenHit(lx, ly) == .scrim) {
                    self.dismissWellbeingOverlay();
                    return;
                }
                switch (overlay.press(lx, ly)) {
                    .outside => {},
                    .taken => return,
                    .changed => {
                        self.applyEffects(.of(.redraw));
                        return;
                    },
                    .scrim => {
                        const outcome: kit.alert_dialog.Event = if (self.config.window.modal.on_outside_click == .close) .dismiss else .blur;
                        self.applyDialogOutcome(overlay.dialogInput(outcome));
                        return;
                    },
                }
            }
            if (!event.mods.ctrl and !event.mods.shift and !event.mods.alt and !event.mods.super and
                self.openLinkMenuAt(frame, row, col, self.pointer.x / self.content_scale, self.pointer.y / self.content_scale))
            {
                return;
            }
            if (modal_active) return;
            if (scrollback_used > 0 and self.handleScrollbarClick()) return;
        } else {
            if (self.kit_overlay) |overlay| {
                // A dialog button is taken when the pointer is let go
                // on it.
                if (overlay.holdsPress()) {
                    switch (overlay.release(self.pointer.x / self.content_scale, self.pointer.y / self.content_scale)) {
                        .quiet => {},
                        .redraw => self.applyEffects(.of(.redraw)),
                        .dialog => |outcome| self.applyDialogOutcome(outcome),
                        .lock_unlocked => self.dismissWellbeingOverlay(),
                        .wellbeing_widget => |act| {
                            switch (act) {
                                .toggle => {
                                    self.wellbeing_state.toggleFocus(self.wallMs());
                                    self.ringBell();
                                },
                                .skip => {
                                    self.wellbeing_state.skipFocus(self.wallMs());
                                    self.ringBell();
                                },
                                .reset => self.wellbeing_state.resetFocus(self.wallMs()),
                            }
                            self.applyEffects(.of(.redraw));
                            self.syncWellbeingKit(false);
                        },
                        .link_menu => |action| switch (action) {
                            .copy => self.copyLinkToClipboard(overlay.linkMenuUri()),
                        },
                    }
                    return;
                }
            }
            if (modal_active) {
                _ = self.handleScrollbarRelease();
                self.handleSelectionRelease();
                return;
            }
            if (self.handleScrollbarRelease()) return;
        }
    } else if (modal_active) {
        return;
    }

    const is_primary = !frame.is_alternate;
    // log.debug("mouse_reporting={} shift_held={} is_primary={}", .{ mouse_reporting, shift_held, is_primary });
    // Ctrl+click opens an OSC 8 link in either screen buffer; it takes
    // precedence over mouse reporting and never starts a selection drag.
    const link_id = sagara.hyperlink.clickLinkId(frame, row, col, event.mods.ctrl);
    const has_link = link_id != 0 and frame.hyperlink(link_id) != null;
    if (press and event.button == .left and has_link) {
        self.pointer.pending_link = .{ .row = row, .col = col, .id = link_id };
    } else if (!press and self.pointer.pending_link.isActive()) {
        const pending = self.pointer.pending_link;
        self.pointer.pending_link = .none;
        if (event.button == .left and event.mods.ctrl and
            pending.row == row and pending.col == col and
            frame.styleOf(frame.cellAt(row, col)).linkId() == pending.id)
        {
            if (frame.hyperlink(pending.id)) |uri| self.activateHyperlink(uri);
            return;
        }
    }

    switch (App.selectionAction(event.button, press, is_primary, mouse_reporting, shift_held, has_link)) {
        .press => self.handleSelectionPress(row, col, event.mods),
        .release => self.handleSelectionRelease(),
        .ignore => {},
    }

    if (mouse_reporting and !shift_held) {
        self.reportMouseButton(col, row, event.button, mod_byte, press);
    }
}

fn handleScrollbarRelease(self: *App) bool {
    if (!self.pointer.scrollbar_dragging) return false;
    self.pointer.scrollbar_dragging = false;
    self.applyEffects(.of(.redraw));
    return true;
}

fn handleScrollbarClick(self: *App) bool {
    const frame = self.driver.getFrame();
    if (frame.is_alternate or frame.scrollback_used == 0) return false;
    const frame_width: f32 = self.frame_buffer_size.toF32().width;
    const track_top = self.scrollbarTrackTop();
    const track_h = self.scrollbarTrackHeight();
    const mouse_x = self.pointer.x;
    const local_y = self.pointer.y - track_top;
    if (!self.renderer.scrollbar.containsClickX(frame_width, mouse_x)) return false;
    if (local_y < 0) return false;

    // A click on the thumb drags from that point. A click in the track
    // jumps the thumb's centre to it. Both are track-local, below chrome.
    const thumb = self.scrollbarThumb();
    if (local_y >= thumb.top and local_y <= thumb.top + thumb.height) {
        self.pointer.scrollbar_drag_offset_y = local_y - thumb.top;
    } else {
        const new_top = std.math.clamp(local_y - thumb.height / 2.0, 0.0, thumb.travel(track_h));
        const target = self.viewportOffsetAt(thumb.topFracAt(track_h, new_top));
        self.sendViewportInput(.{ .set_viewport_offset = target });

        // Drag from where the cursor sits on the moved thumb: its centre,
        // unless the thumb was clamped at either end of the track.
        self.pointer.scrollbar_drag_offset_y = local_y - new_top;
    }

    self.pointer.scrollbar_dragging = true;
    self.applyEffects(.of(.redraw));
    return true;
}

fn handleScrollbarDrag(self: *App) bool {
    if (!self.pointer.scrollbar_dragging) return false;

    const frame = self.driver.getFrame();
    const track_h = self.scrollbarTrackHeight();
    const thumb = self.scrollbarThumb();
    if (thumb.travel(track_h) <= 0) return true; // consumed, nothing to move

    const top = self.pointer.y - self.scrollbarTrackTop() - self.pointer.scrollbar_drag_offset_y;
    const target = self.viewportOffsetAt(thumb.topFracAt(track_h, top));
    if (target == frame.viewport_offset) return true; // nothing moved, so no redraw

    self.sendViewportInput(.{ .set_viewport_offset = target });
    self.applyEffects(.of(.redraw));
    return true;
}

/// The primary screen's scrollbar thumb, placed exactly as the renderer
/// draws it, minimum height included.
fn scrollbarThumb(self: *const App) Scrollbar.Thumb {
    const frame = self.driver.getFrame();
    const track_h = self.scrollbarTrackHeight();
    const fracs: Scrollbar.Fractions = .of(frame.active_rows, frame.scrollback_used, frame.viewport_offset);
    return .of(track_h, fracs.top, fracs.height, self.renderer.scrollbar.option.min_thumb_height);
}

/// The primary screen's viewport offset for a thumb at `top_frac`.
fn viewportOffsetAt(self: *const App, top_frac: f32) u32 {
    const frame = self.driver.getFrame();
    return Scrollbar.Fractions.viewportOffsetAt(top_frac, frame.scrollback_used);
}

fn updateScrollbarHover(self: *App) void {
    const sb = &self.renderer.scrollbar;
    const frame = self.driver.getFrame();
    const new_hover = blk: {
        if (self.hasModalOverlay() or frame.scrollback_used == 0 or frame.is_alternate) break :blk false;
        const fb_w: f32 = self.frame_buffer_size.toF32().width;
        break :blk sb.containsHoverX(fb_w, self.pointer.x);
    };

    if (new_hover == sb.hover) return;
    sb.hover = new_hover;
    self.applyEffects(.initMany(&.{ .redraw, .renderer_dirty }));
}

fn flushScroll(self: *App) void {
    const steps = self.pointer.drainScroll();
    if (steps == 0) return; // fractional remainder only, not a full line/step yet

    const frame = self.driver.getFrame();
    const col, const row = self.mouseCellPos(self.pointer.x, self.pointer.y, frame.active_cols, frame.active_rows);
    const button: u8 = if (steps > 0) 64 else 65;
    const abs_steps: u16 = @intCast(@abs(steps));

    self.driver.sendInput(.{
        .mouse_scroll = .{
            .col = col,
            .row = row,
            .button = button,
            .steps = abs_steps,
        },
    }) catch |err| {
        log.err("flushScroll: sendInput failed: {}", .{err});
    };
    self.applyEffects(.of(.redraw));
}

/// Sends a viewport scroll or offset to the driver. When the input queue is
/// full the event is dropped on purpose: it only moves the view, and the next
/// keystroke, wheel step or drag sends a fresh one.
fn sendViewportInput(self: *App, event: InputEvent) void {
    self.driver.sendInput(event) catch {};
}

fn onScroll(self: *App, dx: f64, dy: f64) void {
    _ = dx; // horizontal wheel movement is not reported today
    if (!std.math.isFinite(dy)) return;
    self.wellbeing_state.recordActivity();
    self.showPointer();
    if (self.hasModalOverlay()) return;

    const modes = self.driver.getModes();
    const multiplier: f64 = if (modes.reports_wheel)
        1.0
    else
        @as(f64, @floatFromInt(self.config.scroll.wheel_lines));

    self.pointer.accumulateScroll(dy, multiplier);
    self.flushScroll();
}

fn sendMouseMotion(self: *App, col: u16, row: u16) void {
    if (col == self.pointer.report_col and row == self.pointer.report_row) return;
    self.pointer.report_col = col;
    self.pointer.report_row = row;
    const button: ?u8 = if (self.pointer.held.dragged()) |held| @intFromEnum(held) else null;
    self.driver.sendInput(.{
        .mouse_motion = .{
            .col = col,
            .row = row,
            .button = button,
            .mods = 0,
        },
    }) catch |err| {
        log.err("sendMouseMotion: sendInput failed: {}", .{err});
    };
}

/// Only leaving matters: the move that follows an enter says where the
/// pointer is.
fn onCursorEnter(self: *App, entered: bool) void {
    if (entered) return;
    // Leave does not end the drag: the button may still be held, and the
    // motion that follows re-entry carries the new endpoint.
    self.showPointer();
    if (self.kit_overlay) |overlay| {
        if (overlay.pointerLeft()) self.applyEffects(.of(.redraw));
    }
}

fn onCursorPos(self: *App, x: f64, y: f64) void {
    self.applyEffects(self.pointer.onMove(x, y));
    const shift_held = self.selection.phase == .dragging or
        self.platform.isKeyDown(self.window, .left_shift) or
        self.platform.isKeyDown(self.window, .right_shift);
    defer self.updatePointerShape(shift_held);
    if (self.kit_overlay) |overlay| {
        if (overlay.pointerMoved(self.pointer.x / self.content_scale, self.pointer.y / self.content_scale)) self.applyEffects(.of(.redraw));
        if (overlay.holdsPress()) return;
    }

    // update scrollbar hover detection
    self.updateScrollbarHover();
    if (self.hasModalOverlay()) return;

    // Scrollbar drag
    if (self.handleScrollbarDrag()) return;

    const frame = self.driver.getFrame();
    const col, const row = self.mouseCellPos(self.pointer.x, self.pointer.y, frame.active_cols, frame.active_rows);

    const driver_modes = self.driver.getModes();
    const mouse_reporting = driver_modes.mouse_reporting;

    // A shift-drag selects text even while the host tracks the mouse.
    if (mouse_reporting and self.selection.phase != .dragging) {
        if (driver_modes.reports_motion) {
            self.sendMouseMotion(col, row);
        }
        return;
    }

    if (App.canExtendDrag(&self.selection, &self.pointer)) {
        if (frame.is_alternate) return;

        const grid_col = sagara.Selection.clampColumn(col, frame.active_cols);
        const viewport_offset = @as(i32, @intCast(frame.viewport_offset));
        const anchor: i32 = @as(i32, row) - viewport_offset;
        const scroll_gen = frame.total_lines_scrolled;
        const scrollback_used = @as(i64, @intCast(frame.scrollback_used));

        switch (self.selection.kind) {
            .character, .block => {
                _ = self.selection.range.set(.end, .{ .row = anchor, .col = grid_col, .captured_scroll_gen = scroll_gen });
            },
            .word => {
                const join_option = self.word_classifier.option.join;
                // Union the drag-point's word bounds with the ORIGINAL click's word
                // bounds, extending outward from the click, not re-snapping independently.
                const left, const right = frame.wordsBoundsAt(&self.word_classifier, row, grid_col, join_option);

                const click_anchor = resolveAnchor(
                    self.pointer.last_click_pos,
                    scroll_gen,
                    scrollback_used,
                ) orelse return; // click row evicted from scrollback, bail, don't extend a dead selection
                const click_col = sagara.Selection.clampColumn(self.pointer.last_click_pos.col, frame.active_cols);
                const click_row_i = click_anchor + @as(i64, @intCast(frame.viewport_offset));
                const click_row: usize = if (click_row_i >= 0 and click_row_i < frame.active_rows)
                    @intCast(click_row_i)
                else
                    @intCast(row);
                const click_left, const click_right = frame.wordsBoundsAt(&self.word_classifier, click_row, click_col, join_option);

                if (@as(i64, anchor) < click_anchor or (anchor == click_anchor and grid_col < click_col)) {
                    // dragging backward: end snaps to the far-left word boundary,
                    // start stays pinned to the click's right boundary
                    self.selection.range.start.set(@intCast(click_anchor), click_right, scroll_gen);
                    self.selection.range.end.set(anchor, left, scroll_gen);
                } else {
                    self.selection.range.start.set(@intCast(click_anchor), click_left, scroll_gen);
                    self.selection.range.end.set(anchor, right, scroll_gen);
                }
            },
            .line => {
                const last_col = frame.active_cols - 1;
                const click_anchor = resolveAnchor(
                    self.pointer.last_click_pos,
                    scroll_gen,
                    scrollback_used,
                ) orelse return; // click row evicted from scrollback, bail, don't extend a dead selection
                if (@as(i64, anchor) < click_anchor) {
                    self.selection.range.start.set(@intCast(click_anchor), last_col, scroll_gen);
                    self.selection.range.end.set(anchor, 0, scroll_gen);
                } else {
                    self.selection.range.start.set(@intCast(click_anchor), 0, scroll_gen);
                    self.selection.range.end.set(anchor, last_col, scroll_gen);
                }
            },
        }

        self.applyEffects(.of(.redraw));
    }
}

fn onFocus(self: *App, focused: bool) void {
    if (self.window_focused != focused) {
        self.window_focused = focused;
        if (!focused) {
            self.pointer.clearMods();
            App.finalizeFocusLoss(&self.selection, &self.pointer);
        }
        self.syncWindowEffects();
        self.applyEffects(.initMany(&.{ .redraw, .renderer_dirty }));
    }
    self.showPointer();
    self.wellbeing_state.windowFocusChanged(focused);
    if (focused) {
        self.applyPendingBanner();
        self.maybeOpenClipboardDialog();
    }
    const modes = self.driver.getModes();
    if (!modes.focus_events) return;
    self.driver.sendInput(.{ .focus = focused }) catch |err| {
        log.err("windowFocusCallback: sendInput failed: {}", .{err});
    };
}

fn onFramebufferSize(self: *App, width: u32, height: u32) void {
    // The backend reports a scale change just before the framebuffer size it
    // causes (wl_window.c, fractionalScaleHandlePreferredScale). Applying
    // the scale first resizes the grid once, with the new font; otherwise
    // the pty sees an extra resize computed with the old cell size.
    if (self.content_scale_pending != 0) {
        const scale = self.content_scale_pending;
        self.content_scale_pending = 0;
        self.applyContentScale(scale);
    }

    // A no-op when applyContentScale already resized to this size.
    self.handleResize(Framebuffer.fromPixels(width, height) orelse {
        log.warn("onFramebufferSize: ignoring out-of-range framebuffer {}x{}", .{ width, height });
        return;
    });
}

fn onContentScale(self: *App, x: f32, y: f32) void {
    _ = y; // the backend reports one scale per axis; Sagara uses the horizontal one
    if (!isValidContentScale(x)) return;
    self.content_scale_pending = x;
}

fn onClose(self: *App) void {
    self.requestQuit();
}

fn wellbeingOverlayMode(self: *const App) wellbeing.Overlay.Mode {
    const ascii = self.config.window.wellbeing_ascii;
    return self.ascii_state.mode(self.wellbeing_state, self.window_focused, .{
        .enabled = ascii.enabled,
        .all_triggers = ascii.trigger == .all,
    });
}

fn ensureAsciiOverlay(self: *App) ?*AsciiOverlay {
    if (self.ascii_overlay) |ao| return ao;
    const ao = AsciiOverlay.create(self.allocator) catch |err| {
        log.err("cannot create ASCII overlay renderer: {t}", .{err});
        return null;
    };
    self.ascii_overlay = ao;
    return ao;
}

fn asciiSource(self: *const App) kit.AsciiCanvas.Source {
    if (self.config.window.wellbeing_ascii.scene == .file) {
        if (self.ascii_frames) |*frames| return .{ .frames = frames };
        return .{ .procedural = .spin_3d };
    }
    return .{ .procedural = self.config.window.wellbeing_ascii.scene.toProcedural() orelse .spin_3d };
}

fn wellbeingAccent(self: *const App, theme: *const kit.Theme) kit.Theme.Color {
    const wb = self.wellbeing_state;
    if (wb.current_alert.kind == .screen_limit) return theme.destructive;
    if (wb.isFocusPausedByAlert()) return theme.warning;
    return theme.success;
}

fn loadAsciiFrames(gpa: std.mem.Allocator, io: std.Io, maybe_path: ?[*:0]const u8) ?kit.AsciiCanvas.Frames {
    const path_z = maybe_path orelse return null;
    const path = std.mem.span(path_z);
    if (path.len == 0) return null;
    const bytes = std.Io.Dir.cwd().readFileAlloc(
        io,
        path,
        gpa,
        .limited(kit.AsciiCanvas.Frames.max_file_bytes + 1),
    ) catch |err| {
        log.warn("cannot read ASCII animation file {s}: {t}; falling back to built-in scene", .{ path, err });
        return null;
    };
    defer gpa.free(bytes);
    return kit.AsciiCanvas.Frames.parse(gpa, bytes) catch |err| {
        log.warn("invalid ASCII animation file {s}: {t}; falling back to built-in scene", .{ path, err });
        return null;
    };
}
