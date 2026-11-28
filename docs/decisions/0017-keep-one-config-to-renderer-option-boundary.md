# 0017: Keep one config-to-renderer option boundary

- Status: accepted
- Date: 2026-11-28
- Deciders: Kbgjtn (maintainer)
- Tickets: follow-up to #139
- Supersedes: 0014 (decision 2 only)

## Context

ADR 0014 decision 2 named `src/renderer/decoration_config.zig` as the builder
of the single `Decoration.Option`. Later,
`src/renderer/view_options.zig` became the boundary module for the other
visual sections, with `selection`, `cursor` and `scrollbar` mappings named
after their target option. The decoration mapper was left as a one-off with a
generic `build` function and a private color helper duplicating
`Rgb.toArray()` (`src/color/Rgb.zig:20`).

The ownership split itself is sound: `[decoration]` and `[hyperlink]` own the
user settings; `Decoration.Option` owns its nested `Colors`, `Curly` and
`Link` helpers and the font-derived `Metrics.resolve`. Only the module and
name are inconsistent, and ADR 0014's decision record must not drift from
the code.

## Decision

All mappings from config sections to renderer option structs live in
`src/renderer/view_options.zig`, named after the target option:
`selection`, `cursor`, `scrollbar` and `decoration`. One effective value is
built once from config and `App` passes that same value to both
`Frame.Builder` and `Renderer`: no second default copy and no per-call
mutation of config state. Renderer option types own their nested helpers and
do not import the `Config` aggregate.

ADR 0014 decisions 1 and 3–5 remain in force. Only decision 2's module name
changes; the "one value, built once" invariant does not.

## Alternatives considered

- **Keep `decoration_config.zig` and rename only the function.** No ADR
  change, but two boundary modules remain side by side, so the next mapper
  still has no clear home; rejected.
- **Add `Option.fromConfig` in `Decoration.zig`.** Puts a config dependency on
  the renderer value type and breaks the builder/value split of ADR 0014;
  rejected.
- **Build renderer options inside `config/`.** Config would have to know the
  renderer's layout and `[3]u8` shader colors; wrong layer; rejected.

## Consequences

- Four mappers and their tests now live in one module, `view_options.zig` and
  `view_options_test.zig`; the old mapper and test are deleted.
- No runtime behaviour change: `Decoration.Option` keeps its 180 B / align 4
  layout and its nested helpers.
- `App.zig` calls `view_options.decoration(...)` in place of
  `decoration_config.build(...)`; both consumers still receive the same value.
- ADR 0014 is marked superseded by this decision.
