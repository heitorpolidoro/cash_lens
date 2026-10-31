// Scraper de histórico de compras do Mercado Livre usando Playwright (write-only)
const fs = require("fs");
const path = require("path");
const readline = require("readline");
const { chromium } = require("playwright");

const PLACEHOLDER_TITLE = "Produto Mercado Livre";

const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
const question = (query) => new Promise((resolve) => rl.question(query, resolve));

async function extractDetailPage(page, fallbackOrderId, fallbackDateStr, fallbackTitle) {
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
    ({ fallbackId, fallbackDate, fallbackItemTitle, placeholder }) => {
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
      placeholder: PLACEHOLDER_TITLE
    }
  );
}

async function main() {
  console.log("Iniciando navegador Chromium visível...");

  const browser = await chromium.launch({
    headless: false,
    channel: "chrome"
  });

  const outputDir = path.resolve(__dirname, "../../statements");
  if (!fs.existsSync(outputDir)) {
    fs.mkdirSync(outputDir, { recursive: true });
  }

  const sessionPath = path.join(outputDir, "mercado_livre_session.json");
  const outputPath = path.join(outputDir, "mercado_livre_compras.json");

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

  let listPurchases = [];
  let pageCount = 1;
  let hasNextPage = true;

  while (hasNextPage) {
    console.log(`Extraindo dados da página ${pageCount}...`);
    await page.waitForTimeout(2000);

    const pagePurchases = await page.evaluate((placeholder) => {
      const results = [];
      const links = Array.from(document.querySelectorAll("a"));

      for (const link of links) {
        const href = link.href || "";
        const isPurchaseLink =
          (href.includes("/my_purchases/") && href.includes("/status")) ||
          (href.includes("/purchases/") && href.includes("/detail"));

        if (isPurchaseLink) {
          const purchaseIdMatch =
            href.match(/\/my_purchases\/(\d+)\/status/) ||
            href.match(/\/purchases\/(?:pack\/)?(\d+)\/detail/);
          const purchaseId = purchaseIdMatch ? purchaseIdMatch[1] : "";

          const orderIdMatch = href.match(/[?&]orderId=(\d+)/);
          const orderId = orderIdMatch ? orderIdMatch[1] : "";

          const packIdMatch = href.match(/[?&]packId=(\d+)/);
          const packId = packIdMatch ? packIdMatch[1] : "";

          const finalId = orderId || packId || purchaseId;

          if (finalId) {
            const card =
              link.closest(".bf-ui-card") ||
              link.closest('[class*="card"]') ||
              link.closest("li") ||
              link;

            const titleEl = card.querySelector(
              '.bf-ui-row-with-ellipsis__title, [class*="title"], [class*="link"], h3, h4'
            );
            const title = titleEl ? titleEl.innerText.trim() : placeholder;

            let priceStr = "0,00";
            const priceMeta = card.querySelector('meta[itemprop="price"]');
            const priceSmallEl = card.querySelector('.bf-ui-price-small, [class*="price-small"]');
            const text = card.innerText || "";

            if (priceMeta && priceMeta.content) {
              priceStr = priceMeta.content.replace("null", ",");
            } else if (priceSmallEl) {
              const priceCentsEl = card.querySelector(
                '.bf-ui-price-small-cents, [class*="price-cents"], [class*="price-small-cents"]'
              );
              const cents = priceCentsEl ? priceCentsEl.innerText.trim() : "00";
              priceStr = `${priceSmallEl.innerText.trim()},${cents}`;
            } else {
              const matchComma = text.match(/R\$\s*([\d.]+,\d{2})/);
              if (matchComma) {
                priceStr = matchComma[1];
              } else {
                const matchNoComma = text.match(/R\$\s*(\d+)[\s\xa0]*(\d{2})/);
                if (matchNoComma) {
                  priceStr = `${matchNoComma[1]},${matchNoComma[2]}`;
                }
              }
            }

            let dateStr = "";
            const cardDateMatch = text.match(
              /\d{1,2}\s+de\s+[a-zçáéíóúâêô]+(?:\s+de\s+\d{4})?/i
            );
            if (cardDateMatch) {
              dateStr = cardDateMatch[0];
            } else {
              let parent = card.parentElement;
              while (
                parent &&
                parent !== document.body &&
                !parent.classList.contains("my-purchases-list") &&
                !dateStr
              ) {
                const parentText = parent.innerText || "";
                const match = parentText.match(
                  /\d{1,2}\s+de\s+[a-zçáéíóúâêô]+(?:\s+de\s+\d{4})?/i
                );
                if (match) {
                  dateStr = match[0];
                }
                parent = parent.parentElement;
              }
            }

            results.push({
              orderId: finalId,
              title: title || placeholder,
              priceStr,
              dateStr: dateStr || "Data não encontrada",
              url: href
            });
          }
        }
      }
      return results;
    }, PLACEHOLDER_TITLE);

    for (const curr of pagePurchases) {
      if (!listPurchases.some((item) => item.orderId === curr.orderId)) {
        listPurchases.push(curr);
      }
    }

    const nextButton = await page.$(
      'li.andes-pagination__button--next a, li.andes-ui-pagination__button--next a, a[title="Seguinte"], a[title="Próxima"], a[title="Página seguinte"]'
    );
    if (nextButton) {
      try {
        const isVisible = await nextButton.isVisible();
        const isEnabled = await nextButton.isEnabled();
        if (isVisible && isEnabled) {
          await nextButton.click({ timeout: 5000 });
          pageCount++;
        } else {
          console.log("Botão de próxima página não está ativo. Fim do histórico.");
          hasNextPage = false;
        }
      } catch (_clickErr) {
        console.log(
          "Aviso: Botão de próxima página encontrado mas não pôde ser clicado. Fim do histórico."
        );
        hasNextPage = false;
      }
    } else {
      console.log("Fim do histórico (botão 'Seguinte' não encontrado).");
      hasNextPage = false;
    }
  }

  const needsDetail = listPurchases.filter(
    (entry) => entry.priceStr === "0,00" || entry.title === PLACEHOLDER_TITLE
  );

  if (needsDetail.length > 0) {
    console.log(
      `Reprecificando ${needsDetail.length} compras sem valor pela página de detalhe...`
    );
  }

  let repricedCount = 0;
  let zeroCount = 0;
  let detailIdx = 0;
  const finalPurchases = [];

  for (const entry of listPurchases) {
    if (entry.priceStr === "0,00" || entry.title === PLACEHOLDER_TITLE) {
      detailIdx++;
      try {
        await page.goto(entry.url, { waitUntil: "domcontentloaded", timeout: 30000 });
        await page.waitForTimeout(1500);

        const extracted = await extractDetailPage(
          page,
          entry.orderId,
          entry.dateStr,
          entry.title
        );

        const hasValidPrice = extracted.some((item) => item.priceStr !== "0,00");
        if (hasValidPrice) {
          repricedCount++;
          if (extracted.length === 1) {
            console.log(
              `  [${detailIdx}/${needsDetail.length}] ${entry.orderId} → R$ ${extracted[0].priceStr} · ${extracted[0].title}`
            );
          } else {
            const parts = extracted.map((p) => `R$ ${p.priceStr}`).join(" + ");
            console.log(
              `  [${detailIdx}/${needsDetail.length}] ${entry.orderId} → ${extracted.length} pagamentos: ${parts} (…-p${extracted.length})`
            );
          }
        } else {
          zeroCount++;
          console.log(
            `  [${detailIdx}/${needsDetail.length}] ${entry.orderId} → R$ 0,00 · ${extracted[0].title}`
          );
        }

        for (const item of extracted) {
          finalPurchases.push({
            orderId: item.orderId,
            title: item.title,
            priceStr: item.priceStr,
            dateStr: item.dateStr,
            url: entry.url
          });
        }
      } catch (err) {
        zeroCount++;
        console.log(
          `  [${detailIdx}/${needsDetail.length}] ${entry.orderId} → erro ao abrir detalhe (${err.message}), mantendo R$ 0,00`
        );
        finalPurchases.push(entry);
      }
    } else {
      finalPurchases.push(entry);
    }
  }

  console.log(
    `✓ ${repricedCount} reprecificadas, ${zeroCount} continuam em R$ 0,00 (sem valor na página de detalhe)`
  );

  fs.writeFileSync(outputPath, JSON.stringify(finalPurchases, null, 2), "utf-8");
  console.log(`Dados gravados com sucesso em: ${outputPath}`);

  rl.close();
  await browser.close();
}

main().catch((err) => {
  console.error("Erro na execução do script:", err);
  rl.close();
  process.exit(1);
});
