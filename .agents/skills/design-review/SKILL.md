---
name: design-review
description: "Reviews one design document for completeness, internal consistency, implementability, and design standards. Before handing to programmers."
---

# Design Review

## Phase 0: Parse Arguments

Arguments:
- `<doc-path>`: the design doc to review, e.g. `docs/design/<slug>.md`. Required. If missing, ask with the question tool.
- `--review full|lean|solo`: review depth. Default `lean`.
  - `full`: all phases, plus specialist review (Phase 3b) through `orchestrator`.
  - `lean`: all phases, no specialists. Single-session analysis.
  - `solo`: Phases 1-4 only, no specialists, no Phase 5 prompts. Use when another skill calls this one.
- `--workflow full|standard|minimal`: validation tier. Default `standard`. Read the feature's own `design.md` and `AGENTS.md` first; if the doc states its tier, use that.

**Tier scope for the document:**
- `full`: all 8 sections validated; any missing section blocks approval.
- `standard`: the 5 required sections (Overview, Detailed Rules, Edge Cases, Dependencies, Acceptance Criteria) block if missing. Formulas blocks only when the system defines numeric rules (rates, curves, thresholds, costs). Player Fantasy and Tuning Knobs are advisory.
- `minimal`: no full GDD is expected. Validate the 5 standard sections advisorily.

Ask with the question tool before any file write. Never assume an answer.

---

## Phase 1: Load Documents

1. **Freshness.** This repo has no receipt tooling. Always run the full review. Say so in the output.
2. **Read the target doc in full.** It may be large: read it in ranges by heading. Find headings with Grep (pattern `^#`, content mode), then Read those ranges with offset and limit.
3. **Read project context.** Read `AGENTS.md` (conventions) and `docs/GDD.md` (pillars, feature index). Read `docs/ARCHITECTURE.md` if the doc touches scene flow, signals, save format, or randomness.
4. **Cross-document facts.** Grep sibling docs for entities and values this doc names. Read only the docs its Dependencies section lists. Do not read all of `docs/design/`.
5. **Dependency validation.** For every system in the Dependencies section, check with Glob that its doc exists under `docs/design/`. Flag each missing one as a broken reference.
6. **Lore and pillars.** If `docs/GDD.md` or `design/narrative/` exists, read the pillars and note any mechanic that contradicts them.
7. **Prior review.** Check the doc's History section for an earlier review line. If one exists, this is a re-review: track whether prior blocking items were addressed.

---

## Phase 2: Completeness Check

Find the section headings with Grep (pattern `^#`). Mark each section PRESENT, ABSENT, or PLACEHOLDER (only `[To be designed]` or equivalent). Treat PLACEHOLDER as missing.

Accept `## Detailed Design` as satisfying the "Detailed Rules" requirement.

Then mark each section REQUIRED or ADVISORY per the tier:

- [ ] Overview (one-paragraph summary) — REQUIRED at all tiers
- [ ] Player Fantasy (intended feeling) — REQUIRED at `full`; ADVISORY at `standard`
- [ ] Detailed Rules / Detailed Design (unambiguous mechanics) — REQUIRED at `full` and `standard`
- [ ] Formulas (all math defined with variables) — REQUIRED at `full`; at `standard`, REQUIRED when the system defines numeric rules, else ADVISORY
- [ ] Edge Cases (unusual situations handled) — REQUIRED at `full` and `standard`
- [ ] Dependencies (other systems listed) — REQUIRED at `full` and `standard`
- [ ] Tuning Knobs (configurable values) — REQUIRED at `full`; ADVISORY at `standard`
- [ ] Acceptance Criteria (testable success conditions) — REQUIRED at `full` and `standard`

A missing REQUIRED section blocks approval. A missing ADVISORY section is a recommendation only.

A section marked PRESENT can still fail if it is an empty heading. Read any section the verdict depends on.

---

## Phase 3: Consistency and Implementability

**Internal consistency:**
- Do the formulas produce values that match the described behavior?
- Do edge cases contradict the main rules?
- Are dependencies bidirectional (does the other system know about this one)?

**Implementability:**
- Are the rules precise enough for a programmer to implement without guessing?
- Are there hand-wave sections with missing details?
- Are performance implications considered?
- Is every acceptance criterion independently testable? Flag each one that is not, quoting it. "Feels balanced", "works correctly", and "performs well" are not criteria. Give a measurable rewrite for each.

**Cross-system consistency:**
- Does this conflict with any existing mechanic?
- Does this create unintended interactions with other systems?
- Is this consistent with the game's pillars and tone?

**Shared values, anywhere in the doc.** A value restated in a table or a variant note contradicts a shared value just as much as one in Detailed Rules. List the entity names and numeric values from the related docs. Then search the whole target doc once, case-insensitive, writing each `_` as `[_ ]` so `example_entity` also matches "Example entity":

```
grep -n -i -E 'example[_ ]entity|example[_ ]item|health' [target-doc-path]
```

Check every printed line against the related docs. A line that gives an entry a different value contradicts its owning doc. List it under Required Before Implementation with its line number, this doc's value, and the owner's value. If no related doc defines values, say so in Phase 4.

---

## Phase 3b: Adversarial Specialist Review (`full` only)

**Skip in `lean` or `solo`.** In `full`, this phase is mandatory.

Before spawning, print: "Full review: spawning specialist agents in parallel. This typically takes several minutes. Use `--review lean` for a faster single-session analysis."

### Step 1 — Identify the domains

Using the doc already loaded in Phase 1, list every domain it covers: economy, combat, AI, level layout, progression, UI, narrative, feel, multiplayer, audio, performance, engine APIs, acceptance criteria, data schema, any gameplay system. A doc can cover several.

### Step 2 — Hand the specialist pass to the orchestrator

Spawn the `orchestrator` subagent once. It chooses which specialists to run from its roster, based on the domains, and runs them in parallel. Do not pick specialists here.

Give it:
- the doc path and its section headings (read by section, not whole)
- the domain list from Step 1
- the structural findings so far
- the adversarial brief below

**Adversarial brief for every specialist:**
> "Here is the design doc for [system] and the main review's structural findings so far.
> Your job is NOT to validate this design — your job is to find problems.
> Challenge the design choices from your domain expertise. What is wrong,
> underspecified, likely to cause problems, or missing entirely?
> Be specific and critical. Disagreement with the main review is welcome.
> Read the doc by section: find the headings with Grep (pattern `^#`, content mode)
> and Read those ranges with offset and limit."

If the orchestrator reports that no roster agent covers a domain, record that domain as not reviewed by a specialist, and say so in Phase 4.

**Extra instructions per agent type** (the orchestrator passes these on):
- **`game-designer`**: anchor the review to the Player Fantasy in the doc. Does the design deliver it? Flag rules that serve implementability but undermine the feeling.
- **`systems-designer`**: for every formula, plug in boundary values. Report any output that goes negative, divides by zero, becomes infinite, or is nonsensical at the extremes.
- **`qa-lead`**: review every acceptance criterion. Flag any not independently testable. Suggest concrete rewrites.

### Step 3 — Senior synthesis

Ask the orchestrator to synthesise the findings: the doc path, all specialist findings, and any disagreements. Ask: "What are the most important issues? Do you agree with the specialists? What is your overall verdict: APPROVED, NEEDS REVISION, or MAJOR REVISION NEEDED?"

The synthesis is the final verdict, in this skill's verdict words. If the orchestrator has no senior role in its roster, write the synthesis in this session and label it "synthesised in session, no senior agent".

### Step 4 — Surface disagreements

If specialists disagree with each other or with the synthesis, present the disagreement in Phase 4. Do not silently pick one view.

Tag every finding with its source: `[game-designer]`, `[godot-qa]`, `[synthesis]`, etc.

---

## Phase 4: Output Review

```
## Design Review: [Document Title]
Review depth: [full / lean / solo] · Workflow: [full / standard / minimal]
Agents consulted: [list, or "none (lean/solo)"]
Re-review: [Yes — prior verdict was X on YYYY-MM-DD / No — first review]
Hand-checked: [any step done by hand instead of a script, e.g. structure check]

### Completeness: [X/N sections present, N = count REQUIRED at this tier]
[List only missing REQUIRED sections. Mark ADVISORY gaps separately as "advisory at standard".]

> Do not hardcode `/8`. N is 8 at `full`, 5 at `standard` (+ Formulas when the system
> defines numeric rules), 0 at `minimal`.

### Dependency Graph
- ✓ enemy-definition-data.md — exists
- ✗ loot-system.md — NOT FOUND

### Shared Values
[Terms searched, number of lines printed, each conflict with its line number.
If nothing to search: "No related values: values not cross-checked."]

### Required Before Implementation
[Numbered list of blocking items. Each tagged with source.]

### Recommended Revisions
[Numbered list of important, non-blocking items. Source-tagged.]

### Specialist Disagreements
[Cases where agents disagreed. Present both sides.]

### Nice-to-Have
[Minor, low priority.]

### Synthesis
[Overall assessment.]

### Scope Signal
- **S** — single system, no formulas, no new ADRs, <3 dependencies
- **M** — moderate, 1-2 formulas, 3-6 dependencies
- **L** — multi-system, 3+ formulas, may need new ADR
- **XL** — cross-cutting, 5+ dependencies, multiple ADRs likely
Label: "Rough scope signal: M (project owner should verify before scheduling)"

### Verdict: [APPROVED / NEEDS REVISION / MAJOR REVISION NEEDED / NOT ASSESSED]

> **`NOT ASSESSED` when the review could not be performed.** Use it when the target
> doc is absent, unreadable, or empty of the sections under review, or when a doc it
> depends on is missing so the criteria cannot be applied. Name what was unavailable
> and which skill produces it.
>
> `APPROVED` is the dangerous default: a review that could not find its input has not
> approved anything. `NOT ASSESSED` outranks `APPROVED`. It does not outrank the two
> revision verdicts, because a known problem is more actionable than an unknown one.
```

This phase writes no files.

---

## Phase 5: Next Steps

Ask with the question tool for every closing choice. Never end with plain text.

**If NOT ASSESSED:** write nothing. Offer: `[A] Write the missing doc first` / `[B] Stop here`.

**If NEEDS REVISION or MAJOR REVISION NEEDED**, offer:
- `[A] Revise the doc now — address blocking items together`
- `[B] Stop here — revise in a separate session`
- `[C] Accept as-is and move on` — only when Required Before Implementation is empty. With any blocking item, offer [A] and [B] only.

If the user picks [A]: ask design-decision questions in one batch with the question tool before editing. Then apply the revisions, show a table (blocker → fix applied), and close with a question tool prompt: `[A] Re-review in a new session` / `[B] Accept revisions — mark In Review` / `[D] Stop here`.

**If APPROVED:** ask whether to update the tracking records (both may be selected):
- set the feature's status in `docs/GDD.md`'s feature index to `designed` (or the next status the feature needs), matching the doc's status line exactly
- append a History line to the doc

**Any tracking write** (after the user says yes): edit the doc's status line and History section in place, and add one change-log line to `docs/GDD.md`. The index status must equal the doc's status.

History line format:
```
- YYYY-MM-DD — review: [APPROVED / NEEDS REVISION / MAJOR REVISION NEEDED]. Blocking: [count]. Recommended: [count]. Depth: [full/lean/solo]. Workflow: [tier].
```

**Final closing question** (after writes, if any). Build options from what exists:
- `Review [other-doc] next — [system] is still [status]` (if another doc needs review)
- `Write the design doc for [next-system]` (next Not Started feature in `docs/GDD.md`)
- `Stop here`

Mark the most pipeline-advancing option `(recommended)`.
