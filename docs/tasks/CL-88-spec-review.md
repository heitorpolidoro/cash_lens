VERDICT: NEEDS_REVISION

Round 4 (findings-only re-review). I read the task through the Meridian API (spec_iterations: 3),
`docs/tasks/CL-88-spec.md` and `docs/tasks/CL-88-mock.html` in full. The spec the API serves is
the same as the worktree file. Neither of the two prior blocking findings has been fixed:

- "Files touched" (lines 68–84) is unchanged.
- The mock's `SCENARIOS` object (lines 110–135) is unchanged.

This is the fourth round in a row with the same two findings. The generator is not applying them,
so the `work` skill should treat this as a repeated-findings stop and not dispatch the generator
again.

## Blocking Findings

- Mock leaves a changed state out (check 8), unresolved since round 1. "What the section shows"
  (line 51–52) defines the candidate-list empty state "Nenhum pedido sem vínculo perto desta data."
  The mock's render code contains that string (line 228), but no scenario reaches it.
  - `SCENARIOS` (lines 110–135) still has only A (partial), B (empty), C (full) and D (other).
  - A, B and C are dated 2026-09-11 or 2026-09-13. `ORDERS` are dated 2026-09-02 to 2026-09-20,
    so every one of those scenarios has unlinked orders within 30 days.
  - In C the zero-remainder message replaces the list, and D hides the section.

  Fix: add a scenario such as "E. Paying line, no orders nearby", with `paying: true`,
  `linked: []` and a `tx.date` more than 30 days from every mock order (e.g. 2026-11-20).
- Files touched contradicts the Approach (ambiguity), unresolved since round 1. "When the section
  appears" (line 38) says the predicate "reuses CL-87's eligibility and pattern code rather than
  restating it".
  - "Files touched" (lines 73–74) only exposes the eligibility check from
    `lib/cash_lens/mercado_livre/order_links.ex`.
  - It does not list `lib/cash_lens/mercado_livre/order_matcher.ex`, where CL-87 keeps the
    Mercado Livre description regex and the installment marker.
  - This leaves two ways to build it: expose the pattern from CL-87's module, or restate the
    regex in `mercado_livre.ex`. Line 38 forbids the second.

  Fix: add `order_matcher.ex` to Files touched and name the public function it exposes, e.g.
  `OrderMatcher.ml_description?/1` (true when the description matches the pattern and has no
  installment marker), with no rule change.

## Suggestions

None.
