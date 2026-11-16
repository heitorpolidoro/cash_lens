// Scraper de histórico de compras do Mercado Livre usando Playwright.
// Coleta até a data de corte (SINCE=YYYY-MM-DD, senão 1º de janeiro de MIN_YEAR,
// padrão 2025) e mescla o lote com o mercado_livre_compras.json existente,
// preservando os pedidos anteriores ao corte (CL-101).
// Não lê o stdin: espera sozinho a lista de compras carregar, avisando quando
// é preciso logar, e sai com código 1 ao estourar LOGIN_TIMEOUT_MS (CL-103).
const fs = require("fs");
const path = require("path");
const { downloadInvoices } = require("./mercado_livre_invoices");
const { createInvoiceActions } = require("./mercado_livre_invoice_actions");

const {
  PLACEHOLDER_TITLE,
  lacksCents,
  normalizeListPrice,
  resolveDetailPrices,
  assertNonEmptyPurchases,
  extractListPurchases,
  MAX_CONSECUTIVE_NO_NEW,
  MAX_SCROLLS,
  scrollDelayMs,
  shouldStopScrolling,
  resolveCutoff,
  resolveListDates,
  reachedCutoff,
  stampGroupDate,
  mergeWithExisting,
  parseExistingPurchases,
  POLL_INTERVAL_MS,
  resolveLoginTimeoutMs,
  inspectPageReadiness,
  waitForPurchasesList
} = require("./mercado_livre_parser");

const PURCHASES_LIST_URL = "https://myaccount.mercadolivre.com.br/my_purchases/list";

// Classifies the current page as "ready", "login_required" or "loading". On an
// intermediate page where the parser is not attached, falls back to selectors.
async function evaluateReadiness(page) {
  const dom = await page.evaluate((placeholder) => {
    const parser = window.MercadoLivreParser;
    const hasPurchaseRow = parser
      ? parser.extractListPurchases(document, placeholder).length > 0
      : Boolean(
          document.querySelector(
            'a[href*="my-purchases/"], a[href*="my_purchases/"][href*="/status"], a[href*="/purchases/"][href*="/detail"]'
          )
        );
    const hasLoginForm = Boolean(
      document.querySelector('#user_id, input[name="user_id"], form[action*="login"]')
    );
    return { hasPurchaseRow, hasLoginForm };
  }, PLACEHOLDER_TITLE);

  return inspectPageReadiness({ url: page.url(), ...dom });
}

async function extractDetailPage(
  page,
  fallbackOrderId,
  fallbackDateStr,
  fallbackTitle,
  fallbackOrderIds = []
) {
  try {
    const expandBtn = await page.$("button.bf-ui-expandable__button");
    if (expandBtn) {
      const text = await expandBtn.innerText();
      const expanded = await expandBtn.getAttribute("aria-expanded");
      if (text.includes("Detalhes do pagamento") && expanded === "false") {
        await expandBtn.click();
        await page.waitForTimeout(1000);
      }
    }
  } catch (_e) {
    // Ignore expansion errors and continue extracting what is visible
  }

  return page.evaluate(
    (options) => window.MercadoLivreParser.extractDetailDom(document, options),
    {
      fallbackId: fallbackOrderId,
      fallbackDate: fallbackDateStr,
      fallbackItemTitle: fallbackTitle,
      placeholder: PLACEHOLDER_TITLE,
      fallbackIds: fallbackOrderIds
    }
  );
}

function localIsoDate(date) {
  const pad = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

// Reads the existing purchase file before the browser launches. Its dates are
// resolved against its modification date (UTC, like the importer's reference
// date), captured now, before this run's write changes it.
function readExistingPurchases(outputPath) {
  if (!fs.existsSync(outputPath)) {
    return { entries: [], referenceIso: null };
  }
  const entries = parseExistingPurchases(fs.readFileSync(outputPath, "utf-8"));
  const referenceIso = fs.statSync(outputPath).mtime.toISOString().slice(0, 10);
  return { entries, referenceIso };
}

async function main() {
  const cutoff = resolveCutoff(process.env);
  const loginTimeoutMs = resolveLoginTimeoutMs(process.env);
  const runIso = localIsoDate(new Date());
  console.log(`Data de corte: ${cutoff} (pedidos anteriores não serão coletados)`);

  const outputDir = path.resolve(__dirname, "../../statements");
  const sessionPath = path.join(outputDir, "mercado_livre_session.json");
  const outputPath = path.join(outputDir, "mercado_livre_compras.json");

  const existing = readExistingPurchases(outputPath);
  if (existing.entries.length > 0) {
    console.log(`Arquivo existente com ${existing.entries.length} pedido(s) lido para mesclagem.`);
  }

  // Loaded only after the cutoff and the existing file are validated
  const { chromium } = require("playwright");

  console.log("Iniciando navegador Chromium visível...");

  const browser = await chromium.launch({
    headless: false,
    channel: "chrome"
  });

  try {
    await scrape(browser, {
      cutoff,
      runIso,
      loginTimeoutMs,
      outputDir,
      sessionPath,
      outputPath,
      existing
    });
  } finally {
    await browser.close();
  }
}

async function scrape(
  browser,
  { cutoff, runIso, loginTimeoutMs, outputDir, sessionPath, outputPath, existing }
) {
  if (!fs.existsSync(outputDir)) {
    fs.mkdirSync(outputDir, { recursive: true });
  }

  const contextOptions = {
    viewport: { width: 1280, height: 800 }
  };

  if (fs.existsSync(sessionPath)) {
    console.log("Sessão anterior detectada. Restaurando cookies...");
    contextOptions.storageState = sessionPath;
  } else {
    console.log("Nenhuma sessão salva encontrada. Novo login será necessário.");
  }

  const context = await browser.newContext(contextOptions);
  const page = await context.newPage();

  const parserPath = path.join(__dirname, "mercado_livre_parser.js");
  await page.addInitScript({ path: parserPath });

  console.log("Navegando para o Mercado Livre...");
  await page.goto(PURCHASES_LIST_URL);

  const timeoutSeconds = Math.round(loginTimeoutMs / 1000);
  console.log(`Aguardando a lista de compras carregar (timeout: ${timeoutSeconds}s)...`);
  await waitForPurchasesList({
    evaluateState: () => evaluateReadiness(page),
    timeoutMs: loginTimeoutMs,
    pollIntervalMs: POLL_INTERVAL_MS,
    onLoginRequired: () =>
      console.warn(
        `Sessão expirada ou ausente — aguardando login no navegador (timeout: ${timeoutSeconds}s)...`
      )
  });
  console.log("Lista de compras carregada.");

  try {
    await context.storageState({ path: sessionPath });
    console.log("Sessão (cookies) atualizada e salva com sucesso.");
  } catch (_err) {
    console.log("Aviso: Não foi possível salvar os cookies da sessão.");
  }

  // The init script attaches the parser on every new document; attach it
  // explicitly when the list was reached without a fresh document load.
  if (!(await page.evaluate(() => Boolean(window.MercadoLivreParser)))) {
    await page.addScriptTag({ path: parserPath });
  }

  let listPurchases = [];
  const seenOrderIds = new Set();
  let consecutiveNoNewPurchases = 0;
  let scrollCount = 0;

  console.log("Iniciando coleta de compras com rolagem infinita...");

  while (!shouldStopScrolling(consecutiveNoNewPurchases, scrollCount, MAX_SCROLLS)) {
    scrollCount++;
    await page.waitForTimeout(scrollDelayMs());

    const pagePurchases = await page.evaluate(
      (placeholder) => window.MercadoLivreParser.extractListPurchases(document, placeholder),
      PLACEHOLDER_TITLE
    );

    let newlyFound = 0;
    for (const curr of pagePurchases) {
      if (!seenOrderIds.has(curr.orderId)) {
        seenOrderIds.add(curr.orderId);
        listPurchases.push(curr);
        newlyFound++;
      }
    }

    if (newlyFound > 0) {
      console.log(
        `[Rolagem ${scrollCount}] +${newlyFound} nova(s) compra(s) encontrada(s) (total: ${listPurchases.length})`
      );
      consecutiveNoNewPurchases = 0;
    } else {
      consecutiveNoNewPurchases++;
      console.log(
        `[Rolagem ${scrollCount}] Nenhuma nova compra carregada (${consecutiveNoNewPurchases}/${MAX_CONSECUTIVE_NO_NEW})...`
      );
    }

    if (reachedCutoff(listPurchases, runIso, cutoff)) {
      console.log(`Corte atingido: a lista já mostra pedidos anteriores a ${cutoff}.`);
      break;
    }

    if (consecutiveNoNewPurchases >= MAX_CONSECUTIVE_NO_NEW) {
      console.log(
        "Fim da lista de compras (nenhum novo item carregado após tentativas consecutivas)."
      );
      break;
    }

    // Scroll to the bottom of the page to trigger dynamic loading
    await page.evaluate(() => {
      window.scrollTo(0, document.body.scrollHeight);
    });
  }

  if (scrollCount >= MAX_SCROLLS) {
    console.log(`Limite máximo de ${MAX_SCROLLS} rolagens atingido.`);
  }

  // Fail loudly on empty results before attempting repricing or file output
  assertNonEmptyPurchases(listPurchases);

  // Resolve every list date over the whole newest-first list (years depend on
  // order), then drop entries before the cutoff so their detail pages are
  // never opened. An empty batch here is valid: no orders since the cutoff.
  const listDates = resolveListDates(
    listPurchases.map((entry) => entry.dateStr),
    runIso
  );
  const resolvedIsoById = new Map(
    listPurchases.map((entry, idx) => [entry.orderId, listDates[idx]])
  );
  const batchEntries = listPurchases.filter((entry, idx) => {
    const iso = listDates[idx];
    return iso === null || iso >= cutoff;
  });
  const excludedCount = listPurchases.length - batchEntries.length;
  if (excludedCount > 0) {
    console.log(`${excludedCount} compra(s) anterior(es) a ${cutoff} ignorada(s).`);
  }

  // Group the batch by pack/purchase identifier in the URL
  const packGroups = new Map();
  for (const entry of batchEntries) {
    const key = entry.packKey || entry.orderId;
    if (!packGroups.has(key)) {
      packGroups.set(key, []);
    }
    packGroups.get(key).push(entry);
  }

  const groupsNeedingDetail = [];
  for (const [key, entries] of packGroups.entries()) {
    if (entries.some((entry) => lacksCents(entry.priceStr) || entry.title === PLACEHOLDER_TITLE)) {
      groupsNeedingDetail.push({ key, entries });
    }
  }

  if (groupsNeedingDetail.length > 0) {
    console.log(
      `Reprecificando ${groupsNeedingDetail.length} compras/pacotes sem valor pela página de detalhe...`
    );
  }

  let repricedCount = 0;
  let listPriceCount = 0;
  let zeroCount = 0;
  let detailIdx = 0;
  const finalPurchases = [];

  for (const [key, entries] of packGroups.entries()) {
    const needsDetail = entries.some(
      (entry) => lacksCents(entry.priceStr) || entry.title === PLACEHOLDER_TITLE
    );
    const groupItems = [];

    if (needsDetail) {
      detailIdx++;
      const firstEntry = entries[0];
      const entryOrderIds = entries.map((e) => e.orderId).filter(Boolean);

      try {
        await page.goto(firstEntry.url, { waitUntil: "domcontentloaded", timeout: 30000 });
        await page.waitForTimeout(1500);

        const extracted = await extractDetailPage(
          page,
          firstEntry.orderId,
          firstEntry.dateStr,
          firstEntry.title,
          entryOrderIds
        );

        const { items: resolved, source } = resolveDetailPrices(extracted, entries);
        const prefix = `  [${detailIdx}/${groupsNeedingDetail.length}]`;
        const label =
          resolved.length === 1
            ? `${firstEntry.orderId} → R$ ${resolved[0].priceStr} · ${resolved[0].title}`
            : `Pacote ${key} (${resolved.length} itens) → ${resolved.map((p) => `R$ ${p.priceStr}`).join(" + ")}`;

        if (source === "detail") {
          repricedCount++;
          console.log(`${prefix} ${label}`);
        } else if (source === "list") {
          listPriceCount++;
          console.log(`${prefix} ${label} (sem valor no detalhe, mantido valor da lista)`);
        } else {
          zeroCount++;
          console.log(`${prefix} ${label}`);
        }

        for (const item of resolved) {
          groupItems.push({
            orderId: item.orderId,
            title: item.title,
            priceStr: item.priceStr,
            dateStr: item.dateStr,
            url: item.url || ""
          });
        }
      } catch (err) {
        zeroCount++;
        console.log(
          `  [${detailIdx}/${groupsNeedingDetail.length}] ${firstEntry.orderId} → erro ao abrir detalhe (${err.message}), mantendo originais`
        );
        for (const entry of entries) {
          groupItems.push({ ...entry, priceStr: normalizeListPrice(entry.priceStr) });
        }
      }
    } else {
      for (const entry of entries) {
        groupItems.push(entry);
      }
    }

    // Every written item takes the group's list-resolved date (CL-101)
    const groupHead = entries[0];
    finalPurchases.push(
      ...stampGroupDate(groupItems, groupHead, resolvedIsoById.get(groupHead.orderId))
    );
  }

  console.log(
    `✓ ${repricedCount} reprecificadas pelo detalhe, ${listPriceCount} com valor da lista (sem centavos), ${zeroCount} continuam em R$ 0,00 (sem valor na lista nem no detalhe)`
  );

  const { purchases, preserved } = mergeWithExisting(
    finalPurchases,
    existing.entries,
    existing.referenceIso,
    cutoff
  );
  fs.writeFileSync(outputPath, JSON.stringify(purchases, null, 2), "utf-8");
  console.log(`Dados gravados com sucesso em: ${outputPath}`);
  console.log(
    `${finalPurchases.length} pedido(s) desta execução + ${preserved} preservado(s) anteriores a ${cutoff} (total: ${purchases.length}).`
  );

  console.log("Iniciando download de notas fiscais...");
  const invoicesDir = path.join(outputDir, "mercado_livre_notas");

  await downloadInvoices(finalPurchases, {
    outputDir: invoicesDir,
    actions: createInvoiceActions(context)
  });
}

main().catch((err) => {
  console.error("Erro na execução do script:", err.message || err);
  process.exit(1);
});
