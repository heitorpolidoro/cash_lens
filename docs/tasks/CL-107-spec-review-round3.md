VERDICT: NEEDS_REVISION

Findings-only re-review (round 3). `docs/tasks/CL-107-spec.md` is still
unchanged: the only commit touching it on any branch is 31c5447 (the original
spec), the working copy has no modification, and the task's
`expected_results` (API) still read "≤ 1 RLS bind for `GET /`". The same
blocking findings have now come back for a third round with no edit, so the
generator does not appear to be producing a revision.

Evidence (unchanged from round 2):
- `lib/cash_lens_web/router.ex:15` — `plug CashLensWeb.Plugs.PendingImportCount`
  in the `:browser` pipeline, after `:fetch_current_user`.
- `lib/cash_lens_web/plugs/pending_import_count.ex:20-25` — `call/2` runs
  `CashLensWeb.PendingImportCount.count/1` outside the action and LiveView callbacks.

## Blocking Findings
- (Unresolved since round 1) Expected Result 1 / TC-1 / Test Criteria (spec lines 100-103, 125, 133): `CashLensWeb.Plugs.PendingImportCount` (router.ex:15, `:browser` pipeline) runs `PendingImportCount.count/1` on every HTTP request with the user pinned, outside `PageController.action/2` and outside LiveView callbacks, and the spec keeps it untouched (lines 31-32). So `GET /` issues 2 binds (plug + action), not ≤ 1, and each disconnected LiveView render issues 4 (plug + on_mount hook + mount + handle_params), not ≤ 3. Correct the budgets in Test criteria, TC-1 and Expected Result 1 (GET / ≤ 2, disconnected ≤ 4, connected ≤ 3), or wrap the plug's count so it shares the action's transaction.
- (Unresolved since round 1) Approach / Test Criteria (spec lines 85-90, 101-103): QueryCounter is specified to tally binds from the collecting process plus processes whose `:"$callers"` contains it. Under `Phoenix.LiveViewTest`, `live(conn, path)` runs the disconnected render in the test process and the connected mount in the LiveView process, so one tally sums both phases and cannot assert the separate connected/disconnected budgets TC-1 requires. Specify per-process attribution (e.g. counts keyed by pid) or how the test isolates the phases (e.g. disconnected render measured via `get(conn, path)` separately from `live/2`).

## Suggestions
- The spec has not been edited in three rounds; check that the spec generator is writing to the worktree's `docs/tasks/CL-107-spec.md` and updating `expected_results`.
