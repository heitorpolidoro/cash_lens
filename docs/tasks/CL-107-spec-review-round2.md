VERDICT: NEEDS_REVISION

Findings-only re-review (round 2). The spec file `docs/tasks/CL-107-spec.md` is
unchanged since the previous round: the only commit touching it is 31c5447
(the original spec), and the referenced lines (31-32, 85-90, 100-103, 125, 133)
read exactly as before. Neither prior blocking finding is resolved.

Evidence re-checked:
- `lib/cash_lens_web/router.ex:15` — `plug CashLensWeb.Plugs.PendingImportCount`
  is in the `:browser` pipeline, after `:fetch_current_user` (which pins the user).
- `lib/cash_lens_web/plugs/pending_import_count.ex:20-25` — `call/2` runs
  `CashLensWeb.PendingImportCount.count(current_user)`, a query outside the
  controller action and outside any LiveView callback, so it pays its own bind.

## Blocking Findings
- (Unresolved from round 1) Expected Result 1 / TC-1 / Test Criteria (spec lines 100-103, 125, 133): `CashLensWeb.Plugs.PendingImportCount` (router.ex:15, `:browser` pipeline) runs `PendingImportCount.count/1` on every HTTP request with the user pinned, outside `PageController.action/2` and outside LiveView callbacks, and the spec keeps it untouched (lines 31-32). So `GET /` issues 2 binds (plug + action), not ≤ 1, and each disconnected LiveView render issues 4 (plug + on_mount hook + mount + handle_params), not ≤ 3. The budgets in Test criteria, TC-1 and Expected Result 1 must be corrected (GET / ≤ 2, disconnected ≤ 4, connected ≤ 3), or the approach must wrap the plug pipeline/the plug's count so it shares the action's transaction.
- (Unresolved from round 1) Approach / Test Criteria (spec lines 85-90, 101-103): QueryCounter is specified to tally binds from the collecting process plus processes whose `:"$callers"` contains it. Under `Phoenix.LiveViewTest`, `live(conn, path)` runs the disconnected render in the test process and the connected mount in the LiveView process, so a single tally sums both phases and cannot assert the separate connected/disconnected budgets TC-1 requires. The spec must say how binds are attributed per process (e.g. counts keyed by pid, test-process vs. others), or how the test isolates the two phases (e.g. measuring the disconnected render via `get(conn, path)` separately from `live/2`).

## Suggestions
- When fixing the budgets, state the per-source breakdown next to each number (as lines 101-103 already do for connected mount) so QA can see why each budget is what it is.
