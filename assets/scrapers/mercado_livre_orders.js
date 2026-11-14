// Scraper de histórico de compras do Mercado Livre usando Playwright.
// Coleta até a data de corte (SINCE=YYYY-MM-DD, senão 1º de janeiro de MIN_YEAR,
// padrão 2025) e mescla o lote com o mercado_livre_compras.json existente,
// preservando os pedidos anteriores ao corte (CL-101).
const fs = require("fs");
const path = require("path");
const readline = require("readline");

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
  parseExistingPurchases
} = require("./mercado_livre_parser");

const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
const question = (query) => new Promise((resolve) => rl.question(query, resolve));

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
    ({ fallbackId, fallbackDate, fallbackItemTitle, placeholder, fallbackIds }) => {
      const subtitleEl = document.querySelector(".bf-ui-ticket__subtitle");
      const subtitleText = subtitleEl ? subtitleEl.innerText : "";

      let dateStr = fallbackDate || "Data não encontrada";
      if (subtitleText.includes("|")) {
        const parts = subtitleText.split("|");
        if (parts[0] && parts[0].trim()) {
          dateStr = parts[0].trim();
        }
      }

      const titleEls = Array.from(document.querySelectorAll(".bf-ui-row-with-ellipsis__title"));
      const isMultiItem = titleEls.length > 1 || (fallbackIds && fallbackIds.length > 1);

      // On multi-item pack pages, extract each item's individual title and price
      // instead of duplicating checkout payment rows across items.
      if (isMultiItem && titleEls.length > 0) {
        const items = [];
        for (let idx = 0; idx < titleEls.length; idx++) {
          const titleEl = titleEls[idx];
          const itemTitle = titleEl.innerText.trim() || placeholder;
          const container =
            titleEl.closest(
              ".bf-ui-card, .bf-ui-item-row, .bf-ui-row-with-ellipsis, .bf-ui-row, [class*='item'], [class*='product'], li, tr"
            ) || titleEl.parentElement;

          let itemPrice = "0,00";
          if (container) {
            const priceMeta = container.querySelector('meta[itemprop="price"]');
            if (
              priceMeta &&
              priceMeta.content &&
              priceMeta.content !== "null" &&
              priceMeta.content !== "0,00"
            ) {
              itemPrice = priceMeta.content.replace("null", ",");
            } else {
              const richPriceEl = container.querySelector(".bf-ui-rich-price");
              if (richPriceEl) {
                const match = richPriceEl.innerText.match(/R\$\s*([\d.]+,\d{2})/);
                if (match) itemPrice = match[1];
              }

              if (itemPrice === "0,00") {
                const priceSmallEl = container.querySelector(
                  '.bf-ui-price-small, [class*="price-small"]'
                );
                if (priceSmallEl) {
                  const centsEl = container.querySelector(
                    '.bf-ui-price-small-cents, [class*="price-cents"]'
                  );
                  const cents = centsEl ? centsEl.innerText.trim() : "00";
                  itemPrice = `${priceSmallEl.innerText.trim()},${cents}`;
                }
              }

              if (itemPrice === "0,00") {
                const match = (container.innerText || "").match(/R\$\s*([\d.]+,\d{2})/);
                if (match) itemPrice = match[1];
              }
            }
          }

          let itemOrderId = "";
          if (container) {
            const link = container.querySelector('a[href*="orderId="], a[href*="order_id="]');
            if (link) {
              const m = link.href.match(/order[I_]d=(\d+)/);
              if (m) itemOrderId = m[1];
            }
          }

          if (!itemOrderId) {
            if (fallbackIds && fallbackIds[idx]) {
              itemOrderId = fallbackIds[idx];
            } else if (idx === 0) {
              itemOrderId = fallbackId;
            } else {
              itemOrderId = `${fallbackId}-${idx + 1}`;
            }
          }

          items.push({
            orderId: itemOrderId,
            dateStr,
            priceStr: itemPrice,
            title: itemTitle
          });
        }

        return items;
      }

      const titles = titleEls.map((el) => el.innerText.trim()).filter((t) => t !== "");
      const title =
        titles.join(" + ") ||
        (fallbackItemTitle && fallbackItemTitle !== placeholder ? fallbackItemTitle : placeholder);

      const assignOrderIds = (prices) => {
        if (prices.length === 0) {
          return [{ orderId: fallbackId, dateStr, priceStr: "0,00", title }];
        }
        return prices.map((priceStr, idx) => ({
          orderId: idx === 0 ? fallbackId : `${fallbackId}-p${idx + 1}`,
          dateStr,
          priceStr,
          title
        }));
      };

      // 1. Check split/multiple payments in detail rows
      const detailRows = Array.from(document.querySelectorAll(".bf-ui-detail-row"));
      const splitPrices = [];

      for (const row of detailRows) {
        const priceMeta = row.querySelector('meta[itemprop="price"]');
        const secondaryTitles = Array.from(
          row.querySelectorAll(
            '[data-testid^="detail-row-secondary-title-"], .bf-ui-detail-row__secondary-title'
          )
        );
        const secondaryText = secondaryTitles.map((el) => el.innerText).join(" | ");

        if (priceMeta && (secondaryText.includes("#") || secondaryText.includes("Pagamento"))) {
          const priceStr = priceMeta.content.replace("null", ",");
          if (priceStr && priceStr !== "0,00") {
            splitPrices.push(priceStr);
          }
        }
      }

      if (splitPrices.length > 0) {
        return assignOrderIds(splitPrices);
      }

      // 2. Fallback to payments_row_ elements
      const paymentRows = Array.from(document.querySelectorAll('[id^="payments_row_"]'));
      if (paymentRows.length > 0) {
        const ticketPrices = [];
        for (const row of paymentRows) {
          let priceStr = "0,00";
          const priceMeta = row.querySelector('meta[itemprop="price"]');
          if (priceMeta && priceMeta.content) {
            priceStr = priceMeta.content.replace("null", ",");
          } else {
            const priceEl = row.querySelector(".bf-ui-rich-price");
            if (priceEl) {
              const match = priceEl.innerText.match(/R\$\s*([\d.]+,\d{2})/);
              if (match) priceStr = match[1];
            }
          }

          if (priceStr !== "0,00") {
            ticketPrices.push(priceStr);
          }
        }

        if (ticketPrices.length > 0) {
          return assignOrderIds(ticketPrices);
        }
      }

      // 3. Fallback to total_row_ or any visible R$ price in ticket
      const totalRow = document.querySelector('[id^="total_row_"]');
      let priceStr = "0,00";
      if (totalRow) {
        const priceMeta = totalRow.querySelector('meta[itemprop="price"]');
        if (priceMeta && priceMeta.content) {
          priceStr = priceMeta.content.replace("null", ",");
        } else {
          const priceEl = totalRow.querySelector(".bf-ui-rich-price");
          if (priceEl) {
            const match = priceEl.innerText.match(/R\$\s*([\d.]+,\d{2})/);
            if (match) priceStr = match[1];
          }
        }
      }

      return [{ orderId: fallbackId, dateStr, priceStr, title }];
    },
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

  console.log("Navegando para o Mercado Livre...");
  await page.goto("https://myaccount.mercadolivre.com.br/purchases/list");

  await question("Pressione [ENTER] quando estiver logado na lista de compras...");

  try {
    await context.storageState({ path: sessionPath });
    console.log("Sessão (cookies) atualizada e salva com sucesso.");
  } catch (_err) {
    console.log("Aviso: Não foi possível salvar os cookies da sessão.");
  }

  const parserPath = path.join(__dirname, "mercado_livre_parser.js");
  await page.addInitScript({ path: parserPath });
  await page.addScriptTag({ path: parserPath });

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
            url: firstEntry.url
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

  rl.close();
  await browser.close();
}

main().catch((err) => {
  console.error("Erro na execução do script:", err);
  rl.close();
  process.exit(1);
});
