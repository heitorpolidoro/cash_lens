VERDICT: APPROVED

Round: findings-only re-review. The previous round raised two blocking findings. I checked each against the current `docs/tasks/CL-113-spec.md` and `docs/tasks/CL-113-mock.html` (commit 03e9472), and ran a consistency pass on the changed sections only (Scope, the new "Conversion notes — exact wording" table, Test criteria, TC-4/TC-6/TC-7/TC-8, ER 5, and the mock).

## Previous findings — verification

1. **The mock left changed states out. Resolved.**
   - (a) The "Atualizar com Rendimentos" modal is in the /accounts tab: `Saldo atual: US$ 1.250,00`, with a `USD` tag on the "Novo saldo atual" label.
   - (b) The "Ajustar Saldo Final" modal is in the /balances tab: `Saldo calculado` and `Diferença a lançar` in US$, with a `USD` tag on "Saldo real".
   - (c) The transaction form tag next to `Valor` follows the account select (`BRL` when nothing is selected).
   - (d) A "Detalhe (/accounts/:id)" tab shows `Saldo` in US$ with the P1/P2 caption.
   - (e) `account-group-row-viagem` shows the G1–G3 group note.
   - (f) A `.form-currency-tag` sits on both "Saldo Inicial (Base)" and "Saldo Atual (Ajustar)".
   - (g) The ok/mixed/none state buttons update the notes on the month cards, the forecast card, and the /balances footer (`bal-tot-note`).
   - The script reaches every element through `document.getElementById` or `querySelectorAll`. It never uses a bare id as a global.
2. **The missing-rate branch of AC-5 was neither specified nor tested. Resolved.**
   - The new wording table fixes the exact text for T1/T2/T3 (including the mixed case), G1–G3, P, R, X and F. It also sets alphabetical ordering, amber for any note with a missing currency, and a single source of truth (`conversion_note/2` / `conversion_note_short/2`, which return `nil` for BRL-only users).
   - The mock's `conversionNote` produces those strings exactly. The two conflicting strings from the previous round are gone.
   - TC-6 now asserts T1 with a stored USD rate, T3 `em R$ · sem cotação: USD (fora do total)` without one, and no `em R$ ·` text for a BRL-only user, on all five screens.
   - TC-7 covers the mixed T2/G2 case at unit level. ER 5 quotes T3.

Consistency pass: TC-7 and TC-8 each link to exactly one existing AC, and every AC still has at least one TC. ER 5 still says what operator result 5 says and adds detail to it. I found no new contradiction.

## Blocking Findings
None.

## Suggestions
- Scope 3 gives the modal label as `Novo saldo atual (USD)` and Scope 5 as `Saldo real (USD)`, in parentheses. The mock shows the code as a separate badge instead, which is the style Scope 2 and Scope 6 use. Pick one style. The badge would match the other forms, and tests that assert `USD` inside the label pass either way.
- Approach's "Consistent visual pattern" paragraph still says totals "only add the `inclui conversão` caption". It could point to rows T1–T3 so the T3 case without that phrase isn't misread.
