VERDICT: APPROVED

Task: CL-102 — Keep the possible-duplicates warning until every duplicate is resolved
Mode: round 1 (full review)

## Blocking Findings
None.

## Suggestions
- TC-7 (`mix test` / format / credo) is linked to AC-4 but does not prove it; it is a repo-wide gate. Consider linking it to the AC whose tests it runs, or keeping it as a stand-alone expected result only.
- Expected result "Another user's pending rows never appear in either count" is only exercised for the badge (TC-5). Consider adding to TC-1 a second user's seeded row so the banner's isolation is also asserted (the banner reads `length(list_pending_rows/1)`, which is already `Ownership.scope`d, so the risk is low).
- `nav_groups/1` is also called by the helper at `layouts.ex:158` (active-path lookup). If the badge is passed into `nav_groups`, keep that caller working (default argument) — the spec's "count is passed in, not queried" leaves the exact signature to the implementer, which is fine since tests target `#nav-pending-imports`.
- The collapsed-sidebar dot in the mock has no id; tests only target the expanded `#nav-pending-imports`. Consider giving the dot a stable id (e.g. `nav-pending-imports-dot`) so it can be asserted too.

## Evidence
- Code matches the diagnosis: `import_live/index.ex:68,74` banner reads `@import_pending_count`; zeroed at line 703; set from the last summary in `note_import/2` (line 990); clamped with `min/2` in `resolve_pending` (lines 886–887). `assign_pending/1` (line 994) loads `list_pending_rows/1`.
- `Transactions.count_pending_rows/1` (transactions.ex:2656) counts all scoped rows including `matched_transaction_id: nil`, while `list_pending_rows/1` (2667) auto-resolves those first — the spec's narrowing makes badge and list agree. Correct.
- App layout reach: `live_session :default` (router.ex:96, `layout: {Layouts, :app}`, on_mount list with `ActivePath`) is the only live_session using it; controller renders using it are `PageController.home` and `UserAccountController.show`, both behind `:browser` with `:fetch_current_user` (router.ex:14). The hook + plug cover every app-layout screen. Nothing calls `Layouts.app` as a function component, so no other caller needs the assign; a default of `0` in the helper covers anything else.
- Global-rule check: the new `:browser` plug runs on every browser route, including login/privacy pages; the spec makes it assign only when `current_user` is present, so unauthenticated pages are unaffected.
- Behavior registry ("Imports and parsers" area): the existing line "The import screen uploads files and reviews pending duplicate rows." is extended by a `changed:` line; the sidebar badge is an `added:` line. No unlisted contradiction.
- Mock `docs/tasks/CL-102-mock.html` exists and shows banner with count, banner gone at zero (`#pending-empty`), clean import keeping the banner, reload, badge on another screen, badge expanded and collapsed, `99+`. Script uses `document.getElementById` via `el()`; no bare-id globals.
- Criteria links: AC-1..AC-4 each have ≥1 TC (AC-1: TC-1, TC-6; AC-2: TC-2; AC-3: TC-3; AC-4: TC-4, TC-5, TC-7); every TC links to exactly one existing AC; no repeated ids.
- Expected results: 6 single-sentence, mechanically verifiable lines, all covered by the Approach/TCs. `operator_expected_results` is empty. All documents in English.
- Scope: one PR-sized change (one context function, one LiveView, one hook, one plug, layout, router, tests).
