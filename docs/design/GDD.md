# <Game title> — Game Design Document

**Version:** 0.1 · **Updated:** YYYY-MM-DD · [Features](#feature-index) · [Decisions](#decisions) · [Change log](#change-log)

## Summary
<One paragraph: genre, what the player does, what makes it different, and the constraint every system budgets against.>

| | |
|---|---|
| Genre and camera | <genre; camera> |
| Audience | [ASSUMPTION] <audience> |
| Platforms and input | <platforms; input>. Minimum hardware: <min target>. |
| Session | <what one session or run looks like> |
| Engine | Godot 4.7, Forward Plus renderer; see [visual direction](visual-direction.md) and [performance budget](performance-budget.md) |
| Scope | [ASSUMPTION] <scope> |
| References | <references and what each one is a reference for> |

## Pillars
1. **<Pillar name>.** <What it means and what defers to it.>

## Core loop
```
<start> → <main activity> → <reward> → <return>
```
- **Seconds:** <moment-to-moment actions>.
- **Minutes:** <encounter or room loop>.
- **Session and between sessions:** <progression>.

## Difficulty
<How difficulty is chosen, what it scales and where the values live.>

| Parameter | 0.0 | 0.5 | 1.0 |
|---|---|---|---|
| <parameter> | <value> | <value> | <value> |

## Feature index
| Feature | Status | Scope | Summary | Docs |
|---|---|---|---|---|
| <Feature> | idea | MVP | <one line> | [design](features/_template/design.md) |

## Milestones
1. **M1, <name>:** <features> · done when: <observable condition>.

## Decisions
| ID | Date | Decision | Alternatives considered | Why | Affects |
|---|---|---|---|---|---|
| D-001 | YYYY-MM-DD | <decision> | <alternatives> | <reason> | <links> |

## Open questions
- **Deferred work:** items already noticed, to revisit or add later, are listed in [deferred](deferred.md).
- **Assumptions to confirm:** every `[ASSUMPTION]` is an unvalidated starting number; each value's home is the linked feature note's Formulas / Tuning Knobs section.

## Change log
**0.1 (YYYY-MM-DD):** first draft.
