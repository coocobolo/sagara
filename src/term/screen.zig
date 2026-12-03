//! One terminal buffer (primary or alternate): `Screen(option)` is a
//! ring of cell rows with scrollback, cursor, margins, line attributes
//! and per-row dirty tracking.

const std = @import("std");
const builtin = @import("builtin");
const optimize_mode = builtin.mode;

const log = std.log.scoped(.screen);

const Cell = @import("cell.zig").Cell;
const CellKind = @import("cell.zig").Kind;
const Cursor = @import("cell.zig").Cursor;
const SavedCursor = @import("cell.zig").SavedCursor;
const Color = @import("cell.zig").Color;
const Attr = @import("cell.zig").Attr;
const Set = @import("charset.zig").Set;
const Mapping = @import("charset.zig").Mapping;

const Style = @import("Style.zig");
const UrlTable = @import("UrlTable.zig");
const Option = @import("term.zig").Option;

const wc = @import("../unicode/wcwidth.zig");
const Classifier = @import("../unicode/Classifier.zig");

/// Per-row width/height attribute (DECDWL / DECDHL).
/// Backed by `u8` so `[ring_rows]LineAttr` elements zero-fill via `@memset`.
pub const LineAttr = enum(u8) {
    normal = 0, // single-width, single-height (default)
    double_width = 1, // ESC # 6 — DECDWL
    double_top = 2, // ESC # 3 — DECDHL top half
    double_bottom = 3, // ESC # 4 — DECDHL bottom half
};

/// Per screen, each screen has its own copy
pub const Mode = packed struct(u8) {
    auto_wrap: bool = true, // DECAWM / CSI ? 7 h/l
    insert: bool = false, // IRM / CSI 4 h/l     (ANSI mode 4)
    cursor_visibility: bool = true, // DECTCEM  CSI ? 25 h/l
    reverse_video: bool = false, // DECSCNM  CSI ? 5 h/l
    reverse_wrap: bool = false, // xterm reverse wraparound  CSI ? 45 h/l
    _pad: u3 = 0,
};

/// Scope of an Erase Display (`ED`, CSI Ps J) operation.
pub const EraseDisplay = enum(u2) {
    to_end = 0,
    to_start = 1,
    all = 2,
    scrollback = 3,
};

/// Scope of an Erase Line (`EL`, CSI Ps K) operation.
pub const EraseLine = enum(u2) {
    to_end = 0,
    to_start = 1,
    all = 2,
};

/// Scope of a Tab Clear (`TBC`, CSI Ps g) operation.
pub const TabClear = enum(u2) {
    at_cursor = 0,
    all = 3,
};

/// Sets `n` cells at `dest` to `Cell{}`, the blank with default colors.
/// `Cell{}` is all zero bits (see the assert below), so this is a byte
/// fill, which lowers to a `memset` call: in Sagara's executables that is
/// `src/memset.zig` (#78), about 16 ns for a 220-cell row on a Ryzen 3
/// 3300X, against 67 ns for a fill with a `Cell` value the compiler can't
/// see is zero.
pub fn zeroRow(dest: [*]Cell, n: usize) void {
    @memset(dest[0..n], Cell{});
}

comptime {
    // `zeroRow` writes zero bytes for `Cell{}`.
    std.debug.assert(@as(u64, @bitCast(Cell{})) == 0);
}

/// A terminal screen backed by a power-of-two ring buffer of cells with
/// optional scrollback history, sized by `option`.
pub fn Screen(comptime option: Option) type {
    // `max_rows` and `max_cols` are compile-time capacity bounds (`active_rows` /
    // `active_cols` hold the runtime dimensions <= them); `max_cols` stays comptime
    // because the atlas cache and renderer instance buffer size from it.
    // `ring_rows` rounds `max_rows + max_scrollback` up to a power of two; each row
    // costs `max_cols * @sizeOf(Cell)` bytes and logical `r` maps via `(scroll_offset + r) & ring_mask`.
    const max_rows = option.max_rows;
    const max_cols = option.max_cols;
    const tab_width = option.tab_width;
    const max_scrollback = option.max_scrollback;

    const is_scrollback_used = max_scrollback > 0;

    const default_scroll_bottom: u16 = @intCast(max_rows -| 1);
    const max_usize = std.math.maxInt(usize);
    comptime {
        if (max_rows == 0) {
            @compileError("max_rows must be greater than zero");
        }

        if (max_scrollback > max_usize - max_rows) {
            @compileError("max_rows + max_scrollback overflows usize");
        }

        const logical = max_rows + max_scrollback;
        if (logical > max_usize / 2 + 1) {
            @compileError("logical_ring_rows is too large for the next power of two");
        }
    }

    comptime {
        const logical = max_rows + max_scrollback;
        const ring_rows = std.math.ceilPowerOfTwo(usize, logical) catch {
            @compileError("logical_ring_rows is too large for power-of-two calculation");
        };

        // Calculate memory waste percentage: (wasted rows / total ring rows) * 100
        const wasted_rows = ring_rows - logical;
        const waste_percent = (wasted_rows * 100) / ring_rows;

        // If more than 40% of the allocated ring buffer sits empty, fail at compile time
        if (waste_percent > 40) {
            @compileError(std.fmt.comptimePrint(
                \\Inefficient buffer configuration detected!
                \\  - Logical rows requested: {d} (max_rows: {d} + max_scrollback: {d})
                \\  - Resulting ring_rows:    {d} (next power of two)
                \\  - Wasted allocation:     {d}% ({d} empty rows)
                \\Please adjust `max_scrollback` to sit closer to a power-of-two boundary (e.g., 4096, 8192, 16384).
            , .{ logical, max_rows, max_scrollback, ring_rows, waste_percent, wasted_rows }));
        }
    }

    // Total rows in the ring buffer (active capacity + scrollback capacity)
    const logical_ring_rows = max_rows + max_scrollback;
    const primary_ring_rows = std.math.ceilPowerOfTwoAssert(usize, logical_ring_rows);
    const alt_ring_rows = std.math.ceilPowerOfTwoAssert(usize, max_rows);

    const max_u16: usize = std.math.maxInt(u16);
    comptime {
        if (primary_ring_rows == 0) {
            @compileError("ring_rows must be greater than zero");
        }

        if (primary_ring_rows < max_rows) {
            @compileError("ring_rows must be >= max_rows");
        }

        if (primary_ring_rows > max_u16) {
            @compileError("ring_rows must fit in u16");
        }

        if (!std.math.isPowerOfTwo(primary_ring_rows)) {
            @compileError("ring_rows must be a power of two");
        }
    }

    return struct {
        const Self = @This();

        /// Compile-time capacity bounds, for callers that size buffers
        /// (including invariant checks) from the same constants that
        /// allocate the ring.
        pub const Capacity = struct {
            pub const rows = option.max_rows;
            pub const cols = option.max_cols;
        };

        /// Buffer role passed to `init`.
        pub const Role = enum {
            /// Full scrollback ring (`ceilPowerOfTwo(max_rows + max_scrollback)`)
            /// plus a reflow scratch buffer.
            primary,
            /// Viewport-only ring (`ceilPowerOfTwo(max_rows)`) with no
            /// scrollback and no reflow scratch buffer.
            alternate,
        };

        // Instrumentation only, gated so release builds pay nothing.

        pub const Rotation = enum { left, right };

        inline fn wrapAdd(self: *const Self, a: usize, b: usize) usize {
            std.debug.assert(a < self.ring_rows);
            std.debug.assert(b <= max_rows);
            return (a + b) & self.ring_mask;
        }

        pub const ViewportPosition = enum { bottom, top };

        // Heap storage

        /// Flat cell buffer: `ring_rows * max_cols` cells.
        /// Never indexing the cells directly, always use `viewRow`.
        ///
        /// Cache-Line (8x8 = 64 bytes)
        ///  -----------------------------------------------------------------------
        /// | Cell 0 | Cell 1 | Cell 2 | Cell 3 | Cell 4 | Cell 5 | Cell 6 | Cell 7 |
        ///  -----------------------------------------------------------------------
        cells: []align(64) Cell,

        /// Pre-allocated secondary scratch buffer for zero-allocation reflow.
        scratch_cells: if (is_scrollback_used) []align(64) Cell else void,

        // Ring buffer
        // The ring buffer is a single flat allocation. No pointer chasing, cache-friendly.

        /// Physical index of logical row 0 (top of the active area).
        /// Advances by 1 on each full-screen scroll-up (O(1) scroll).
        scroll_offset: u32 = 0,
        /// Allocated ring capacity (power of two): `primary_ring_rows` for
        /// `.primary`, `alt_ring_rows` for `.alternate`. Stored as `u32` so it
        /// packs in the same cache line as `scroll_offset` and `scrollback_used`.
        ring_rows: u32,
        /// Bitmask `ring_rows - 1` for O(1) power-of-two ring wrapping.
        ring_mask: u32,
        /// Scrollback row limit for this screen (`max_scrollback` for `.primary`,
        /// `0` for `.alternate`).
        max_scrollback_rows: u32,

        // Scrollback

        /// Number of scrollback lines currently available (0..max_scrollback).
        /// Incremented by full-screen scrollUp; capped at max_scrollback.
        scrollback_used: if (is_scrollback_used) u32 else void,

        /// How many lines the user has scrolled back from the live view.
        /// 0 = live view (normal terminal operation).
        /// N = viewing N lines above the current active area.
        viewport_offset: if (is_scrollback_used) u32 else void,

        // Active dimensions

        /// Current active rows (<= max_rows). Updated by `setActive`.
        active_rows: u16 = @intCast(max_rows),

        /// Current active columns (<= max_cols). Updated by `setActive`.
        active_cols: u16 = @intCast(max_cols),

        // Cursor
        cursor: Cursor = .{},

        /// Saved cursor state for DECSC (ESC 7) / DECRC (ESC 8).
        saved_cursor: SavedCursor = .{},

        // Scroll region
        scroll_top: u16 = 0,

        // Default initialized to `max_rows - 1`,where a scroll
        // region of [0,0] mean only one row, which will break `scrollUp` / `scrollDown`.
        scroll_bottom: u16,

        // Tab stops

        /// Tab stops positions.
        /// "may generate inefficient code for larger sets, especially in debug mode"
        /// [bit_set.zig:11-14](https://github.com/ziglang/zig/blob/738d2be9/lib/std/bit_set.zig#L11-L14)
        tab_stops: std.bit_set.StaticBitSet(max_cols),

        // Dirty tracking

        /// Changes whenever visible state may have changed; `snapshot` and
        /// the renderer compare it for inequality (it wraps), never order.
        ///
        /// Three layers bump it today, redundantly by design: every
        /// state-changing `Screen` operation bumps after it marks its rows
        /// dirty; `Terminal.feed` and `Terminal.end` bump once at the end;
        /// the drivers bump after host actions (resize, theme, hard reset,
        /// viewport offset). Operations the host calls directly without a
        /// driver bump, such as `scrollViewportBack`/`Forward`, rely on their
        /// own. Removing the per-operation bumps needs that audit first (#73).
        generation: u32 = 0,

        mode: Mode = .{},

        /// Bitmask of logical rows (0..max_rows-1) that have been mutated since
        /// the renderer last consumed this set. The renderer reads this, redraws
        /// only the marked rows, then clears it.
        ///
        /// Full-viewport shifts (full-screen scroll, resize, viewport scroll)
        /// set all bits via `.full` because the entire visible area changes.
        ///
        /// IMPORTANT Screen owns dirty_rows as a write-only set.
        /// It never reads or clears it. This is the only invariant Screen needs
        /// to uphold.
        dirty_rows: std.bit_set.StaticBitSet(max_rows) = .empty,

        line_attrs: [primary_ring_rows]LineAttr = std.mem.zeroes([primary_ring_rows]LineAttr),

        /// Colors and OSC 8 links of this screen's cells (ADR 0005, ADR 0012).
        /// Owned; 352 KiB of style tables allocated by `init`.
        styles: Style.Table,
        /// URIs referenced by `styles[*].link`. Owned by `init`/`deinit`.
        urls: UrlTable,

        // FIXME not a screen state
        // moved to terminal
        last_char: u21 = 0, // last graphic char written by putChar; 0 = none

        /// Logical-to-physical row remapping for O(region_height) region scroll.
        /// row_map[r] is the offset added to scroll_offset to get the physical index.
        /// Invariant: row_map is a permutation of 0..active_rows-1.
        row_map: []u16,

        row_map_lo: u16 = 0,
        row_map_hi: u16 = 0, // inclusive; only meaningful when row_map_is_identity == false

        /// Owns the codepoint slices for interned grapheme sequences.
        grapheme_arena: std.heap.ArenaAllocator,

        /// Maps synthetic ID, original codepoint sequence.
        /// IDs start at 0x110001 (one above Unicode max 0x10FFFF).
        grapheme_table: std.AutoHashMap(u32, []const u21),

        grapheme_reverse: std.AutoHashMap(u64, u32), // wyhash(cps) to id

        /// Next synthetic ID to assign. IDs are never reused, so a cell's ID
        /// stays valid across compaction.
        next_grapheme_id: u32,

        /// `grapheme_table` size that triggers the next `compactGraphemes`.
        grapheme_compact_at: u32 = grapheme_compact_min,

        cached_row: u16 = std.math.maxInt(u16),
        cached_row_slice: []Cell = &.{},

        // batching: bool = false,

        row_map_is_identity: bool = false,
        /// Whether the UK set shows `#` as £ (`Mapping.translate`): DECNRCM
        /// set or level 1. Both live in the Terminal, which keeps this in
        /// step; it is here because printing happens below it.
        uk_pound: bool = false,

        /// Net number of lines the ring head has advanced (full-screen
        /// scroll up) since screen creation. Region scrolls and reverse
        /// scrolls rotate `row_map` instead and do not change it.
        ///
        /// Used to detect scrollback drift or eviction when resolving stable selection
        /// anchors caputred earlier.
        total_lines_scrolled: i64 = 0,

        // FIXME: large configs such as max_scrollback = 10_000 and max_cols = 500
        // allocate huge cell rings (`rows * cols * @sizeOf(Cell)`).
        /// Allocates cell rings, `row_map`, and style/grapheme tables for `role`.
        /// `.alternate` allocates only the viewport ring (`alt_ring_rows`) and
        /// skips the reflow scratch buffer. Release with `deinit`.
        pub fn init(gpa: std.mem.Allocator, comptime role: Role) std.mem.Allocator.Error!Self {
            const use_scrollback = comptime (role == .primary and is_scrollback_used);
            const rows: usize = if (use_scrollback) primary_ring_rows else alt_ring_rows;

            const cells = try gpa.alignedAlloc(Cell, .@"64", rows * max_cols);
            // Zero only the initial active viewport capacity; scrollback rows
            // beyond `max_rows` stay untouched (virtual-only on mmap-backed
            // allocators) until `scrollUp` zeroes each row as it enters service.
            @memset(cells[0 .. max_rows * max_cols], Cell{});
            errdefer gpa.free(cells);

            const scratch_cells = if (comptime is_scrollback_used)
                if (comptime use_scrollback)
                    // `reflowBuffer` lazily zeroes each row it emits into `scratch`,
                    // so leaving these pages untouched keeps the 7 MiB ring virtual
                    // until a column-width reflow actually happens.
                    try gpa.alignedAlloc(Cell, .@"64", rows * max_cols)
                else
                    &[_]Cell{}
            else {};
            errdefer if (comptime use_scrollback) gpa.free(scratch_cells);

            var row_map = try gpa.alloc(u16, rows);
            errdefer gpa.free(row_map);
            for (0..rows) |i| row_map[i] = @intCast(i);

            const styles: Style.Table = try .init(gpa);

            return .{
                .styles = styles,
                .urls = UrlTable.init(gpa),
                .row_map = row_map,
                .cells = cells,
                .scratch_cells = scratch_cells,
                .ring_rows = @intCast(rows),
                .ring_mask = @intCast(rows - 1),
                .max_scrollback_rows = if (use_scrollback) @intCast(max_scrollback) else 0,
                .tab_stops = comptime defaultTabStops(),
                .scroll_bottom = default_scroll_bottom,
                .scrollback_used = if (is_scrollback_used) 0 else {},
                .viewport_offset = if (is_scrollback_used) 0 else {},
                .grapheme_arena = std.heap.ArenaAllocator.init(gpa),
                .grapheme_table = .init(gpa),
                .grapheme_reverse = .init(gpa),
                .next_grapheme_id = first_grapheme_id,
            };
        }

        /// Frees all cell rings, `row_map`, and style/grapheme tables allocated by `init`.
        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            allocator.free(self.cells);
            if (comptime is_scrollback_used) {
                if (self.scratch_cells.len > 0) allocator.free(self.scratch_cells);
            }
            allocator.free(self.row_map);
            self.styles.deinit(allocator);
            self.urls.deinit();
            self.grapheme_table.deinit();
            self.grapheme_reverse.deinit();
            self.grapheme_arena.deinit();
        }

        /// Maps logical row `r` (0 = top of active area) to a physical index
        /// in the ring buffer. It does not account for `viewport_offset`.
        ///
        /// Use `viewRow` in the renderer so scrollback is visible when
        /// user has scrolled up.
        pub inline fn physRow(self: *const Self, logical_row: usize) usize {
            const offset = if (self.row_map_is_identity or
                logical_row < self.row_map_lo or
                logical_row > self.row_map_hi)
                logical_row
            else
                self.row_map[logical_row];

            return (self.scroll_offset + offset) & self.ring_mask;
        }

        /// The cells that can be shown: each scrollback row, oldest first,
        /// then each active row, cut to the active columns. Every other
        /// cell of the ring is dead: rows and columns are cleared before
        /// they enter the screen (scroll, resize, reflow), so a dead cell's
        /// style and grapheme IDs refer to nothing and are neither kept
        /// alive nor checked. Each slice is valid until the screen changes.
        pub fn liveRows(self: *const Self) LiveRows {
            return .{ .screen = self };
        }

        pub const LiveRows = struct {
            screen: *const Self,
            index: usize = 0,

            /// Returns the next live row slice, or null when exhausted.
            pub fn next(it: *LiveRows) ?[]const Cell {
                const s = it.screen;
                const history: usize = if (comptime is_scrollback_used) s.scrollback_used else 0;
                if (it.index >= history + s.active_rows) return null;
                const phys = if (it.index < history)
                    (s.scroll_offset + s.ring_rows - history + it.index) & s.ring_mask
                else
                    s.physRow(it.index - history);
                it.index += 1;
                return s.cells[phys * max_cols ..][0..s.active_cols];
            }
        };

        /// Maps display row `r` to a physical ring-buffer index, accounting
        /// for `viewport_offset`.
        ///
        /// When `viewport_offset = 0`, equivalent to `physRow(r)`.
        /// When `viewport_offset = N`, the display origin is N rows before
        /// `scroll_offset`, so the user sees scrollback history.
        pub inline fn viewRow(self: *const Self, r: usize) usize {
            // With no scrollback, the viewport cannot be offset.
            if (comptime max_scrollback == 0) {
                return self.physRow(r);
            }

            const viewport_offset = self.viewport_offset;

            if (viewport_offset > 0 and r < viewport_offset) {
                // Displaying scrollback. The oldest visible row is
                // viewport_offset rows before scroll_offset.
                //
                // scroll_offset + ring_rows - viewport_offset + r
                // is equivalent to:
                //
                // scroll_offset - viewport_offset + r (mod ring_rows)
                return (self.scroll_offset +
                    self.ring_rows -
                    viewport_offset +
                    r) & self.ring_mask;
            }

            // This subtraction is safe because the branch above handled
            // every r < viewport_offset case.
            const logical = r - viewport_offset;

            // The active-area portion must use the normal logical-row mapping.
            return self.physRow(logical);
        }

        /// Const slice of `active_cols` cells for logical row `r`.
        /// For terminal logic (cursor movement, erase, etc.).
        pub inline fn row(self: *const Self, r: usize) []const Cell {
            return self.cells[self.physRow(r) * max_cols ..][0..self.active_cols];
        }

        /// Shared mutable row accessor.
        /// `mark_dirty = true`  → marks row `r` dirty (normal write path).
        /// `mark_dirty = false` → skips dirty mark (caller handles it, e.g. `dirty_rows = .full`).
        /// Full `max_cols` width is returned so callers can `@memset` the entire row.
        inline fn rowMutBase(self: *Self, r: usize, comptime mark_dirty: bool) []Cell {
            if (comptime mark_dirty) self.dirty_rows.set(r);
            return self.cells[self.physRow(r) * max_cols ..][0..max_cols];
        }

        /// Mutable slice of `max_cols` cells for logical row `r`. Marks row dirty.
        pub inline fn rowMut(self: *Self, r: usize) []Cell {
            return self.rowMutBase(r, true);
        }

        /// Mutable slice for logical row `r` without marking it dirty.
        /// Use only when the caller will mark the screen dirty via another
        /// mechanism (e.g. `dirty_rows = .full`). Never use this as the
        /// general write path, missing a dirty mark causes the renderer
        /// to skip the row silently.
        inline fn rowMutRaw(self: *Self, r: usize) []Cell {
            return self.rowMutBase(r, false);
        }

        /// Const slice of `active_cols` cells for display row `r`,
        /// accounting for `viewport_offset`. Used by `buildInstances`.
        pub inline fn displayRow(self: *const Self, r: usize) []const Cell {
            return self.cells[self.viewRow(r) * max_cols ..][0..self.active_cols];
        }

        /// Returns the LineAttr for display row `r` (accounting for viewport_offset).
        pub inline fn displayLineAttr(self: *const Self, r: usize) LineAttr {
            return self.line_attrs[self.viewRow(r)];
        }

        /// Shift In (SI / 0x0F): map GL to G0.
        ///
        /// Restores the default 7-bit character set mapping. Paired with `shiftOut`.
        /// Does NOT consume a pending single-shift — SS2/SS3 remain active until
        /// the next printable character is written.
        pub fn shiftIn(self: *Self) void {
            self.lockingShift(0, .gl);
        }

        /// Shift Out (SO / 0x0E): map GL to G1.
        ///
        /// Activates the G1 charset for 7-bit output. Commonly used to switch to
        /// DEC Special Graphics (box-drawing) when G1 is designated as `.dec_special`.
        /// Paired with `shiftIn`.
        pub fn shiftOut(self: *Self) void {
            self.lockingShift(1, .gl);
        }

        /// Single Shift 2 (SS2 / ESC N): use G2 for the next character only.
        ///
        /// Overrides GL for exactly one GL graphic (0x20..0x7E), then reverts.
        /// `Mapping.translate` consumes the shift on that character.
        /// Does not alter the persistent `gl` mapping.
        pub fn singleShift2(self: *Self) void {
            self.cursor.charset.ss = 2;
        }

        /// Single Shift 3 (SS3 / ESC O): use G3 for the next character only.
        ///
        /// Overrides GL for exactly one GL graphic (0x20..0x7E), then reverts.
        /// `Mapping.translate` consumes the shift on that character.
        /// Does not alter the persistent `gl` mapping.
        pub fn singleShift3(self: *Self) void {
            self.cursor.charset.ss = 3;
        }

        /// Locking shift: set GL or GR to the given slot (0–3 = G0–G3).
        pub fn lockingShift(self: *Self, slot: u2, comptime side: enum { gl, gr }) void {
            switch (side) {
                .gl => self.cursor.charset.gl = slot,
                .gr => self.cursor.charset.gr = slot,
            }
        }

        /// Designate a set (ESC ( X / ESC ) X / ESC * X / ESC + X).
        ///
        /// Assigns charset `cs` to slot `slot`:
        ///   0 = G0  (ESC ( X)
        ///   1 = G1  (ESC ) X)
        ///   2 = G2  (ESC * X)
        ///   3 = G3  (ESC + X)
        ///
        /// Does not change the active GL/GR mapping — call `shiftIn`/`shiftOut`
        /// or `singleShift2`/`singleShift3` to activate the newly designated charset.
        /// The new designation is saved/restored by `saveCursor`/`restoreCursor`
        /// because `Mapping` is part of `Cursor`.
        pub fn designateCharset(self: *Self, slot: u2, cs: Set) void {
            self.cursor.charset.setSlot(slot, cs);
        }

        /// Sets the line-width/height attribute (`ESC # 3..6`) for the cursor row.
        pub fn setLineAttr(self: *Self, attr: LineAttr) void {
            const phys = self.physRow(self.cursor.row);
            self.line_attrs[phys] = attr;
            self.dirty_rows.set(self.cursor.row);
        }

        /// DECALN (ESC # 8): fill the entire active area with 'E' for alignment testing.
        /// Resets cursor to home (0, 0) and marks all rows dirty.
        pub fn decaln(self: *Self) void {
            const fill = Cell{ .codepoint = 'E', .kind = .narrow };
            for (0..self.active_rows) |row_idx| {
                const r = self.rowMutRaw(@intCast(row_idx));
                @memset(r[0..self.active_cols], fill);
                self.dirty_rows.set(row_idx);
            }

            self.cursor.row = 0;
            self.cursor.col = 0;
            self.cursor.wrap_pending = false;
            self.bump();
        }

        /// Called by when Terminal.flushGrapheme() for multi-codepoint cluster (ZWJ sequences).
        /// Interns the sequences, assigns a synthetic ID > 0x10FFFF, stores it in the cell.
        pub fn putGrapheme(self: *Self, cps: []const u21, kind: CellKind) std.mem.Allocator.Error!void {
            const grapheme_id = try self.internGrapheme(cps);
            const stored_kind: CellKind = switch (kind) {
                .wide_left => .grapheme_wide,
                else => .grapheme,
            };
            self.writeChar(self.penCell(stored_kind, grapheme_id));
        }

        /// First synthetic ID assigned to interned grapheme clusters (one above
        /// Unicode's U+10FFFF maximum).
        const first_grapheme_id: u32 = 0x110000;

        /// Smallest intern table size at which compaction runs.
        pub const grapheme_compact_min: u32 = 4096;

        /// Hash key of a code point sequence in `grapheme_reverse`.
        pub fn graphemeKey(cps: []const u21) u64 {
            return std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(cps));
        }

        /// Returns the synthetic ID for `cps`, reusing an existing one when
        /// the stored sequence is equal. A hash hit is only a candidate: on
        /// a collision the newcomer gets an ID of its own with no reverse
        /// entry, so it is not deduplicated but never aliases the other.
        ///
        /// Table growth is bounded by `compactGraphemes`, which runs here
        /// before a new entry once the table reaches `grapheme_compact_at`.
        fn internGrapheme(self: *Self, cps: []const u21) std.mem.Allocator.Error!u32 {
            if (self.grapheme_table.count() >= self.grapheme_compact_at) self.compactGraphemes();
            const gop = try self.grapheme_reverse.getOrPut(graphemeKey(cps));
            if (gop.found_existing) {
                const stored = self.grapheme_table.get(gop.value_ptr.*) orelse {
                    // Stale reverse entry: take it over.
                    gop.value_ptr.* = try self.addGrapheme(cps);
                    return gop.value_ptr.*;
                };
                if (std.mem.eql(u21, stored, cps)) return gop.value_ptr.*;
                return self.addGrapheme(cps); // collision
            }
            errdefer self.grapheme_reverse.removeByPtr(gop.key_ptr);
            gop.value_ptr.* = try self.addGrapheme(cps);
            return gop.value_ptr.*;
        }

        /// Bounds the intern table: rebuilds it from the clusters still
        /// referenced by a live cell (`liveRows`), keeping their IDs, and
        /// frees everything else. The next run is
        /// set at twice the live count (at least `grapheme_compact_min`), so
        /// the table stays within 2x the live clusters and the O(cells) scan
        /// is amortized over at least as many new interns. On allocation
        /// failure the old table is kept and the next try is postponed.
        fn compactGraphemes(self: *Self) void {
            self.rebuildGraphemes() catch {
                self.grapheme_compact_at = self.grapheme_table.count() *| 2;
                return;
            };
            self.grapheme_compact_at = @max(grapheme_compact_min, self.grapheme_table.count() *| 2);
        }

        fn rebuildGraphemes(self: *Self) std.mem.Allocator.Error!void {
            const gpa = self.grapheme_table.allocator;
            var arena = std.heap.ArenaAllocator.init(self.grapheme_arena.child_allocator);
            errdefer arena.deinit();
            var table = std.AutoHashMap(u32, []const u21).init(gpa);
            errdefer table.deinit();
            var reverse = std.AutoHashMap(u64, u32).init(gpa);
            errdefer reverse.deinit();

            var rows = self.liveRows();
            while (rows.next()) |cells| for (cells) |cell| {
                if (!cell.kind.isGrapheme()) continue;
                const cps = self.grapheme_table.get(cell.codepoint) orelse continue;
                const gop = try table.getOrPut(cell.codepoint);
                if (gop.found_existing) continue;
                gop.value_ptr.* = try arena.allocator().dupe(u21, cps);
                const rev = try reverse.getOrPut(graphemeKey(cps));
                if (!rev.found_existing) rev.value_ptr.* = cell.codepoint;
            };

            self.grapheme_table.deinit();
            self.grapheme_reverse.deinit();
            self.grapheme_arena.deinit();
            self.grapheme_table = table;
            self.grapheme_reverse = reverse;
            self.grapheme_arena = arena;
        }

        /// Stores a copy of `cps` under a fresh ID, without a reverse entry.
        fn addGrapheme(self: *Self, cps: []const u21) std.mem.Allocator.Error!u32 {
            const owned = try self.grapheme_arena.allocator().dupe(u21, cps);
            const id = self.next_grapheme_id;
            try self.grapheme_table.put(id, owned);
            self.next_grapheme_id += 1;
            return id;
        }

        /// The ID of `style` in this screen's table. When the table is full,
        /// sweeps it if due and retries, else falls back to the nearest
        /// live style, so no ID in use ever changes (ADR 0005).
        pub fn internStyle(self: *Self, style: Style) Style.Id {
            if (self.styles.intern(style)) |id| return id;
            if (self.styles.sweepDue()) {
                self.sweepStyles();
                if (self.styles.intern(style)) |id| return id;
            }
            return self.styles.nearest(style);
        }

        /// The ID of an OSC 8 URI in this screen's table. When the table is
        /// full, sweeps unused styles and URIs in the same mark pass once it
        /// is due, then retries; a link is dropped only if every slot is
        /// still live (ADR 0012). Sets the pen link.
        pub fn setHyperlink(self: *Self, uri: []const u8) void {
            const id = self.urls.intern(uri) orelse blk: {
                if (!self.urls.sweepDue()) return;
                self.sweepStyles();
                break :blk self.urls.intern(uri) orelse return;
            };
            self.cursor.attr.colors = self.cursor.attr.colors.withLink(id);
            self.internPen();
        }

        /// Clears the pen's OSC 8 link without touching the colors.
        pub fn clearHyperlink(self: *Self) void {
            if (self.cursor.attr.colors.linkId() == 0) return;
            self.cursor.attr.colors = self.cursor.attr.colors.withLink(0);
            self.internPen();
        }

        /// Refreshes the pen's cached IDs from `cursor.attr.colors`. Call
        /// after every change to the colors (SGR, DECRC).
        pub fn internPen(self: *Self) void {
            const attr = &self.cursor.attr;
            // Default colors (SGR 0, a default background) are common and
            // need no lookup; checked here so they cost no call (measured
            // with `bench-term`, ADR 0005). `id` is stored before the
            // second intern, so a sweep in it keeps the new ID.
            attr.id = if (attr.colors.isDefault()) Style.Table.default_id else self.internStyle(attr.colors);
            attr.blank_id = if (attr.colors.bg == Style.default_key)
                Style.Table.default_id
            else if (attr.colors.fg == Style.default_key and attr.colors.underline == Style.default_key)
                attr.id
            else
                self.internStyle(.{ .bg = attr.colors.bg });
        }

        /// The background-only style of `id`, for a blank written next to
        /// a cell drawn with `id` (splitting a wide character). Usually the
        /// pen's own.
        fn blankFor(self: *Self, id: Style.Id) Style.Id {
            if (id == self.cursor.attr.id) return self.cursor.attr.blank_id;
            return self.internStyle(.{ .bg = self.styles.get(id).bg });
        }

        /// Frees every style no live cell (`liveRows`) and no pen ID refers
        /// to. O(live cells): 1.4 ms with the default ring full at 220
        /// columns, 26 us for a 50x120 screen without history (ReleaseFast).
        fn sweepStyles(self: *Self) void {
            var in_use: Style.Table.InUse = .initEmpty();
            var urls_in_use: UrlTable.InUse = .initEmpty();
            var rows = self.liveRows();
            while (rows.next()) |cells| for (cells) |cell| {
                in_use.set(cell.style);
                const link = self.styles.get(cell.style).linkId();
                if (link != 0) urls_in_use.set(link);
            };
            in_use.set(self.cursor.attr.id);
            in_use.set(self.cursor.attr.blank_id);
            // Both cached styles can carry link bits: `withLink` packs them
            // into the background key as well, so a blank style may hold one.
            for ([_]Style.Id{ self.cursor.attr.id, self.cursor.attr.blank_id }) |id| {
                const link = self.styles.get(id).linkId();
                if (link != 0) urls_in_use.set(link);
            }
            const pen_link = self.cursor.attr.colors.linkId();
            if (pen_link != 0) urls_in_use.set(pen_link);
            const saved_link = self.saved_cursor.colors.linkId();
            if (saved_link != 0) urls_in_use.set(saved_link);
            _ = self.styles.sweep(&in_use);
            self.urls.sweep(&urls_in_use);
        }

        /// Returns the interned code point sequence for synthetic `id`, or null if absent.
        pub fn getGrapheme(self: *const Self, id: u32) ?[]const u21 {
            std.debug.assert(id > 0x10FFFF); // synthetic IDs only
            return self.grapheme_table.get(id);
        }

        /// Longest cluster `attachCombining` builds; matches InputEngine.
        pub const max_cluster_len = 16;

        /// Appends a zero-width code point (combining mark, ZWJ, variation
        /// selector) to the cluster of the cell written last, interning the
        /// result as a grapheme. The cell is the one left of the cursor, or
        /// the cursor cell itself while a wrap is pending; a `wide_right`
        /// half resolves to its `wide_left`. The cell keeps its width, colors
        /// and attributes; the cursor does not move.
        ///
        /// Dropped when there is no previous cell (column 0 with no pending
        /// wrap), the cell is empty, the cluster already holds
        /// `max_cluster_len` code points, or interning fails.
        pub fn attachCombining(self: *Self, cp: u21) void {
            const prev_col: usize = if (self.cursor.wrap_pending)
                self.cursor.col
            else if (self.cursor.col > 0)
                self.cursor.col - 1
            else
                return;

            const row_mut = self.rowMutRaw(self.cursor.row);
            var col = prev_col;
            if (row_mut[col].kind == .wide_right and col > 0) col -= 1;
            const prev = &row_mut[col];

            var buf: [max_cluster_len]u21 = undefined;
            var len: usize = 0;
            switch (prev.kind) {
                .narrow, .wide_left => {
                    buf[0] = std.math.cast(u21, prev.codepoint) orelse return;
                    len = 1;
                },
                .grapheme, .grapheme_wide => {
                    const cps = self.getGrapheme(prev.codepoint) orelse return;
                    if (cps.len >= buf.len) return;
                    @memcpy(buf[0..cps.len], cps);
                    len = cps.len;
                },
                .empty, .wide_right => return,
            }
            buf[len] = cp;
            len += 1;

            const id = self.internGrapheme(buf[0..len]) catch |err| {
                log.warn("attachCombining failed: {}", .{err});
                return;
            };
            prev.kind = if (prev.kind.isWideLeft()) .grapheme_wide else .grapheme;
            prev.codepoint = id;
            self.markDirty(self.cursor.row);
        }

        /// Resolves a Cell to the single codepoint that should represent it for
        /// word-classification and text-extraction purposes. This is the one place
        /// that knows how to interpret from cell.codepoint differently depending on
        /// cell.kind, nothing else should branch on cell.kind for this purposes.
        fn resolveCodepoint(self: *const Self, cell: Cell) u21 {
            const fallback = ' ';
            return switch (cell.kind) {
                .empty => fallback,
                .narrow, .wide_left => std.math.cast(u21, cell.codepoint) orelse fallback,
                .grapheme, .grapheme_wide => blk: {
                    const cps = self.getGrapheme(cell.codepoint) orelse break :blk fallback;
                    // Use the cluster's base codepoint (first cp) for classification/copy
                    // combining marks/ZWJ-joined codepoints after it don't change word-ness.
                    break :blk if (cps.len > 0) cps[0] else fallback;
                },
                // Second half of a wide character: carries no independent codepoint.
                // Treat as automatically joining whatever the .wide_left classified as,
                // by returning a sentinel the caller special-cases, OR simply return
                // the same class as blank so it never breaks a run on its own.
                .wide_right => fallback,
            };
        }

        /// Cell width of `cp`, with the same table and ambiguous-width
        /// policy as the UTF-8 path (`InputEngine`), so a code point gets
        /// the same width however it reaches the screen.
        inline fn width(cp: u21) wc.Width {
            if (cp < 0x80) return .narrow; // printable ASCII; C0 never gets here
            return wc.wcwidth(cp, option.ambiguous_width);
        }

        /// Write a raw codepoint from the PTY stream at the cursor position.
        ///
        /// This is the dispatcher's entry point for printable characters. It applies the active
        /// charset translation (G0–G3 via GL, or a pending single-shift) before delegating to
        /// writeChar().
        ///
        /// The dispatcher must not call writeChar directly for printable characters, charset state
        /// is fully encapsulated here. The dispatcher is responsible for calling the charset-
        /// designating methods (designateCharset, shiftIn, shiftOut, singleShift2, singleShift3)
        /// for the corresponding escape sequences.
        pub inline fn putChar(self: *Self, cp: u21) void {
            self.putMapped(self.translate(cp));
        }

        /// Write a codepoint that has already been through GL or GR.
        pub inline fn putMapped(self: *Self, translated: u21) void {
            const kind: CellKind = switch (width(translated)) {
                .wide => .wide_left,
                // Unassigned and other non-printing code points still take
                // a cell, so the cursor and the app agree on the column.
                .narrow, .control => .narrow,
                .zero => {
                    // Zero-width: extend the previous cell's cluster.
                    // NOTE: last_char is NOT updated, REP repeats graphic chars only.
                    self.attachCombining(translated);
                    return;
                },
            };
            self.writeChar(self.penCell(kind, translated));
            self.last_char = translated;
        }

        /// A cell drawn with the pen: its colors and attribute flags.
        inline fn penCell(self: *const Self, kind: CellKind, codepoint: u32) Cell {
            return .{ .kind = kind, .codepoint = codepoint, .style = self.cursor.attr.id, .flags = self.cursor.attr.flags };
        }

        /// An empty cell for erasing: the pen's background, default
        /// foreground and no flags (background color erase).
        inline fn blankCell(self: *const Self) Cell {
            return .{ .style = self.cursor.attr.blank_id };
        }

        /// After an edit cut or moved cells at the boundary just before
        /// column `col` of `cells` (a row's active columns; `col` may be
        /// `cells.len`, the row's end), blanks the half of a wide character
        /// whose other half is gone.
        inline fn repairWideBoundary(self: *const Self, cells: []Cell, col: usize) void {
            if (col < cells.len and cells[col].kind == .wide_right and
                (col == 0 or !cells[col - 1].kind.isWideLeft()))
            {
                cells[col] = self.blankCell();
            }
            if (col > 0 and cells[col - 1].kind.isWideLeft() and
                (col == cells.len or cells[col].kind != .wide_right))
            {
                cells[col - 1] = self.blankCell();
            }
        }

        /// Maps `cp` through the active charset (GL, or a pending single
        /// shift). The shift ends only when `cp` is a GL graphic.
        inline fn translate(self: *Self, cp: u21) u21 {
            if (self.cursor.charset.isIdentity()) {
                @branchHint(.likely);
                return cp;
            }
            return self.cursor.charset.translate(cp, self.uk_pound);
        }

        /// Writes a slice of 7-bit printable ASCII bytes, taking the SIMD bulk path when possible.
        pub inline fn putChars(self: *Self, bytes: []const u8) void {
            // Bulk path only valid when every byte maps 1:1 to a narrow ASCII cell:
            // charset identity, no pending single-shift, no insert-mode shifting.
            if (self.cursor.charset.isIdentity() and !self.mode.insert) {
                @branchHint(.likely);
                self.putCharsFast(bytes);
                return;
            }

            // Slow path: translation, single-shift, or insert-mode semantics may
            // vary per byte (e.g. ss only applies to the *first* character then
            // resets) -- fall back to the fully general per-char logic.
            for (bytes) |b| self.putChar(b);
        }

        /// Marks the cursor row as continuing onto the next one. Called
        /// just before every automatic wrap.
        inline fn markSoftWrap(self: *Self) void {
            self.rowMutRaw(self.cursor.row)[self.active_cols - 1].wrapped = true;
        }

        /// Wraps the line a pending autowrap left the cursor on: marks it
        /// dirty and soft-wrapped, then moves to the start of the next line.
        /// The row is marked dirty here because `markSoftWrap` doesn't, and
        /// an earlier `feed` may already have published it.
        inline fn resolveDeferredWrap(self: *Self) void {
            self.dirty_rows.set(self.cursor.row);
            self.markSoftWrap();
            self.cursor.wrap_pending = false;
            self.advanceLine();
        }

        /// Moves the cursor to column 0 of the next line for an automatic
        /// wrap: scrolls the region up at its bottom margin, moves down
        /// elsewhere, and stays on the last row outside the region.
        inline fn advanceLine(self: *Self) void {
            self.cursor.col = 0;
            const cr = @as(usize, self.cursor.row);
            if (cr == @as(usize, self.scroll_bottom)) {
                _ = self.scrollUpImpl(1);
            } else if (cr + 1 < self.active_rows) {
                self.cursor.row = @intCast(cr + 1);
            }
        }

        fn putCharsFast(self: *Self, bytes_in: []const u8) void {
            var bytes = bytes_in;

            while (bytes.len > 0) {
                // Deferred wrap must still be resolved before this row is valid,
                // exactly like writeChar does for a single cell.
                if (self.cursor.wrap_pending) self.resolveDeferredWrap();

                const row_mut = self.rowMutRaw(self.cursor.row);
                const cursor_col = @as(usize, self.cursor.col);
                const avail = self.active_cols - cursor_col;
                const n = @min(bytes.len, avail);

                // Boundary guard: only the *first* cell of this batch can be
                // overwriting an orphaned wide-right placeholder from a
                // pre-existing wide char to its left.
                if (row_mut[cursor_col].kind == .wide_right and cursor_col > 0) {
                    row_mut[cursor_col - 1] = self.blankCell();
                }

                const base_u64: u64 = @bitCast(self.penCell(.narrow, 0));
                const vector_len = 8;
                const CellVector = @Vector(vector_len, u64);
                const base_vec: CellVector = @splat(base_u64);

                var k: usize = 0;
                while (k + vector_len <= n) : (k += vector_len) {
                    const chunk_bytes: @Vector(vector_len, u8) = bytes[k..][0..vector_len].*;
                    const codepoints: CellVector = chunk_bytes;
                    const cells_u64: CellVector = codepoints | base_vec;
                    const dest_ptr: *[vector_len]Cell = row_mut[cursor_col + k ..][0..vector_len];
                    @as(*align(@alignOf(Cell)) [vector_len]u64, @ptrCast(dest_ptr)).* = cells_u64;
                }

                while (k < n) : (k += 1) {
                    const b = bytes[k];
                    row_mut[cursor_col + k] = @bitCast(base_u64 | @as(u64, b));
                }

                // If the cell just past the written range was a wide-left's
                // right-half placeholder, and we didn't overwrite it, it's now
                // orphaned from the left -- blank it. Only check the single
                // boundary cell, not every interior cell.
                if (cursor_col + n < self.active_cols and
                    row_mut[cursor_col + n].kind == .wide_right)
                {
                    row_mut[cursor_col + n] = self.blankCell();
                }

                self.dirty_rows.set(self.cursor.row); // once per row, not once per byte
                self.last_char = bytes[n - 1];

                bytes = bytes[n..];

                if (n == avail) {
                    // Filled the row exactly (or ran out of room): set wrap_pending
                    // instead of eagerly wrapping, matching writeChar's boundary
                    // behavior when next_col > active_cols.
                    self.cursor.col = @intCast(self.active_cols - 1);
                    self.cursor.wrap_pending = self.mode.auto_wrap;
                    if (bytes.len == 0) return;

                    if (!self.mode.auto_wrap) {
                        // DECAWM off: every remaining byte overwrites the
                        // last column in turn, so only the final one stays.
                        const last = bytes[bytes.len - 1];
                        row_mut[self.active_cols - 1].codepoint = last;
                        self.last_char = last;
                        return;
                    }
                    // More bytes remain: force the wrap now so the loop can continue
                    // writing into the next row on the next iteration.
                    self.resolveDeferredWrap();
                } else {
                    self.cursor.col = @intCast(cursor_col + n);
                }
            }
        }

        /// Writes a printable code point whose `kind` (narrow or wide_left) is already known.
        pub inline fn putCharKind(self: *Self, cp: u21, kind: CellKind) void {
            const translated = self.translate(cp);
            // wc == 0 (combining) is impossible for CJK/ASCII callers, skip that branch
            self.writeChar(self.penCell(kind, translated));
            self.last_char = translated;
        }

        inline fn currentRow(self: *Self) []Cell {
            if (self.cursor.row != self.cached_row) {
                self.cached_row = self.cursor.row;
                self.cached_row_slice = self.rowMut(self.cursor.row);
            }
            return self.cached_row_slice;
        }

        /// Write a pre-built cell at the cursor position and advance the cursor.
        ///
        /// This is the internal write path. Callers must supply a fully resolved
        /// `Cell` (codepoint, width, attr). For PTY printable characters, use
        /// `putChar` instead, it handles charset translation and `wcwidth` lookup.
        ///
        /// Handles combining characters, deferred wraps, insert mode shifts,
        /// split wide character guards, end-of-row wrapping, and continuation placeholders.
        pub inline fn writeChar(self: *Self, cell: Cell) void {
            std.debug.assert(cell.kind != .empty and cell.kind != .wide_right);

            if (self.cursor.wrap_pending) self.resolveDeferredWrap();

            const kind: CellKind = cell.kind;
            const cursor_col = @as(usize, self.cursor.col);

            // Fetch row_mut AFTER deferred wrap, cursor.row may have changed.
            const row_mut = self.currentRow();

            // When the shift happens, the wide character under the cursor
            // moves right and the cursor cell is a stale copy until it is
            // overwritten. Blanking "its" other half would erase the moved
            // half and leave the partner behind. The repairs after the
            // write see the row as it will stand.
            var shifted = false;
            if (self.mode.insert) {
                const shift = kind.columnSpan();
                if (cursor_col + shift < self.active_cols) {
                    std.mem.copyBackwards(
                        Cell,
                        row_mut[cursor_col + shift .. self.active_cols],
                        row_mut[cursor_col .. self.active_cols - shift],
                    );
                    shifted = true;
                }
                // A wide character pushed past the end loses its right half.
                self.repairWideBoundary(row_mut[0..self.active_cols], self.active_cols);
            }

            const self_kind = row_mut[cursor_col].kind;
            const is_wide = kind.isWideLeft();

            const needs_blank_left_half = (self_kind == .wide_right and cursor_col > 0);

            // Wide char or grapheme wide at last column
            const wide_at_end = (is_wide and cursor_col + 1 >= self.active_cols);

            // DECAWM off: a wide char has no room and may not wrap, so it is
            // dropped and the cursor stays (xterm).
            if (wide_at_end and !self.mode.auto_wrap) return;

            // Split-wide-char: right slot currently contains left-half of another wide char
            const needs_blank_right_of_right: bool = blk: {
                // the wide_at_end guard in the blk is technically redundant since the
                // if (wide_at_end) { ... return; } fires before needs_blank_right_of_right
                // is ever used. But it's a good defensive guard, it prevents the load even
                // if the code is ever reordered. So Keep it.
                if (!is_wide or wide_at_end) break :blk false; // defer the load
                if (cursor_col + 2 >= self.active_cols) break :blk false;
                const right_kind = row_mut[cursor_col + 1].kind; // only loaded when is_wide
                break :blk right_kind.isWideLeft();
            };

            const needs_blank_right_of_self: bool = blk: {
                if (is_wide) break :blk false; // mutually exclusive with wide path
                break :blk (self_kind.isWideLeft() and cursor_col + 1 < self.active_cols);
            };

            // Stores only after predicates are ready

            // Split-wide-char guard: overwriting a right-half placeholder
            // Blank the orphaned left half so the renderer doesn't see a
            // dangling wide cell.
            if (!shifted and needs_blank_left_half) {
                row_mut[cursor_col - 1] = Cell{ .style = self.blankFor(cell.style) };
            }

            // Wide char or grapheme wide at last column
            // No room for the right-half placeholder, fill this column with a blank,
            // wrap inline, then place the wide char at column 0 of the new row_mut.
            if (wide_at_end) {
                const old_row = self.cursor.row;
                row_mut[cursor_col] = Cell{ .style = self.blankFor(cell.style), .wrapped = true };

                // The blank above carries the soft-wrap flag.
                self.advanceLine();

                // Re-fetch row_mut after potential scroll (ring buffer may have advanced).
                const new_row_mut = self.rowMutBase(self.cursor.row, false);
                new_row_mut[0] = cell;
                new_row_mut[1] = cell.rightHalf();
                // Column 1 may have held the left half of a pair; its right
                // half at column 2 is now alone. A one- or two-column row
                // has no column 2 (on one column, 1 is the parked half).
                if (self.active_cols > 2) self.repairWideBoundary(new_row_mut[0..self.active_cols], 2);

                self.dirty_rows.set(old_row); // old row got a blank
                self.dirty_rows.set(self.cursor.row); // new row got the wide char

                // bounds-check cursor advance, after writing the wide char at col 0
                // and right-half at col 1, if active_cols == 2, col 2 is out of bounds
                // and wrap_pending should be set (same pattern as the normal cursor
                // advance at the bottom of the function).
                const next: usize = 2;
                if (next >= self.active_cols) {
                    self.cursor.col = @intCast(self.active_cols - 1);
                    self.cursor.wrap_pending = self.mode.auto_wrap;
                } else {
                    self.cursor.col = 2;
                    self.cursor.wrap_pending = false;
                }
                return;
            }

            // Split-wide-char guard our right-half slot contains a left-half
            // of another wide char, blank its orphaned right half.
            if (!shifted and needs_blank_right_of_right) {
                @branchHint(.unlikely);
                row_mut[cursor_col + 2] = Cell{ .style = self.blankFor(cell.style) };
            }

            if (!shifted and needs_blank_right_of_self) {
                @branchHint(.unlikely);
                row_mut[cursor_col + 1] = Cell{ .style = self.blankFor(cell.style) };
            }

            // Write the cell
            row_mut[cursor_col] = cell;
            self.dirty_rows.set(self.cursor.row);

            if (is_wide) {
                row_mut[cursor_col + 1] = cell.rightHalf();
            }
            if (self.mode.insert) {
                const cells = row_mut[0..self.active_cols];
                // The cursor, in case the write landed on one half, and the
                // first shifted cell, in case a pair moved or fell off.
                self.repairWideBoundary(cells, cursor_col);
                self.repairWideBoundary(cells, cursor_col + kind.columnSpan());
            }

            // Advance cursor
            const next_col = cursor_col + cell.kind.columnSpan();
            if (next_col >= self.active_cols) {
                self.cursor.col = @intCast(self.active_cols - 1);
                self.cursor.wrap_pending = self.mode.auto_wrap;
            } else {
                self.cursor.col = @intCast(next_col);
            }
        }

        /// Repeat the last graphic character n times (REP / CSI Ps b).
        ///
        /// Repeats the last character written by `putChar`, using the **current**
        /// cursor attributes (not the attributes of the original character).
        /// n=0 is treated as n=1 (ECMA-48 default parameter rule).
        /// No-op if no character has been written yet (last_char == 0).
        /// Does NOT update last_char only putChar does.
        pub fn repeatChar(self: *Self, n: usize) void {
            if (self.last_char == 0) return;

            // last_char is always a plain codepoint, never a grapheme ID.
            // putChar sets self.last_char = translated where translated is
            // the charset-translated codepoint.
            //
            // Grapheme sequences (ZWJ etc.) go through a different path and
            // don't update last_char. So repeatChar only ever produces
            // .narrow or .wide_left cells, .grapheme and .grapheme_wide
            // are never needed here.
            //
            // This matches the ECMA-48 REP spec (repeats the last graphic character,
            // not a composed sequence).
            const kind: CellKind = switch (width(self.last_char)) {
                .wide => .wide_left,
                .narrow => .narrow,
                // guard: combining or non-printable (last_char should never be these)
                .zero, .control => return,
            };
            const count = @max(n, 1);

            for (0..count) |_| {
                self.writeChar(self.penCell(kind, self.last_char));
            }

            // last_char is intentionally not updated here.
        }

        /// Scans left/right from `col` on the given anchor's row, extending while
        /// `canJoin` holds against the clicked cell's class. Returns the inclusive
        /// `[left, right]` column bounds.
        pub fn wordsBoundsAt(
            self: *const Self,
            classifier: *const Classifier,
            anchor: i64,
            col: u16,
            join_option: Classifier.JoinOption,
        ) struct { u16, u16 } {
            const row_cells = self.rowCellsAtAnchor(anchor);

            // If click landed on the right half of a wide char, snap to its left half so origin
            // classification reflects the actual glyph, not a meaningless placeholder.
            const origin_col: u16 = if (row_cells[col].kind == .wide_right and col > 0) col - 1 else col;
            const origin_cp = self.resolveCodepoint(row_cells[origin_col]);
            const origin_class = classifier.classify(origin_cp);

            var left: u16 = origin_col;
            while (left > 0) {
                // .wide_right is never an independent boundary — it's transparent,
                // always paired with the .wide_left immediately before it.
                if (row_cells[left - 1].kind == .wide_right) {
                    left -= 1;
                    continue;
                }
                const cp = self.resolveCodepoint(row_cells[left - 1]);
                const class = classifier.classify(cp);
                if (!origin_class.canJoin(class, join_option)) break;
                left -= 1;
            }

            const max_col = self.active_cols - 1;
            var right: u16 = origin_col;
            while (right < max_col) {
                if (row_cells[right + 1].kind == .wide_right) {
                    right += 1;
                    continue;
                }
                const cp = self.resolveCodepoint(row_cells[right + 1]);
                const class = classifier.classify(cp);
                if (!origin_class.canJoin(class, join_option)) break;
                right += 1;
            }

            return .{ left, right };
        }

        /// Write a cell. Bounds-checked; silently ignores out-of-range writes.
        /// Does NOT handle `wrap_pending` or insert_mode, use `writeChar()` for that.
        pub inline fn setCell(self: *Self, r: usize, c: usize, cell: Cell) void {
            if (r >= self.active_rows or c >= self.active_cols) {
                @branchHint(.cold);
                return;
            }
            self.rowMut(r)[c] = cell;
        }

        /// Returns the `max_cols`-wide cell slice for the given anchor row, where
        /// anchor space is defined the same way as Position.row:
        ///
        /// anchor = display_row_at_capture - viewport_offset_at_capture
        ///
        /// i.e. anchor 0 is the top of the *live* active area (viewport_offset == 0),
        /// negative anchors reach into scrollback.
        ///
        /// Unlike `rowMut`/`row` (which take a logical row bounded to the active area)
        /// or `displayRow` (which is viewport-relative and bounded to `active_rows`),
        /// this accessor is independent of both `viewport_offset` and `active_rows`,
        /// it resolves directly against `scroll_offset`, so it stays correct regardless
        /// of where the user has currently scrolled to.
        ///
        /// Caller must ensure `anchor >= -scrollback_used_signed` (i.e. not requesting an
        /// already-evicted row), this is not checked here; use `resolveAnchor`'s eviction
        /// guard before calling this.
        inline fn rowCellsAtAnchor(self: *const Self, anchor: i64) []const Cell {
            if (anchor >= 0) {
                std.debug.assert(anchor < @as(i64, @intCast(max_rows)));
                return self.cells[self.physRow(@intCast(anchor)) * max_cols ..][0..max_cols];
            } else if (comptime is_scrollback_used) {
                const back_i64 = -anchor;

                std.debug.assert(
                    back_i64 <= @as(i64, @intCast(self.scrollback_used)),
                );

                const back: usize = @intCast(back_i64);

                // Negative anchors bypass row_map because scrollback is in
                // fixed physical ring order.
                const phys = (self.scroll_offset -% back) & self.ring_mask;
                return self.cells[phys * max_cols ..][0..max_cols];
            } else {
                unreachable;
            }
        }

        /// Single-cell accessor built on `rowCellsAtAnchor`, mirroring `cellAt`'s
        /// signature but in anchor space instead of active-area-relative space.
        pub inline fn cellAtAnchor(self: *const Self, anchor: i64, c: usize) Cell {
            return self.rowCellsAtAnchor(anchor)[c];
        }

        /// Read a cell. Caller must ensure `row` and `col` are in bounds.
        pub inline fn cellAt(self: *const Self, r: usize, c: usize) Cell {
            return self.cells[self.physRow(r) * max_cols + c];
        }

        /// Signal that visible state has changed. The renderer rebuilds the
        /// instance buffer on the next frame when it sees a new generation.
        pub inline fn bump(self: *Self) void {
            self.generation +%= 1;
        }

        /// Mark a single logical row dirty and bump generation.
        /// Use this for single-row mutations (cursor move, cell write, etc.).
        /// For bulk operations, call dirty_rows.set() in a loop then bump() once.
        pub inline fn markDirty(self: *Self, r: usize) void {
            self.dirty_rows.set(r);
            self.bump();
        }

        /// Returns the effective top row for cursor positioning.
        /// In DECOM (origin mode), the cursor is relative to `scroll_top`.
        pub inline fn effectiveTop(self: *const Self) usize {
            return if (self.cursor.origin) self.scroll_top else 0;
        }

        /// Fills logical row `r` with `blank` across the active columns.
        /// Marks nothing dirty.
        inline fn clearRow(self: *Self, r: usize, blank: Cell) void {
            self.clearPhysRow(self.physRow(r), blank);
        }

        /// `clearRow` for physical row `phys`, for callers that already
        /// resolved it. Callers build `blank` from the style alone, so the
        /// default style means `Cell{}`, which `zeroRow` fills fastest.
        inline fn clearPhysRow(self: *Self, phys: usize, blank: Cell) void {
            const cells = self.cells[phys * max_cols ..][0..self.active_cols];
            if (blank.style == Style.Table.default_id) {
                zeroRow(cells.ptr, cells.len);
            } else {
                @branchHint(.unlikely);
                @memset(cells, blank);
            }
        }

        fn setDirtyAll(self: *Self) void {
            if (comptime max_rows <= @bitSizeOf(usize)) {
                self.dirty_rows.mask = ~@as(std.meta.Int(.unsigned, max_rows), 0);
            } else {
                inline for (0..self.dirty_rows.masks.len) |i| {
                    self.dirty_rows.masks[i] = if (i < self.dirty_rows.masks.len - 1)
                        std.math.maxInt(usize)
                    else
                        @TypeOf(self.dirty_rows).last_item_mask;
                }
            }
        }

        /// Rotates `row_map[lo..hi+1]` by `amount` in the given direction.
        ///
        /// `left`  : element at `lo + amount` becomes the new first element
        ///           (matches `std.mem.rotate`'s native semantics — used by
        ///           scrollUp/deleteLines, which shift content toward `lo`).
        /// `right` : mirror image — used by scrollDown/insertLines, which shift
        ///           content toward `hi`.
        ///
        /// Also lazily materializes the full identity map on first mutation
        /// (once per lifecycle, not once per call). No-op rotations (amount == 0
        /// or amount % len == 0) skip the identity materialization entirely.
        fn rotateRowMapRegion(
            self: *Self,
            affected_lo: usize,
            affected_hi: usize,
            amount: usize,
            comptime direction: Rotation,
        ) void {
            std.debug.assert(affected_lo <= affected_hi);
            std.debug.assert(affected_hi < self.active_rows);

            const len = affected_hi - affected_lo + 1;
            const normalized = amount % len;

            // no-op rotation: skip initialization + generation bump
            if (normalized == 0) return;

            // Materialize the full identity map (not just[lo..hi]) on first use,
            // exactly once per lifecycle/reset, this only runs while
            // row_map_is_identity is still true, so repeated calls are free.
            if (self.row_map_is_identity) {
                for (0..self.active_rows) |i| self.row_map[i] = @intCast(i);
                self.row_map_is_identity = false;

                self.row_map_lo = @intCast(affected_lo);
                self.row_map_hi = @intCast(affected_hi);
            } else {
                self.row_map_lo = @min(self.row_map_lo, @as(u16, @intCast(affected_lo)));
                self.row_map_hi = @max(self.row_map_hi, @as(u16, @intCast(affected_hi)));
            }

            const slice = self.row_map[affected_lo .. affected_hi + 1];

            // Number of elements that need to be temporarily saved.
            const k = @min(normalized, len - normalized);

            // Whether the optimized operation should be a left rotation.
            //
            // Examples:
            //   left by 1  -> left by 1
            //   left by 22 in len 23 -> right by 1
            //   right by 1 -> right by 1
            //   right by 22 in len 23 -> left by 1

            const use_left_rotation = switch (direction) {
                .left => normalized <= len / 2,
                .right => normalized > len / 2,
            };

            // Scrolls move few rows, so save the shorter side and shift the
            // rest with one memmove. `std.mem.rotate` (three reversals) for
            // every case measured 2x the instructions and 2.6x the time per
            // one-row region scroll (`bench-term` scroll/alt/bottom_region
            // 19.0 vs 52.5 ns, #73).
            const small_k_threshold = 64;
            if (k <= small_k_threshold) {
                var scratch: [small_k_threshold]u16 = undefined;

                if (use_left_rotation) {
                    // Rotate left by k:
                    //
                    // [A B C D] -> [C D A B]
                    //
                    // Save A B, shift C D forward, restore A B at the end.
                    @memcpy(
                        scratch[0..k],
                        slice[0..k],
                    );

                    @memmove(
                        slice[0 .. len - k],
                        slice[k..len],
                    );

                    @memcpy(
                        slice[len - k .. len],
                        scratch[0..k],
                    );
                } else {
                    // Rotate right by k:
                    //
                    // [A B C D] -> [C D A B]
                    //
                    // Save C D, shift A B backward, restore C D at the front.
                    @memcpy(
                        scratch[0..k],
                        slice[len - k .. len],
                    );

                    @memmove(
                        slice[k..len],
                        slice[0 .. len - k],
                    );

                    @memcpy(
                        slice[0..k],
                        scratch[0..k],
                    );
                }
            } else {
                const left_amount = switch (direction) {
                    .left => normalized,
                    .right => len - normalized,
                };

                std.mem.rotate(u16, slice, left_amount);
            }
        }

        /// Slow path for canonicalizing a non-identity row_map.
        ///
        /// This function is intentionally noinline because it allocates the
        /// row-sized scratch buffer on its stack.
        noinline fn canonicalizeRowMapImpl(self: *Self) void {
            // The inline wrapper guarantees this.
            std.debug.assert(!self.row_map_is_identity);
            std.debug.assert(self.active_rows <= max_rows);

            // A non-identity map must have a valid affected range.
            std.debug.assert(self.row_map_lo <= self.row_map_hi);
            std.debug.assert(self.row_map_hi < self.active_rows);

            const lo = self.row_map_lo;
            const end = self.row_map_hi + 1; // Inclusive hi .. exclusive end.

            var visited: std.bit_set.StaticBitSet(max_rows) = .empty;
            var scratch: [max_cols]Cell = undefined;
            var scratch_attr: LineAttr = undefined;

            // Apply the permutation in place using cycle decomposition.
            // Only rows in the affected range can participate in non-trivial cycles.
            for (lo..end) |start| {
                if (visited.isSet(start)) continue;

                var i = start;

                if (self.row_map[i] == i) {
                    visited.set(i);
                    continue;
                }

                // Save the row at start's physical slot.
                const start_phys = self.wrapAdd(self.scroll_offset, start);

                @memcpy(
                    &scratch,
                    self.cells[start_phys * max_cols ..][0..max_cols],
                );
                scratch_attr = self.line_attrs[start_phys];

                while (true) {
                    std.debug.assert(i >= lo);
                    std.debug.assert(i < end);
                    std.debug.assert(!visited.isSet(i));

                    visited.set(i);

                    const src_logical = self.row_map[i];

                    // Every member of a non-trivial cycle must stay in the affected range.
                    std.debug.assert(src_logical >= lo);
                    std.debug.assert(src_logical < end);

                    const dst_phys = self.wrapAdd(self.scroll_offset, i);

                    if (src_logical == start) {
                        // Close the cycle with the saved first row.
                        @memcpy(
                            self.cells[dst_phys * max_cols ..][0..max_cols],
                            &scratch,
                        );
                        self.line_attrs[dst_phys] = scratch_attr;
                        break;
                    }

                    const src_phys = self.wrapAdd(self.scroll_offset, src_logical);
                    @memcpy(
                        self.cells[dst_phys * max_cols ..][0..max_cols],
                        self.cells[src_phys * max_cols ..][0..max_cols],
                    );
                    self.line_attrs[dst_phys] = self.line_attrs[src_phys];

                    i = src_logical;
                }
            }

            // Only rows in the affected range can participate in non-trivial cycles.
            for (lo..end) |r| self.row_map[r] = @intCast(r);

            // Set the physical rows and logical map are canonical again.
            self.row_map_is_identity = true;
            self.row_map_lo = 0;
            self.row_map_hi = 0;
        }

        /// Physically reorders rows when a non-identity row_map is pending.
        ///
        /// The identity case stays inline so callers avoid a function call and
        /// avoid reserving the canonicalization scratch buffer in their stack frame.
        inline fn canonicalizeRowMap(self: *Self) void {
            if (self.row_map_is_identity) return;
            self.canonicalizeRowMapImpl();
        }

        fn scrollUpImpl(self: *Self, n: usize) bool {
            // A degenerate region (top >= bottom) has nothing to scroll.
            if (self.scroll_top >= self.scroll_bottom) return false;

            const blank = self.blankCell();
            const region_top: usize = self.scroll_top;
            const region_bottom: usize = self.scroll_bottom;
            const region_height: usize = region_bottom - region_top + 1;

            // Clamp, scrolling more than the region height is equivalent to
            // scrolling exactly region_height lines.
            const count: usize = @min(@max(n, 1), region_height);

            if (self.active_rows == 0) return false;
            const is_full_screen = self.scroll_top == 0 and self.scroll_bottom == self.active_rows - 1;

            if (is_full_screen) {
                std.debug.assert(self.active_rows <= max_rows);
                std.debug.assert(self.scroll_offset < self.ring_rows);
                std.debug.assert(count <= self.active_rows);

                self.canonicalizeRowMap();

                const next_scroll_offset = self.wrapAdd(
                    @as(usize, self.scroll_offset),
                    count,
                );

                // Advance scroll_offset by count in one step
                self.scroll_offset = @intCast(next_scroll_offset);
                self.total_lines_scrolled += @intCast(count);

                //   phys_start =
                //       (old_scroll_offset + active_rows) % ring_rows
                //
                // because:
                //
                //   next_scroll_offset + active_rows - count
                //       = old_scroll_offset + count + active_rows - count
                //       = old_scroll_offset + active_rows
                const phys_start = self.wrapAdd(
                    next_scroll_offset,
                    self.active_rows - count,
                );
                const phys_end_total = phys_start + count;
                const rows: usize = self.ring_rows;
                const mask: usize = self.ring_mask;

                var r = phys_start;
                for (0..count) |_| {
                    self.clearPhysRow(r, blank);
                    r = (r + 1) & mask;
                }

                if (phys_end_total <= rows) {
                    for (self.line_attrs[phys_start .. phys_start + count]) |*a| a.* = .normal;
                } else {
                    for (self.line_attrs[phys_start..rows]) |*a| a.* = .normal;
                    for (self.line_attrs[0 .. phys_end_total - rows]) |*a| a.* = .normal;
                }

                if (comptime is_scrollback_used) {
                    self.scrollback_used = @min(self.scrollback_used + @as(u32, @intCast(count)), self.max_scrollback_rows);
                    if (self.viewport_offset > 0) {
                        self.viewport_offset = @min(self.viewport_offset + @as(u32, @intCast(count)), self.scrollback_used);
                    }
                }

                self.setDirtyAll();
            } else {
                // Partial scroll region, use single bulk-copy pass.
                //
                // Shift rows [region_top+count .. region_bottom] up to
                // [region_top .. region_bottom-count] in one forward pass.
                // A forward (ascending) pass is correct because the destination
                // index is always strictly less than the source index, so there
                // is no overlap that would corrupt data.
                //
                // The previous implementation used a nested loop:
                //   outer: count iterations, inner: region_height copies
                self.rotateRowMapRegion(region_top, region_bottom, count, .left);

                // Clear the count vacated rows at the bottom of the region.
                // Their row_map entries now point to the evicted physical slots.
                for (region_bottom + 1 - count..region_bottom + 1) |r| {
                    const phys = self.physRow(r);
                    self.clearPhysRow(phys, blank);
                    self.line_attrs[phys] = .normal;
                }

                // Mark the entire region dirty in one operation
                self.dirty_rows.setRangeValue(.{ .start = region_top, .end = region_bottom + 1 }, true);
            }

            self.cached_row = max_u16; // ring buffer rotated, cache is stale
            return true;
        }

        /// Scroll the scroll region up by `n` lines.
        ///
        /// Handles:
        /// Full-screen scroll (scroll_top=0, scroll_bottom=active_rows-1):
        ///    O(count), advances the ring buffer head pointer once per line.
        ///    The row that falls off the top is preserved as scrollback history.
        ///    Clearing the newly exposed bottom row is unavoidable.
        ///
        /// Partial-region scroll:
        ///    O(region_height) for the row map: `rotateRowMapRegion` rotates
        ///    the region's entries in `row_map`, then the vacated bottom rows
        ///    are cleared. No cells are copied.
        ///
        /// In both cases `count = min(n, region_height)` so over-scrolling is safe.
        pub inline fn scrollUp(self: *Self, n: usize) void {
            if (self.scrollUpImpl(n)) self.bump();
        }

        /// Scroll the scroll region down by `n` lines (reverse scroll / RI).
        /// Lines that scroll off the bottom are discarded.
        ///
        /// Always a row_map rotation, O(region_height), full screen
        /// included. Moving the ring head back instead would overwrite the
        /// newest scrollback lines, and xterm leaves scrollback untouched
        /// on reverse scroll. Reverse scroll is rare (RI, SD), so the
        /// canonicalize cost on the next full-screen scrollUp is fine.
        pub noinline fn scrollDown(self: *Self, n: usize) void {
            if (self.scroll_top >= self.scroll_bottom) return;

            const region_top: usize = self.scroll_top;
            const region_bot: usize = self.scroll_bottom;
            const region_height = region_bot - region_top + 1;

            const count: usize = @min(@max(n, 1), region_height);
            const blank = self.blankCell();

            self.rotateRowMapRegion(region_top, region_bot, count, .right);

            // Clear the count vacated rows at the TOP of the region
            for (region_top..region_top + count) |r| {
                const phys = self.physRow(r);
                self.clearPhysRow(phys, blank);
                self.line_attrs[phys] = .normal;
            }

            self.dirty_rows.setRangeValue(.{ .start = region_top, .end = region_bot + 1 }, true);
            self.cached_row = max_u16; // row_map rotated, cache is stale
            self.bump();
        }

        /// Set Scroll Region (DECSTBM / CSI Ps; Ps r).
        ///
        /// Sets the top and bottom margins of the scroll region used by
        /// `scrollUp`, `scrollDown`, `index`, `reverseIndex`, `insertLines`,
        /// and `deleteLines`.
        ///
        /// Parameters are 1-based (matching the raw CSI values from the parser).
        /// A value of 0 is treated as default: 1 for `top`, `active_rows` for `bottom`.
        ///
        /// Validation rules (per xterm / ECMA-48 S8.3.192):
        ///   - `top` must be strictly less than `bottom` (1-based).
        ///   - `bottom` must be ≤ `active_rows`.
        ///   - Any violation is silently ignored; no state is changed.
        ///
        /// On a valid set the cursor is moved to the "home" position:
        ///   - Normal mode (DECOM off): absolute (0, 0).
        ///   - Origin mode (DECOM on) : (scroll_top, 0) the top of the new region.
        ///
        /// `wrap_pending` is always cleared on a valid set.
        pub fn setScrollRegion(self: *Self, top: usize, bottom: usize) void {
            // Resolve defaults: 0 to canonical default value.
            const t: usize = if (top == 0) 1 else top;
            const b: usize = if (bottom == 0) self.active_rows else bottom;

            // Validate, t is always >= 1 after default resolution.
            if (t >= b or b > self.active_rows) {
                @branchHint(.cold);
                return;
            }

            self.scroll_top = @intCast(t - 1);
            self.scroll_bottom = @intCast(b - 1);
            self.cursorPos(0, 0);
        }

        /// Erase display (ED / CSI Ps J).
        ///
        ///   0 = cursor to end of screen
        /// Erase display (`ED`, CSI Ps J).
        ///
        /// Clears `wrap_pending` for active-area erases (all scopes except `scrollback`).
        pub fn eraseDisplay(self: *Self, mode: EraseDisplay) void {
            const blank = self.blankCell();

            switch (mode) {
                .to_end => {
                    // Cursor row: partial erase; keep its line_attr.
                    const cells = self.rowMut(self.cursor.row)[0..self.active_cols];
                    @memset(cells[self.cursor.col..], blank);
                    self.repairWideBoundary(cells, self.cursor.col);

                    // Rows below cursor: fully erased; reset line_attrs.
                    var r: usize = @as(usize, self.cursor.row) + 1;
                    while (r < self.active_rows) : (r += 1) {
                        @memset(self.rowMut(r)[0..self.active_cols], blank);
                        self.line_attrs[self.physRow(r)] = .normal;
                    }
                },
                .to_start => {
                    // Rows above cursor: fully erased; reset line_attrs.
                    var r: usize = 0;
                    while (r < self.cursor.row) : (r += 1) {
                        @memset(self.rowMut(r)[0..self.active_cols], blank);
                        self.line_attrs[self.physRow(r)] = .normal;
                    }

                    // Cursor row: partial erase; keep its line_attr.
                    const cells = self.rowMut(self.cursor.row)[0..self.active_cols];
                    @memset(cells[0 .. @as(usize, self.cursor.col) + 1], blank);
                    self.repairWideBoundary(cells, @as(usize, self.cursor.col) + 1);
                },
                .all => {
                    // Entire active area erased; reset ALL line_attrs.
                    self.dirty_rows = .full;
                    var r: usize = 0;
                    while (r < self.active_rows) : (r += 1) {
                        const phys = self.physRow(r);
                        @memset(self.cells[phys * max_cols ..][0..self.active_cols], blank);
                        self.line_attrs[phys] = .normal;
                    }
                    // The intern table is not reset here: scrollback cells
                    // still reference it. `compactGraphemes` reclaims it.
                },
                .scrollback => {
                    // Erase scrollback history without touching the active area.
                    // Both screens share one type, so this clears the alternate
                    // screen's scrollback too when it is active.
                    if (comptime is_scrollback_used) {
                        self.scrollback_used = 0;
                        self.viewport_offset = 0;
                        self.dirty_rows = .full;
                        // No line_attr reset, scrollback rows have no line attrs
                    }
                },
            }

            if (mode != .scrollback) self.cursor.wrap_pending = false;
            // Content was dropped, so a full style or URL table may free a lot.
            if (mode == .all or mode == .scrollback) {
                self.styles.requestSweep();
                self.urls.requestSweep();
            }
            self.bump();
        }

        /// Erase line (`EL`, CSI Ps K).
        ///
        /// The cursor position is not changed by any scope.
        /// Does not interact with scrollback. Clears `wrap_pending`.
        pub fn eraseLine(self: *Self, mode: EraseLine) void {
            const blank = self.blankCell();
            const r = @as(usize, self.cursor.row);
            const c = @as(usize, self.cursor.col);
            switch (mode) {
                .to_end => { // partial; keep line_attr
                    const cells = self.rowMut(r)[0..self.active_cols];
                    @memset(cells[c..], blank);
                    self.repairWideBoundary(cells, c);
                },
                .to_start => { // partial; keep line_attr
                    const cells = self.rowMut(r)[0..self.active_cols];
                    @memset(cells[0 .. c + 1], blank);
                    self.repairWideBoundary(cells, c + 1);
                },
                .all => { // full erase; reset line_attr
                    @memset(self.rowMut(r)[0..self.active_cols], blank);
                    self.line_attrs[self.physRow(r)] = .normal;
                },
            }
            self.cursor.wrap_pending = false;
            self.bump();
        }

        /// Resize the active area to `row_size x col_size`.
        ///
        /// Clamps to `max_rows` / `max_cols`. Resets the scroll region
        /// to the full active area and clams the cursor to the new bounds.
        /// Clears `wrap_pending` if the cursor is no longer at the last column.
        pub fn setActive(self: *Self, row_size: usize, col_size: usize) void {
            const new_rows: usize = @min(row_size, max_rows);
            const new_cols: usize = @min(col_size, max_cols);

            const old_rows = self.active_rows;
            const old_cols = self.active_cols;

            const was_empty = old_rows == 0 or old_cols == 0;

            // Must happen before changing active_rows.
            //
            // This is unconditional because the code below may rewrite row_map when
            // was_empty is true, even if the row count itself does not change.
            // canonicalizeRowMap() returns immediately when the map is already identity.
            self.canonicalizeRowMap();

            if (new_rows == 0 or new_cols == 0) {
                self.active_rows = @intCast(new_rows);
                self.active_cols = @intCast(new_cols);
                self.bump();
                return;
            }

            if (!was_empty) {
                if (new_rows < old_rows) { // Height decrease
                    // If the cursor would fall outside the new viewport, scroll the screen up
                    // so the cursor and current line stay visible, pushing top rows to scrollback.
                    if (self.cursor.row >= new_rows) {
                        const scroll_count = self.cursor.row - (new_rows - 1);
                        // Advance scroll_offset to scroll the viewport down
                        self.scroll_offset = @intCast(self.wrapAdd(self.scroll_offset, scroll_count));
                        self.total_lines_scrolled += @intCast(scroll_count);

                        if (comptime is_scrollback_used) {
                            self.scrollback_used = @min(self.scrollback_used + @as(u32, @intCast(scroll_count)), self.max_scrollback_rows);
                        }

                        self.cursor.row = @intCast(new_rows - 1);
                        self.saved_cursor.row = self.saved_cursor.row -| @as(u16, @intCast(scroll_count));
                    }
                } else if (new_rows > old_rows) { // Height increase
                    // Pull lines back down from scrollback if available, keeping bottom content anchored.
                    var pull: usize = 0;
                    if (comptime is_scrollback_used) {
                        pull = @min(new_rows - old_rows, self.scrollback_used);
                        if (pull > 0) {
                            self.scroll_offset = @intCast((self.scroll_offset + self.ring_rows - pull) & self.ring_mask);
                            self.scrollback_used -= @intCast(pull);
                            // Less history now: keep the view inside it.
                            self.viewport_offset = @min(self.viewport_offset, self.scrollback_used);
                            self.total_lines_scrolled -= @intCast(pull);
                            self.cursor.row = @min(self.cursor.row + @as(u16, @intCast(pull)), @as(u16, @intCast(new_rows - 1)));
                            self.saved_cursor.row = @min(self.saved_cursor.row + @as(u16, @intCast(pull)), @as(u16, @intCast(new_rows - 1)));
                        }
                    }

                    // Only clear rows that are still newly exposed beyond what was pulled from scrollback
                    const clear_from = old_rows + pull;
                    for (clear_from..new_rows) |r| {
                        self.clearRow(r, .{});
                        self.line_attrs[self.physRow(r)] = .normal;
                    }
                }
            } else {
                // Initial setup or restoring from zero size: clear full active area
                for (0..new_rows) |r| {
                    self.clearRow(r, .{});
                    self.line_attrs[self.physRow(r)] = .normal;
                }
            }

            self.active_rows = @intCast(new_rows);
            self.active_cols = @intCast(new_cols);

            // Nothing above touched the columns between the old and new
            // width: past the old width they hold cells from an earlier,
            // wider size, and a wide character at the new edge may have
            // lost its right half. A wide character written while the
            // screen was too narrow parks that half in the first inactive
            // column; widening must put it back, not zero it.
            for (0..new_rows) |r| {
                const cells = self.cells[self.physRow(r) * max_cols ..][0..max_cols];
                if (new_cols > old_cols) {
                    const parked = old_cols > 0 and cells[old_cols - 1].kind.isWideLeft();
                    @memset(cells[old_cols..new_cols], Cell{});
                    if (parked) cells[old_cols] = cells[old_cols - 1].rightHalf();
                }
                self.repairWideBoundary(cells[0..new_cols], new_cols);
            }

            self.dirty_rows = .full;
            self.scroll_top = 0;
            self.scroll_bottom = self.active_rows - 1;

            self.cursor.row = @min(self.cursor.row, self.active_rows - 1);
            self.cursor.col = @min(self.cursor.col, self.active_cols - 1);

            if (self.cursor.col < self.active_cols - 1) {
                self.cursor.wrap_pending = false;
            }
            // The saved cursor is clamped on DECRC, so its wrap flag must
            // follow the column it will actually be restored to.
            const saved_col = @min(self.saved_cursor.col, self.active_cols - 1);
            self.saved_cursor.wrap_pending = (saved_col == self.active_cols - 1) and self.saved_cursor.wrap_pending;

            self.cached_row = max_u16;
            self.bump();
        }

        /// Reflows the entire screen history and active area to `new_rows x new_cols`.
        pub fn reflowBuffer(self: *Self, new_rows: usize, new_cols: usize) void {
            // A screen without scrollback has no history to reflow. The
            // alternate screen is never reflowed: `Terminal.resize` calls
            // `setActive` for it, since TUI apps repaint their own grid.
            if (comptime !is_scrollback_used) return;
            if (self.max_scrollback_rows == 0) return;

            // No-op if columns haven't changed or dimensions are empty
            if (new_cols == self.active_cols) return;
            if (new_rows == 0 or new_cols == 0) return;
            if (self.active_rows == 0 or self.active_cols == 0) return;
            if (new_rows > max_rows or new_cols > max_cols) return;

            const scratch = self.scratch_cells;
            const rows: usize = self.ring_rows;
            const mask: usize = self.ring_mask;

            // Identify active content boundary and cursor source positions
            // Trailing unwritten empty rows below the cursor must NOT be reflowed as content,
            // otherwise they would be pushed into scrollback as empty lines!
            var active_content_rows: usize = @min(self.active_rows, @max(@as(usize, self.cursor.row) + 1, @as(usize, self.saved_cursor.row) + 1));
            var check_r: usize = self.active_rows;
            while (check_r > active_content_rows) : (check_r -= 1) {
                const r_idx = check_r - 1;
                const phys = self.physRow(r_idx);
                const row_cells = self.cells[phys * max_cols ..][0..self.active_cols];
                var empty = true;
                for (row_cells) |*c| {
                    if (c.kind != .empty or c.style != Style.Table.default_id or c.wrapped) {
                        empty = false;
                        break;
                    }
                }
                if (!empty) {
                    active_content_rows = r_idx + 1;
                    break;
                }
            }

            const cursor_phys = self.physRow(self.cursor.row);
            const saved_cursor_phys = self.physRow(self.saved_cursor.row);
            const scrollback_count: usize = self.scrollback_used;
            const total_valid_rows = scrollback_count + active_content_rows;

            var new_cursor_row: usize = 0;
            var new_cursor_col: usize = 0;
            const new_cursor_wrap: bool = self.cursor.wrap_pending;
            const new_saved_wrap: bool = self.saved_cursor.wrap_pending;
            var new_saved_row: usize = 0;
            var new_saved_col: usize = 0;
            var dst_row: usize = 0;
            var dst_col: usize = 0;
            // Where the right half of the last wide character was written. A
            // cursor on a right half maps there: once the pair ends a
            // destination row, the row has already wrapped and `dst_col - 1`
            // would point before column 0.
            var right_half_row: usize = 0;
            var right_half_col: usize = 0;

            // Lazily clear the first row in scratch
            @memset(scratch[0..max_cols], Cell{});

            // Sequential streaming pass
            for (0..total_valid_rows) |stream_idx| {
                const is_history = stream_idx < self.scrollback_used;
                const src_phys = if (is_history)
                    (self.scroll_offset + rows - self.scrollback_used + stream_idx) & mask
                else
                    self.physRow(stream_idx - self.scrollback_used);
                const src_row_cells = self.cells[src_phys * max_cols ..][0..self.active_cols];
                const is_cursor_row = !is_history and (src_phys == cursor_phys);
                const is_saved_row = !is_history and (src_phys == saved_cursor_phys);

                // Check if this row soft-wrapped into the next
                const is_soft_wrap = src_row_cells[self.active_cols - 1].wrapped;

                // Content length for this row:
                var valid_cols: usize = self.active_cols;
                if (is_soft_wrap) {
                    // Check if last cell was padding for a wide char that wrapped
                    if (src_row_cells[self.active_cols - 1].kind == .empty) {
                        valid_cols = self.active_cols - 1;
                    }
                } else {
                    // Hard break: trim trailing default empty cells
                    while (valid_cols > 0 and
                        src_row_cells[valid_cols - 1].kind == .empty and
                        src_row_cells[valid_cols - 1].style == Style.Table.default_id) : (valid_cols -= 1)
                    {}
                }

                var cursor_tracked = false;
                var saved_cursor_tracked = false;

                // Stream cells into scratch buffer
                for (src_row_cells[0..valid_cols], 0..) |c, src_col| {
                    // Skip wide_right placeholder since it's already written with
                    // wide_left. A right half without its left half before it
                    // breaks the pair invariant; a cursor on it maps to the
                    // next free position instead of trusting the record.
                    if (c.kind == .wide_right) {
                        const paired = src_col > 0 and src_row_cells[src_col - 1].kind.isWideLeft();
                        const half_row = if (paired) right_half_row else dst_row;
                        const half_col = if (paired) right_half_col else dst_col;
                        if (is_cursor_row and src_col == self.cursor.col) {
                            new_cursor_row = half_row;
                            new_cursor_col = half_col;
                            cursor_tracked = true;
                        }
                        if (is_saved_row and src_col == self.saved_cursor.col) {
                            new_saved_row = half_row;
                            new_saved_col = half_col;
                            saved_cursor_tracked = true;
                        }
                        continue;
                    }

                    const is_wide = c.kind.isWideLeft();
                    const span: usize = if (is_wide) 2 else 1;

                    // Wide character margin check: cannot fit 2-cell character at line end
                    if (is_wide and dst_col == new_cols - 1) {
                        scratch[(dst_row & mask) * max_cols + dst_col] = Cell{ .kind = .empty, .wrapped = true };
                        dst_row += 1;
                        dst_col = 0;
                        const next_p = dst_row & mask;
                        @memset(scratch[next_p * max_cols .. (next_p + 1) * max_cols], Cell{});
                    }

                    // Track cursor position on-the-fly (after margin wrap so cursor stays with glyph)
                    if (is_cursor_row and src_col == self.cursor.col) {
                        new_cursor_row = dst_row;
                        new_cursor_col = dst_col;
                        cursor_tracked = true;
                    }
                    if (is_saved_row and src_col == self.saved_cursor.col) {
                        new_saved_row = dst_row;
                        new_saved_col = dst_col;
                        saved_cursor_tracked = true;
                    }

                    var cell_to_write = c;
                    cell_to_write.wrapped = false; // reset wrapped flag on interior cells
                    scratch[(dst_row & mask) * max_cols + dst_col] = cell_to_write;

                    if (is_wide) {
                        right_half_row = dst_row;
                        right_half_col = dst_col + 1;
                        scratch[(dst_row & mask) * max_cols + dst_col + 1] = c.rightHalf();
                    }

                    dst_col += span;
                    if (dst_col >= new_cols) {
                        const has_more = (src_col + span < valid_cols) or is_soft_wrap;
                        if (has_more) {
                            scratch[(dst_row & mask) * max_cols + (new_cols - 1)].wrapped = true;
                            dst_row += 1;
                            dst_col = 0;
                            const next_p = dst_row & mask;
                            @memset(scratch[next_p * max_cols .. (next_p + 1) * max_cols], Cell{});
                        }
                    }
                }

                if (is_cursor_row and !cursor_tracked) {
                    new_cursor_row = dst_row;
                    const delta = self.cursor.col -| @as(u16, @intCast(valid_cols));
                    new_cursor_col = dst_col + delta;
                }
                if (is_saved_row and !saved_cursor_tracked) {
                    new_saved_row = dst_row;
                    const delta = self.saved_cursor.col -| @as(u16, @intCast(valid_cols));
                    new_saved_col = dst_col + delta;
                }

                // If hard break, finalize current row and advance to next row
                if (!is_soft_wrap) {
                    if (dst_col > 0 or valid_cols == 0) {
                        dst_row += 1;
                        dst_col = 0;
                        const next_p = dst_row & mask;
                        @memset(scratch[next_p * max_cols .. (next_p + 1) * max_cols], Cell{});
                    }
                }
            }

            // Include the final row if it has content
            const total_emitted_rows = if (dst_col > 0) dst_row + 1 else dst_row;

            // Re-partition into Active Screen and Scrollback Ring
            if (total_emitted_rows <= new_rows) {
                // Fits entirely within active screen starting at physical row 0
                self.scrollback_used = 0;
                self.scroll_offset = 0;
                self.total_lines_scrolled = 0;
                for (total_emitted_rows..new_rows) |r| {
                    @memset(scratch[r * max_cols .. (r + 1) * max_cols], Cell{});
                }
                self.cursor.row = @intCast(new_cursor_row);
                self.saved_cursor.row = @intCast(new_saved_row);
            } else {
                // Bottom new_rows belong to active screen; excess goes into scrollback
                const active_start_row = total_emitted_rows - new_rows;
                const hist_count = active_start_row;
                const kept_history: usize = @min(hist_count, self.max_scrollback_rows);
                self.scrollback_used = @intCast(kept_history);
                self.scroll_offset = @intCast(active_start_row & mask);
                self.total_lines_scrolled = @intCast(kept_history);
                self.cursor.row = @intCast(new_cursor_row -| active_start_row);
                self.saved_cursor.row = @intCast(new_saved_row -| active_start_row);
            }

            // O(1) buffer pointer swap: scratch buffer becomes the primary cells buffer!
            std.mem.swap([]align(64) Cell, &self.cells, &self.scratch_cells);

            self.cursor.row = @min(self.cursor.row, @as(u16, @intCast(new_rows - 1)));
            self.saved_cursor.row = @min(self.saved_cursor.row, @as(u16, @intCast(new_rows - 1)));

            if (new_cursor_col >= new_cols) {
                self.cursor.wrap_pending = true;
                self.cursor.col = @intCast(new_cols - 1);
            } else {
                self.cursor.wrap_pending = (new_cursor_col == new_cols - 1) and new_cursor_wrap;
                self.cursor.col = @intCast(new_cursor_col);
            }
            const saved_col: usize = @min(new_saved_col, new_cols - 1);
            self.saved_cursor.col = @intCast(saved_col);
            self.saved_cursor.wrap_pending = (saved_col == new_cols - 1) and new_saved_wrap;

            self.active_rows = @intCast(new_rows);
            self.active_cols = @intCast(new_cols);
            self.scroll_top = 0;
            self.scroll_bottom = self.active_rows - 1;
            self.viewport_offset = 0;

            self.row_map_is_identity = true;
            for (0..rows) |i| self.row_map[i] = @intCast(i);
            @memset(self.line_attrs[0..rows], .normal);
            self.cached_row = max_u16;
            self.dirty_rows = .full;
            self.bump();
        }

        /// Restores hardware tab stops to every `tab_width` columns.
        pub fn resetTabStops(self: *Self) void {
            self.tab_stops = comptime defaultTabStops();
        }

        fn defaultTabStops() std.StaticBitSet(max_cols) {
            var bs: std.bit_set.StaticBitSet(max_cols) = .empty;
            var i: usize = tab_width;
            while (i < max_cols) : (i += tab_width) bs.set(i);
            return bs;
        }

        // Comptime assertion helper, call at the top of any scrollback-only method.
        inline fn requireScrollback() void {
            comptime if (max_scrollback == 0) {
                @compileError("This method requires scrollback support; " ++
                    "use Screen with max_scrollback > 0");
            };
        }

        /// True when any rows have scrolled into scrollback history.
        pub fn scrollbackIsUsed(self: *const Self) bool {
            comptime requireScrollback();
            return self.scrollback_used > 0;
        }

        inline fn valueAs(comptime T: type, value: anytype) T {
            if (comptime @TypeOf(value) == void) return 0;
            comptime {
                switch (@typeInfo(T)) {
                    .int => {},
                    else => @compileError("valueAs expects an integer destination type"),
                }
            }
            return @intCast(value);
        }

        /// Returns `scrollback_used` converted to `T`.
        ///
        /// Returns zero when this `Screen` instantiation has no scrollback support
        /// and `scrollback_used` is `void`. The conversion and `void` handling are
        /// resolved at comptime.
        pub inline fn scrollbackUsedAs(self: *const Self, comptime T: type) T {
            return valueAs(T, self.scrollback_used);
        }

        /// Returns `viewport_offset` converted to `T`.
        ///
        /// Returns zero when this `Screen` instantiation has no scrollback support
        /// and `viewport_offset` is `void`. The conversion and `void` handling are
        /// resolved at comptime.
        pub inline fn viewportOffsetAs(self: *const Self, comptime T: type) T {
            return valueAs(T, self.viewport_offset);
        }

        /// Scroll the viewport back (toward history) by `lines`.
        /// Capped at `scrollback_used` - cannot scroll past the oldest history
        /// tho. No-op (and no redraw) if already at the oldest visible line.
        pub fn scrollViewportBack(self: *Self, lines: u32) void {
            comptime requireScrollback();
            const new_offset = @min(self.viewport_offset +| lines, self.scrollback_used);
            if (new_offset == self.viewport_offset) return;
            self.viewport_offset = new_offset;
            self.dirty_rows = .full;
            self.bump();
        }

        /// Scroll the viewport forward (toward live view) by `lines`.
        /// Saturating substraction, cannot go bellow 0.
        /// No-op (and no redraw) if already at live view.
        pub fn scrollViewportForward(self: *Self, lines: u32) void {
            comptime requireScrollback();
            const new_offset = self.viewport_offset -| lines;
            if (new_offset == self.viewport_offset) return;
            self.viewport_offset = new_offset;
            self.dirty_rows = .full;
            self.bump();
        }

        /// Snap the viewport back to live view (`viewport_offset = 0`).
        /// Returns true if the viewport was actually moved, false if already at live view.
        pub fn viewportReset(self: *Self) bool {
            comptime requireScrollback();
            if (self.viewport_offset == 0) return false;
            self.viewport_offset = 0;
            self.dirty_rows = .full;
            self.bump();
            return true;
        }

        /// True when the viewport is pinned to `position` (`.top` or `.bottom`).
        pub inline fn isAt(self: *const Self, comptime position: ViewportPosition) bool {
            comptime requireScrollback();
            return switch (position) {
                .bottom => self.viewport_offset == 0,
                .top => self.viewport_offset == self.scrollback_used,
            };
        }

        /// Move cursor to absolute 0-based (row_pos, col_pos).
        ///
        /// In origin mode (DECOM), row is relative to scroll_top and clamped
        /// to [scroll_top, scroll_bottom]. In normal mode, clamped to [0, active_rows-1].
        ///
        /// Column always clamped to [0, active_cols-1]. Clears `wrap_pending`.
        ///
        /// Example:
        /// The escape sequence layer, receives 1-based coordinates and should call:
        /// CSI row ; col H  (1-based from PTY)
        /// screen.cursorPos(row - 1, col - 1);
        ///
        /// CSI n G  (1-based from PTY)
        /// screen.cursorCol(col - 1);
        /// Moves the cursor to row `target`, keeping its column: marks the
        /// old and new rows dirty and ends a pending wrap, as every cursor
        /// movement does. Callers clamp `target` and bump the generation.
        inline fn setCursorRow(self: *Self, target: u16) void {
            self.dirty_rows.set(self.cursor.row);
            self.dirty_rows.set(target);
            self.cursor.row = target;
            self.cursor.wrap_pending = false;
        }

        /// Moves cursor to 0-based `(row_pos, col_pos)`, respecting origin mode (`DECOM`) and clearing `wrap_pending`.
        pub fn cursorPos(self: *Self, row_pos: usize, col_pos: usize) void {
            // in origin mode, cursorPos(0, 0) moves to scroll_topm not row 0.
            // The effectiveTop() called handles this. top + row where top = scroll_top mode is on.
            const top = self.effectiveTop();
            const bottom: usize = if (self.cursor.origin)
                self.scroll_bottom
            else
                self.active_rows - 1;

            const target_row: u16 = @intCast(@min(top + row_pos, bottom));
            const target_col: u16 = @intCast(@min(col_pos, self.active_cols - 1));

            self.setCursorRow(target_row);
            self.cursor.col = target_col;
            self.bump();
        }

        /// Move cursor to absolute 0-based column.
        /// CSI n G (CHA). Clamps to [0, active_cols-1]. Clears `wrap_pending`.
        ///
        /// Example:
        /// The escape sequence layer, receives 1-based coordinates and should call:
        /// CSI n G  (1-based from PTY)
        /// screen.cursorCol(col - 1);
        pub fn cursorCol(self: *Self, n: u16) void {
            self.cursor.col = @min(n, self.active_cols - 1);
            self.cursor.wrap_pending = false;
            self.markDirty(self.cursor.row);
        }

        /// Moves cursor to absolute 0-based row `n` (`VPA`, ignores `DECOM`), clamped to `active_rows - 1`.
        pub fn cursorRow(self: *Self, n: u16) void {
            self.setCursorRow(@min(n, self.active_rows - 1));
            self.bump();
        }

        /// Move cursor up by `n` rows (CSI n A - CUU).
        /// Stops at `scroll_top` if the cursor is at or below it, or at
        /// row 0 if the cursor is above it (as xterm does, origin mode or
        /// not). Clears `wrap_pending`.
        pub fn cursorUp(self: *Self, n: usize) void {
            const cursor_row: usize = self.cursor.row;
            const top: usize = if (cursor_row >= self.scroll_top) self.scroll_top else 0;
            const target_row: u16 = @intCast(@max(cursor_row -| n, top));

            self.setCursorRow(target_row);
            self.bump();
        }

        /// Move cursor down by `n` rows (CSI n B - CUD).
        /// Stops at `scroll_bottom` if the cursor is at or above it, or at
        /// `active_rows - 1` if the cursor is below it (as xterm does,
        /// origin mode or not). Clears `wrap_pending`.
        pub fn cursorDown(self: *Self, n: usize) void {
            const cursor_row: usize = self.cursor.row;
            const bottom: usize = if (cursor_row <= self.scroll_bottom)
                self.scroll_bottom
            else
                self.active_rows - 1;
            const target_row: u16 = @intCast(@min(cursor_row + n, bottom));

            self.setCursorRow(target_row);
            self.bump();
        }

        /// Move cursor right by `n` columns (CSI n C / CUF).
        /// Clamps to `active_cols-1`. Does not respect scroll region.
        /// Clears `wrap_pending`.
        pub fn cursorRight(self: *Self, n: usize) void {
            self.cursor.col = @intCast(@min(@as(usize, self.cursor.col) + n, self.active_cols - 1));
            self.cursor.wrap_pending = false;
            self.markDirty(self.cursor.row);
        }

        /// Moves the cursor left by `n` columns (CUB / CSI Ps D, and BS).
        /// `n = 0` counts as 1. Clears `wrap_pending`.
        ///
        /// Without reverse wraparound the cursor stops at column 0. With
        /// it (mode 45 and DECAWM both set), this follows xterm's
        /// CursorBack: a pending wrap uses up one step without moving,
        /// and moving left of column 0 goes to the last column of the
        /// row above, but only if that row soft-wrapped into this one.
        /// Otherwise the cursor stops at column 0 of the current row.
        /// The scroll region is not a boundary; the top of the screen is.
        pub fn cursorLeft(self: *Self, n: usize) void {
            const count = @max(n, 1);
            if (!(self.mode.reverse_wrap and self.mode.auto_wrap)) {
                self.cursor.col = @intCast(self.cursor.col -| count);
                self.cursor.wrap_pending = false;
                self.markDirty(self.cursor.row);
                return;
            }
            self.reverseWrapLeft(count);
        }

        fn reverseWrapLeft(self: *Self, count: usize) void {
            const last_col = self.active_cols - 1;
            const start_row = self.cursor.row;
            var target_row: usize = start_row;
            var col: usize = self.cursor.col;

            // A pending wrap means the cursor is logically past the last
            // column, so the first step only cancels it.
            var steps = if (self.cursor.wrap_pending) count - 1 else count;
            while (steps > 0) : (steps -= 1) {
                if (col > 0) {
                    col -= 1;
                    continue;
                }
                if (target_row == 0 or !self.row(target_row - 1)[last_col].wrapped) break;
                target_row -= 1;
                col = last_col;
            }

            self.cursor.row = @intCast(target_row);
            self.cursor.col = @intCast(col);
            self.cursor.wrap_pending = false;
            self.markDirty(start_row);
            self.markDirty(target_row);
        }

        /// Moves the cursor down one line within the scroll region (IND / ESC D).
        ///
        /// Cases:
        /// Cursor at `scroll_bottom`, the scroll region scrolls up by one line
        ///    (top line discarded, blank line inserted at bottom). Cursor stays at
        ///    `scroll_bottom`. On the primary screen this adds one line of scrollback.
        /// Cursor below `scroll_bottom`, moves down, clamped to `active_rows - 1`.
        /// Otherwise, cursor moves down one row.
        ///
        /// Clears `wrap_pending` in every case. LF, VT and FF come here too.
        /// This is the counterpart of `reverseIndex` (RI / ESC M).
        pub inline fn index(self: *Self) void {
            // Cleared on both paths, as xterm's CursorDown does even when it
            // moves zero rows and scrolls (`cursor.c` xtermIndex).
            self.cursor.wrap_pending = false;
            if (self.cursor.row == self.scroll_bottom) {
                // At the bottom of the scroll region, scroll the region up.
                // scrollUp handles dirty_rows (.full on full-screen, per-row on partial)
                // and call bump().
                self.scrollUp(1);
            } else {
                // Outside or above the bottom, just move the cursor down.
                self.setCursorRow(@min(self.cursor.row + 1, self.active_rows - 1));
                self.bump();
            }
        }

        /// Moves the cursor up one (RI / ESC M).
        ///
        /// If the cursor is at the top margin of the scroll region (`scroll_top`),
        /// the scroll region scrolls **down** by one line: content shifts down,
        /// a blank line is inserted at `scroll_top`, and the bottom line of the
        /// scroll region is discarded. This is the inverse of Index (IND / ESC D).
        ///
        /// The new blank line at `scroll_top` has its `line_attr` reset to `.normal`.
        ///
        /// Used by applications to insert lines above the cursor (e.g., vim scrolling up
        /// in insert mode, `less` padding backward, reverse-scroll in the alternate screen).
        ///
        /// Clears `wrap_pending`; moving up cancels any pending wrap.
        pub fn reverseIndex(self: *Self) void {
            self.cursor.wrap_pending = false;
            if (self.cursor.row == self.scroll_top) {
                // At the top margin, scroll the region down to insert a blank line.
                // scrollDown handles bump() and dirty_rows internally.
                self.scrollDown(1);
            } else {
                // Not at the top margin, just move up one row.
                // redraws both the old and new cursor rows dirty so the renderer
                // Saturating substraction handles the edge case where the cursor is
                // above scroll_top (valid without DECOM, where cursor can roam freely).
                self.setCursorRow(self.cursor.row -| 1);
                self.bump();
            }
        }

        /// Save cursor state (DECSC / ESC 7).
        ///
        /// Saves the full cursor state: position, SGR attributes, charset state,
        /// origin mode and pending wrap (DEC STD 070 §D.6.1). Does NOT save
        /// cursor_color or the cursor's visual style.
        ///
        /// Does not bump generation: saving the cursor changes no visible state.
        pub fn saveCursor(self: *Self) void {
            self.saved_cursor = .{
                .row = self.cursor.row,
                .col = self.cursor.col,
                .flags = self.cursor.attr.flags,
                .colors = self.cursor.attr.colors,
                .origin = self.cursor.origin,
                .charset = self.cursor.charset,
                .wrap_pending = self.cursor.wrap_pending,
                .saved = true,
            };
        }

        /// Restore cursor state (DECRC / ESC 8).
        ///
        /// Restores the cursor saved by the last `saveCursor`, or the default
        /// cursor when none was saved. Position is clamped to the current active
        /// area after a resize and to the current scroll region under DECOM.
        /// Origin mode and pending wrap come from the saved state, so restoring
        /// a state without a pending wrap cancels the current one. Marks the old
        /// and new cursor rows dirty and bumps generation.
        pub fn restoreCursor(self: *Self) void {
            // Mark the current cursor row dirty before moving (cursor indicator leaves).
            if (self.active_rows > 0) self.dirty_rows.set(self.cursor.row);

            self.cursor.row = self.saved_cursor.row;
            self.cursor.col = self.saved_cursor.col;
            self.cursor.origin = self.saved_cursor.origin;
            // The table may have been swept or reset since DECSC, so the
            // saved colors are interned again.
            self.cursor.attr.flags = self.saved_cursor.flags;
            self.cursor.attr.colors = self.saved_cursor.colors;
            self.internPen();
            self.cursor.charset = self.saved_cursor.charset;

            // Clamp to the current active area, which may have been resized
            // since the save, and under DECOM to the current scroll region,
            // which may have moved since the save.
            self.cursor.row = @min(self.cursor.row, self.active_rows -| 1);
            self.cursor.col = @min(self.cursor.col, self.active_cols -| 1);
            if (self.cursor.origin) {
                self.cursor.row = std.math.clamp(self.cursor.row, self.scroll_top, self.scroll_bottom);
            }
            self.cursor.wrap_pending = self.saved_cursor.wrap_pending;

            // Mark the new cursor row dirty (cursor indicator arrives).
            if (self.active_rows > 0) self.dirty_rows.set(self.cursor.row);
            self.bump();
        }

        /// Insert Characters (ICH / CSI Ps @).
        ///
        /// Insert `n` blank cells at the cursor column on the current row.
        /// Existing cells from the cursor to the end of the line shift right by `n`;
        /// cells that fall off the right (beyond `active_cols`) are discarded.
        ///
        /// The cursor does not move. `wrap_pending` is cleared.
        /// Only the cursor row is marked dirty.
        pub fn insertChars(self: *Self, n: usize) void {
            const cr = self.cursor.row;
            const cc = @as(usize, self.cursor.col);
            const blank = self.blankCell();

            const count = @min(@max(n, 1), self.active_cols -| cc);
            if (count == 0) return;

            const r = self.rowMut(cr);

            // Shift [cc .. active_cols-count] right by `count` (right-to-left to avoid
            // overwriting source data before it is copied).
            var i: usize = self.active_cols - 1;
            while (i >= cc + count) : (i -= 1) {
                r[i] = r[i - count];
            }

            // Fill the vacated cells with blanks.
            @memset(r[cc..][0..count], blank);

            const cells = r[0..self.active_cols];
            self.repairWideBoundary(cells, cc);
            self.repairWideBoundary(cells, cc + count);
            self.repairWideBoundary(cells, cells.len);

            self.cursor.wrap_pending = false;
            self.bump();
        }

        /// Delete Characters (DCH / CSI Ps P).
        ///
        /// Delete `n` cells at the cursor column on the current row.
        /// Remaining cells from cursor+n to end of line shift left by `n`;
        /// blank cells fill from the right edge.
        ///
        /// The cursor does not move. `wrap_pending` is cleared.
        /// Only the cursor row is marked dirty.
        pub fn deleteChars(self: *Self, n: usize) void {
            const cr = self.cursor.row;
            const cc = @as(usize, self.cursor.col);
            const blank = self.blankCell();

            if (cc >= self.active_cols) return;
            // n=0 is treated as n=1 per ECMA-48 default parameter rule.
            const count = @min(@max(n, 1), self.active_cols - cc);
            const r = self.rowMut(cr);

            // Shift [cc+count .. active_cols] left by `count` (left-to-right is safe
            // here because destination is always to the left of source).
            const src_start = cc + count;
            const src_len = self.active_cols - src_start;
            std.mem.copyForwards(
                Cell,
                r[cc..][0..src_len],
                r[src_start..][0..src_len],
            );

            // Fill the vacated tail with blanks.
            @memset(r[self.active_cols - count ..][0..count], blank);

            const cells = r[0..self.active_cols];
            self.repairWideBoundary(cells, cc);
            self.repairWideBoundary(cells, cells.len - count);

            self.cursor.wrap_pending = false;
            self.dirty_rows.set(cr);
            self.bump();
        }

        /// Insert Lines (IL / CSI Ps L).
        ///
        /// Inserts `n` blank lines at the cursor row within the scroll region.
        /// Lines from the cursor row to `scroll_bottom` shift down by `n`;
        /// lines that fall off `scroll_bottom` are discarded.
        ///
        /// No-op if the cursor is outside [scroll_top, scroll_bottom].
        /// The cursor column is reset to 0 (xterm behavior). `wrap_pending` is cleared.
        /// All rows from cursor.row to scroll_bottom are marked dirty.
        pub fn insertLines(self: *Self, n: usize) void {
            const r = @as(usize, self.cursor.row);
            if (r < self.scroll_top or r > self.scroll_bottom) return;

            const blank = self.blankCell();
            const region_bottom = @as(usize, self.scroll_bottom);
            const region_height = region_bottom - r + 1;
            const count = @min(@max(n, 1), region_height);

            // Initialize row_map before permuting (same as partial-region scroll)
            // if (self.row_map_is_identity) {
            //     for (0..self.active_rows) |i| self.row_map[i] = @intCast(i);
            //     self.row_map_is_identity = false;
            // }

            // Rotate RIGHT by count = LEFT by (region_height - count).
            // Brings evicted bottom rows to [r .. r+count-1];
            // shifts [r .. region_bottom-count] down to [r+count .. region_bottom].

            // std.mem.rotate(u16, self.row_map[r .. region_bottom + 1], region_height - count);
            self.rotateRowMapRegion(r, region_bottom, count, .right);

            // Shift rows [r .. region_bottom-count] down to [r+count .. region_bottom]
            // bottom-up to avoid overwriting source rows before they are copied.
            // Also shift line_attrs in lockstep.
            // if (count < region_height) {
            //     var dst: usize = region_bottom;
            //     while (dst >= r + count) : (dst -= 1) {
            //         const src_logical = dst - count;
            //         @memcpy(
            //             self.rowMut(dst)[0..self.active_cols],
            //             self.row(src_logical)[0..self.active_cols],
            //         );
            //         self.line_attrs[self.physRow(dst)] = self.line_attrs[self.physRow(src_logical)];
            //     }
            // }

            // Fill the newly inserted lines with blanks;  reset line_attrs to .normal.
            for (r..r + count) |blank_r| {
                //  @memset(self.rowMut(blank_r)[0..self.active_cols], blank);
                self.clearRow(blank_r, blank);
                self.line_attrs[self.physRow(blank_r)] = .normal;
            }

            // xterm resets cursor column to 0 on IL.
            self.cursor.col = 0;
            self.cursor.wrap_pending = false;

            // Mark all affected rows dirty
            self.dirty_rows.setRangeValue(.{ .start = r, .end = region_bottom + 1 }, true);
            self.cached_row = max_u16;
            self.bump();
        }

        /// Delete Lines (DL / CSI Ps M).
        ///
        /// Deletes `n` lines at the cursor row within the scroll region.
        /// Lines below the cursor shift up by `n`; blank lines fill from
        /// `scroll_bottom` upward.
        ///
        /// No-op if the cursor is outside [scroll_top, scroll_bottom].
        /// The cursor column is reset to 0 (xterm behavior). `wrap_pending` is cleared.
        /// All rows from cursor.row to scroll_bottom are marked dirty.
        pub fn deleteLines(self: *Self, n: usize) void {
            const r: usize = @intCast(self.cursor.row);
            const region_bottom = @as(usize, self.scroll_bottom);

            // Cursor outside the scroll region (no-op).
            if (r < self.scroll_top or r > region_bottom) {
                @branchHint(.cold);
                return;
            }

            // ECMA-48 S8.3.42: Ps defaults to 1; treat 0 as 1.
            const blank = self.blankCell();
            const region_height = region_bottom - r + 1;
            const count = @min(@max(n, 1), region_height);

            // if (self.row_map_is_identity) {
            //     for (0..self.active_rows) |i| self.row_map[i] = @intCast(i);
            //     self.row_map_is_identity = false;
            // }

            self.rotateRowMapRegion(r, region_bottom, count, .left);

            // Rotate LEFT by count.
            // Shifts [r+count .. region_bottom] up to [r .. region_bottom-count];
            // brings evicted top rows to [region_bottom-count+1 .. region_bottom].
            // std.mem.rotate(u16, self.row_map[r .. region_bottom + 1], count);

            // Move rows upward
            // Bulk-copy: shift rows [r+count .. region_bottom] up to
            // [r .. region_bottom-count] (top-down is safe: dst < src always).
            // Also shift line_attrs in lockstep.
            // const move_count = region_height - count;
            // for (0..move_count) |i| {
            //     const src_logical = r + count + i;
            //     const dst_logical = r + i;
            //     @memcpy(
            //         self.rowMut(dst_logical)[0..self.active_cols],
            //         self.row(src_logical)[0..self.active_cols],
            //     );
            //     self.line_attrs[self.physRow(dst_logical)] = self.line_attrs[self.physRow(src_logical)];
            // }

            // Fill the vacated tail with blanks; reset line_attrs to .normal.
            const blank_start = region_bottom + 1 - count;
            for (blank_start..region_bottom + 1) |blank_r| {
                // @memset(self.rowMut(blank_r)[0..self.active_cols], blank);
                self.clearRow(blank_r, blank);
                self.line_attrs[self.physRow(blank_r)] = .normal;
            }

            self.cursor.col = 0;
            self.cursor.wrap_pending = false;
            self.dirty_rows.setRangeValue(.{ .start = r, .end = region_bottom + 1 }, true);
            // for (r..region_bottom + 1) |dirty_r| self.dirty_rows.set(dirty_r);
            self.cached_row = max_u16;
            self.bump();
        }

        /// Advance the cursor to the next tab stop, up to `n` times (HT / CHT / CSI Ps I).
        ///
        /// Each step moves the cursor to the next set bit in `tab_stops`.
        /// If no tab stop exists to the right of the cursor, the cursor stop
        /// at the last column (`active_cols-1`). A tab never triggers a line
        /// wrap, also the `wrap_pending` is always cleared.
        pub fn tabForward(self: *Self, n: usize) void {
            const times: usize = if (n == 0) 1 else n;
            const old_col = self.cursor.col;
            var col = @as(usize, self.cursor.col);
            var i: usize = 0;
            while (i < times) : (i += 1) {
                if (col >= self.active_cols - 1) break; // already at last column

                // Scan right for the next set tab stop.
                // Stop at active cols - 1 even if no tab stop is found there,
                // the cursor must not go out-of-bounds.
                var next = col + 1;
                while (next < self.active_cols - 1 and !self.tab_stops.isSet(next)) : (next += 1) {}
                col = next;
            }

            self.cursor.wrap_pending = false;
            self.cursor.col = @intCast(col);
            if (self.cursor.col != old_col) {
                self.dirty_rows.set(@as(usize, self.cursor.row));
                self.bump();
            }
        }

        /// Cursor Backward Tabulation (CBT / CSI Ps Z).
        ///
        /// Moves the cursor to the previous tab stop, `n` times.
        /// A parameter of 0 is treated as 1 (ECMA-48 S8.3.16).
        ///
        /// If no tab stop exists to the left of the current column, the cursor
        /// moves to column 0. The cursor never moves to a column to the right
        /// of its current position and never scrolls.
        ///
        /// `wrap_pending` is cleared — a pending wrap is cancelled by any
        /// horizontal cursor movement. The cursor row is marked dirty.
        pub fn tabBackward(self: *Self, n: usize) void {
            const times: usize = if (n == 0) 1 else n;
            const old_col = self.cursor.col;
            var col = @as(usize, self.cursor.col);

            for (0..times) |_| {
                if (col == 0) break; // already at leftmost column

                // Scan left from col-1 for the nearest set tab stop.
                // If none is found, the loop exits at prev=0 (column 0 is the
                // implicit left margin — always a valid landing position).
                var prev = col - 1;
                while (prev > 0 and !self.tab_stops.isSet(prev)) : (prev -= 1) {}
                col = prev;
            }

            self.cursor.col = @intCast(col);
            self.cursor.wrap_pending = false;
            if (self.cursor.col != old_col) {
                self.dirty_rows.set(@as(usize, self.cursor.row));
                self.bump();
            }
        }

        /// Set a tab stop at the current cursor column (HTS / ESC H).
        ///
        /// Tab stops are stored in `tab_stops` as a bit set indexed by column.
        /// Setting a sto that is already set is a no-op.
        ///
        /// Tab stops do not affect visible cell content, so no need to emit bump.
        pub fn setTabStop(self: *Self) void {
            self.tab_stops.set(@as(usize, self.cursor.col));
        }

        /// Clear tab stops (TBC / CSI Ps g).
        ///
        /// Clear Tab Stop (`TBC`, CSI Ps g).
        ///
        /// Tab stops do not affect visible cell content, so no bump is emitted.
        pub fn clearTabStop(self: *Self, mode: TabClear) void {
            switch (mode) {
                .at_cursor => self.tab_stops.unset(@as(usize, self.cursor.col)),
                .all => self.tab_stops = .empty,
            }
        }

        /// Erase Characters (ECH / CSI Ps X).
        ///
        /// Replaces `n` characters starting at the cursor position with blank cells
        /// using the current background color. The cursor does NOT move, and
        /// characters to the right of the erased region are NOT shifted (unlike
        /// DCH / `deleteChars`, which shifts remaining character left).
        ///
        /// `n==0` is treated as `n=1` (ECMA-48 S8.3.38 default parameter rule).
        /// The erase region is clamped to `[cursor.col, active_cols]`
        /// so over-large values are safe.
        pub fn eraseChars(self: *Self, n: usize) void {
            const count = @max(n, 1);
            const col = @as(usize, self.cursor.col);
            const end = @min(col + count, @as(usize, self.active_cols));
            const blank = self.blankCell();

            const r = self.rowMut(self.cursor.row);

            // If erasing starts mid-wide-char (right-half), clear the left half too.
            if (col > 0 and r[col].kind == .wide_right) r[col - 1] = blank;
            // If erasing ends mid-wide-char (left half), clear the right half too.
            if (end < self.active_cols and r[end - 1].kind.columnSpan() == 2) r[end] = blank;

            @memset(r[col..end], blank);
            self.bump();
        }

        /// Soft Terminal Reset (DECSTR / CSI ! p), screen part.
        ///
        /// Follows xterm (`charproc.c` ReallyReset): DECTCEM visible, IRM
        /// replace, DECOM absolute, DECSTBM full page, G0-G3/GL/GR default,
        /// SGR normal, the DECSC save slot to home with default attributes
        /// and charsets, DECAWM and reverse wrap back to their startup
        /// values (on and off) and the cursor style to the default. The
        /// VT510 table (DEC STD 070) turns DECAWM off instead; xterm's
        /// `rs2`/`is2` send DECSTR, so that would stop wrapping after
        /// `reset` or `tput init`. Everything else stays, including
        /// DECSCNM, tab stops, cells, line attributes and the cursor
        /// position. `Terminal.softReset` does the terminal items.
        pub fn softReset(self: *Self) void {
            self.scroll_top = 0;
            self.scroll_bottom = @intCast(self.active_rows - 1);

            self.canonicalizeRowMap();

            self.cursor.attr = .{};
            self.cursor.charset = .{};
            self.cursor.origin = false;
            self.cursor.wrap_pending = false;

            self.cursor.style = .default;

            self.mode.cursor_visibility = true;
            self.mode.insert = false;
            self.mode.auto_wrap = true;
            self.mode.reverse_wrap = false;

            self.saved_cursor = .{};

            self.cached_row = max_u16;
            self.setDirtyAll();
            self.bump();
        }

        /// Blanks the active area and drops the scrollback, the line
        /// attributes, the graphemes and the style table, for the
        /// alternate screen's 1047 and 1049 clears. Cursor position, modes
        /// and margins are kept and a pending wrap is cleared, as xterm's
        /// ClearScreen does; the pen is interned again because its IDs
        /// pointed into the old table.
        pub fn clearForAltScreen(self: *Self) void {
            // The ring goes back to identity before the clear, which writes
            // physical rows 0 to active_rows directly.
            self.scroll_offset = 0;
            self.row_map_is_identity = true;
            self.cached_row = max_u16;

            @memset(self.cells[0 .. @as(usize, self.active_rows) * max_cols], Cell{});
            @memset(self.line_attrs[0..self.active_rows], .normal);

            self.grapheme_table.clearRetainingCapacity();
            self.grapheme_reverse.clearRetainingCapacity();
            self.next_grapheme_id = first_grapheme_id;
            self.grapheme_compact_at = grapheme_compact_min;
            _ = self.grapheme_arena.reset(.retain_capacity);

            self.styles.reset();
            self.urls.reset();
            self.internPen();
            self.cursor.wrap_pending = false;

            if (comptime is_scrollback_used) {
                self.scrollback_used = 0;
                self.viewport_offset = 0;
            }

            self.setDirtyAll();
            self.bump();
        }

        /// Hard Reset (RIS | ESC c).
        ///
        /// Full factory reset. Clears the entire active area, resets all terminal state to
        /// power-on defaults, and (on the primary screen) clears the scrollback buffer and
        /// snaps the viewport to the live view.
        ///
        /// This is the nuclear option. Use `softReset` when only state needs resetting without
        /// disturbing cell content or history.
        pub fn hardReset(self: *Self) void {
            // .{} restores all defaults:
            //   auto_wrap=true, cursor_visible=true, allow_col_132=true,
            //   auto_repeat=true, everything else false.
            self.mode = .{};

            self.cursor = .{};
            self.saved_cursor = .{};

            self.scroll_top = 0;
            self.scroll_bottom = @intCast(self.active_rows - 1);

            self.resetTabStops();

            self.last_char = 0;

            // Content is about to be wiped unconditionally below, so there is
            // nothing to canonicalize. Just force identity directly.
            self.row_map_is_identity = true;
            self.row_map_lo = 0;
            self.row_map_hi = 0;

            @memset(self.line_attrs[0..self.ring_rows], .normal);
            @memset(self.cells[0 .. @as(usize, self.active_rows) * max_cols], Cell{});
            self.scroll_offset = 0;
            // Every cell and the pen are default now.
            self.styles.reset();
            self.urls.reset();

            _ = self.grapheme_arena.reset(.retain_capacity);
            self.grapheme_table.clearRetainingCapacity();
            self.grapheme_reverse.clearRetainingCapacity();
            self.next_grapheme_id = first_grapheme_id;
            self.grapheme_compact_at = grapheme_compact_min;

            if (comptime is_scrollback_used) {
                self.scrollback_used = 0;
                self.viewport_offset = 0;
            }

            self.cached_row = max_u16;
            self.setDirtyAll();
            self.bump();
        }
    };
}
