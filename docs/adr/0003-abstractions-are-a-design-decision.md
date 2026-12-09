# ADR-0003 — Abstractions are a design decision, not a consumer count

Status: superseded (rewritten 2026-12)
Date: 2026-07-10

## Context

The original ADR-0003 held that an interface is extracted only when two concrete
implementations exist and the duplication is obvious — "abstractions earned by duplication,
never stubbed" (the file was `0003-abstractions-earned-by-duplication.md`). The intent was to avoid day-one scaffolding and YAGNI dead code.

That rule caused the problem it was meant to prevent. It licensed writing the duplicated
code first and refactoring it out later — deliberately causing duplication, then paying to
remove it. Worse, it let a module reach straight into another module's fields until the
duplication "showed up," which is exactly the field-access mess the engine-boundary work
(#165) exists to clean up. The boundary is a design decision, not an accident of how many
consumers happened to appear.

## Decision

**The seam is decided up front. A consumer depends on the abstraction from its first use;
the second consumer just plugs in.**

- The engine is opaque because it owns the invariants, not because two files happened to
  reach `engine.state.*`. The boundary is designed, then enforced.
- A command module takes a narrow handle of exactly the fields it needs, from the first
  command that needs it. We do not write `engine.state.board` directly and "extract later."
- Do not write duplicated code first and refactor it out. Design the seam, then write each
  consumer against it once.

## Consequences

- No deliberate duplication-then-cleanup cycles. The refactor cost is paid once, at design
  time, not twice.
- A module's public surface is the boundary it was designed to have, not the accumulation
  of whatever call sites reached into it before someone noticed.
- SOLID's Interface Segregation and Dependency Inversion are applied as design principles,
  not as a reaction to a consumer count.
