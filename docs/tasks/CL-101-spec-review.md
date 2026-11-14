VERDICT: APPROVED

Round 2, findings-only re-review of `docs/tasks/CL-101-spec.md`.

## Previous findings — verification

1. **Written date of repriced entries (AC-3)**: resolved. The new "Date of repriced
   items" paragraph says the list-resolved date wins. Every item written from a pack
   group (repriced, kept from the list, or kept after a detail-page error, new
   `<id>-<n>` / `<id>-pN` ids included) is stamped with the resolved date of the
   group's first list entry, through a pure helper applied after repricing. The
   fallback is defined too: the detail date is used only when the list entry is
   unresolved, kept as is if it has a year, otherwise unchanged and counted as
   unresolved. The new test "repriced items take the group's list date" covers both
   branches: X-1 and X-p2 are written as `"31 de out. de 2025"`, and with an
   unresolved list entry `"10 de maio de 2026"` is kept as is. TC-7 → AC-3 and expected
   result 5 point to it. Files touched now lists the stamping helper.
2. **Written date of preserved entries, and AC-3 promising too much**: resolved. Merge
   and write now says preserved entries are written with their resolved year made
   explicit. That year is resolved against the modification date read at start-up,
   before this run writes the file. Unresolved preserved entries are copied verbatim.
   "merge keeps older orders" now includes U ("Data não encontrada"), checks that B is
   written as `"1 de jun. de 2025"`, and checks that U is copied verbatim. AC-3 now
   excludes dates that could not be read.

## Consistency pass (changed sections only)

- Merge example traced again with the modification date 2026-01-15. A (1 Nov) falls
  after Jan 15, so it resolves to 2025-11-01. B resolves to 2025-06-01 and C-p2 to
  2025-05-01. With cutoff 2025-10-01, A is dropped. C-p2 strips to C, so the batch's C
  replaces it. B is preserved with year 2025 and U is preserved verbatim. The output
  `[N, C, B, U]` is consistent.
- Seven new named tests are listed (cutoff, invalid, years, excluded, merge, written
  dates, repriced). This matches expected result 1 ("seven").
- Criteria links: AC-1 is covered by TC-1 and TC-2, AC-2 by TC-3, AC-3 by TC-4 and
  TC-7, and AC-4 by TC-5 and TC-6. Ids are unique, and every TC links to an AC that
  exists.
- Operator expected results: the six operator results are all kept. "six" became
  "seven" because a test was added, and the merge result was extended with "with their
  year written out". Both are extensions; none of the operator results is dropped or
  contradicted.
- The Behavior changes line was updated ("repriced items take their list date") and
  matches the Approach.

## Blocking Findings

None.

## Suggestions

- TC numbering is out of order (TC-7 is listed between TC-4 and TC-5). This is cosmetic
  only; renumbering would make the list easier to read.
- Carried over from round 1, still unaddressed and not blocking:
  - Merge matching strips only `-pN`. Say explicitly that `<id>-<n>` ids count as
    distinct orders.
  - Name the observable for "before a browser launches", for example that the
    browser-start log line is absent.
