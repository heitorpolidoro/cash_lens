// Parser puro de links e DOM da lista de compras do Mercado Livre
const PLACEHOLDER_TITLE = "Produto Mercado Livre";

function parsePurchaseUrl(href) {
  if (!href || typeof href !== "string") return null;
  if (href.includes("produto.mercadolivre.com.br")) return null;

  const purchaseMatch =
    href.match(/(?:post-purchase\/)?my[-_]purchases\/(\d+)\/status/) ||
    href.match(/\/purchases\/(?:pack\/)?(\d+)\/detail/);

  if (!purchaseMatch) return null;

  const purchaseId = purchaseMatch[1];
  const orderIdMatch = href.match(/[?&]orderId=(\d+)/);
  const packIdMatch = href.match(/[?&]packId=(\d+)/);

  const orderId =
    (orderIdMatch && orderIdMatch[1]) ||
    (packIdMatch && packIdMatch[1]) ||
    purchaseId;

  const packId = (packIdMatch && packIdMatch[1]) || "";
  const packKey = purchaseId || packId || orderId;

  return {
    purchaseId,
    orderId,
    packId,
    packKey,
    url: href
  };
}

function lacksCents(priceStr) {
  if (!priceStr || priceStr === "0,00") return true;
  return !/,\d{2}$/.test(priceStr);
}

// The purchases list omits ",00" on whole-real prices ("R$ 21"), so an integer
// list price is completed with zero cents; anything unparseable becomes "0,00".
function normalizeListPrice(priceStr) {
  if (!priceStr || typeof priceStr !== "string") return "0,00";
  if (/^[\d.]+,\d{2}$/.test(priceStr)) return priceStr;
  if (/^\d{1,3}(?:\.\d{3})*$|^\d+$/.test(priceStr)) return `${priceStr},00`;
  return "0,00";
}

function urlBelongsToOrder(url, baseOrderId) {
  if (!url || typeof url !== "string" || !url.trim()) return false;
  const m = url.match(/[?&]order[I_]d=(\d+)/);
  if (m && m[1] !== baseOrderId) return false;
  return true;
}

function resolveItemUrl(itemOrderId, detailUrl, entries, usedUrlsByOrder) {
  const baseOrderId = String(itemOrderId || "")
    .trim()
    .replace(/-p\d+$/, "");
  if (!baseOrderId) return "";

  let candidate = "";
  if (urlBelongsToOrder(detailUrl, baseOrderId)) {
    candidate = detailUrl.trim();
  } else {
    const matchingEntry = (entries || []).find(
      (entry) =>
        entry &&
        entry.orderId === baseOrderId &&
        urlBelongsToOrder(entry.url, baseOrderId)
    );
    if (matchingEntry) {
      candidate = matchingEntry.url.trim();
    }
  }

  if (!candidate) return "";
  if (usedUrlsByOrder) {
    const owner = usedUrlsByOrder.get(candidate);
    if (owner && owner !== baseOrderId) return "";
    usedUrlsByOrder.set(candidate, baseOrderId);
  }
  return candidate;
}

// Decide which prices to keep for a pack whose list price lacked cents:
// the detail page's when it has any, otherwise the list's own (normalized).
function resolveDetailPrices(extracted, entries, placeholder = PLACEHOLDER_TITLE) {
  const detailItems = extracted || [];
  const usedUrlsByOrder = new Map();

  if (detailItems.some((item) => item.priceStr && item.priceStr !== "0,00")) {
    const items = detailItems.map((item) => ({
      ...item,
      url: resolveItemUrl(item.orderId, item.url, entries, usedUrlsByOrder)
    }));
    return { items, source: "detail" };
  }

  const items = (entries || []).map((entry, idx) => {
    const detail = detailItems.find((item) => item.orderId === entry.orderId) || detailItems[idx];
    const detailTitle = detail && detail.title !== placeholder ? detail.title : "";
    const detailUrl = detail && detail.orderId === entry.orderId ? detail.url : "";
    return {
      orderId: entry.orderId,
      title: entry.title && entry.title !== placeholder ? entry.title : detailTitle || placeholder,
      priceStr: normalizeListPrice(entry.priceStr),
      dateStr: (detail && detail.dateStr) || entry.dateStr,
      url: resolveItemUrl(entry.orderId, detailUrl, entries, usedUrlsByOrder)
    };
  });

  const source = items.some((item) => item.priceStr !== "0,00") ? "list" : "none";
  return { items, source };
}

// Infinite-scroll pacing: a randomized wait between scrolls and a generous
// streak of empty attempts, so a slow or throttled page does not end early.
const SCROLL_DELAY_MIN_MS = 2000;
const SCROLL_DELAY_MAX_MS = 4000;
const MAX_CONSECUTIVE_NO_NEW = 5;
const MAX_SCROLLS = 200;

function scrollDelayMs(random = Math.random) {
  const span = SCROLL_DELAY_MAX_MS - SCROLL_DELAY_MIN_MS;
  return SCROLL_DELAY_MIN_MS + Math.floor(random() * (span + 1));
}

function shouldStopScrolling(consecutiveNoNew, scrollCount, maxScrolls = MAX_SCROLLS) {
  return consecutiveNoNew >= MAX_CONSECUTIVE_NO_NEW || scrollCount >= maxScrolls;
}

function assertNonEmptyPurchases(purchases) {
  if (!purchases || !Array.isArray(purchases) || purchases.length === 0) {
    throw new Error(
      "Nenhuma compra foi encontrada na lista de compras. Verifique se a sessão está autenticada e se os seletores da página estão corretos."
    );
  }
}

// Cutoff date (CL-101): SINCE=YYYY-MM-DD wins, else 1 January of MIN_YEAR
// (default 2025). Dates are handled as ISO "YYYY-MM-DD" strings, which compare
// correctly as plain strings.
const DEFAULT_MIN_YEAR = "2025";

function isRealIsoDate(value) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  if (!match) return false;
  const [year, month, day] = match.slice(1).map(Number);
  const date = new Date(Date.UTC(year, month - 1, day));
  return (
    date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day
  );
}

function resolveCutoff(env = {}) {
  const since = env.SINCE;
  if (since !== undefined && since !== "") {
    if (!isRealIsoDate(since)) {
      throw new Error(`SINCE inválido: "${since}" (use uma data real no formato YYYY-MM-DD)`);
    }
    return since;
  }

  const minYear = env.MIN_YEAR === undefined || env.MIN_YEAR === "" ? DEFAULT_MIN_YEAR : env.MIN_YEAR;
  if (!/^\d{4}$/.test(minYear)) {
    throw new Error(`MIN_YEAR inválido: "${minYear}" (use um ano com quatro dígitos)`);
  }
  return `${minYear}-01-01`;
}

const PT_DATE_REGEX = /^(\d{1,2})\s+de\s+([a-zçáéíóúâêô]+)\.?(?:\s+de\s+(\d{4}))?$/i;
const MONTH_PREFIXES = ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"];

// Same grammar as the importer (CashLens.MercadoLivre.OrderFile): "31 de out.",
// "10 de maio de 2026". Returns {day, month, year|null} or null.
function parsePtDate(dateStr) {
  if (!dateStr || typeof dateStr !== "string") return null;
  const match = PT_DATE_REGEX.exec(dateStr.trim());
  if (!match) return null;
  const name = match[2].toLowerCase();
  const monthIdx = MONTH_PREFIXES.findIndex((prefix) => name.startsWith(prefix));
  if (monthIdx < 0) return null;
  return {
    day: Number(match[1]),
    month: monthIdx + 1,
    year: match[3] ? Number(match[3]) : null
  };
}

const pad2 = (n) => String(n).padStart(2, "0");
const toIso = (year, month, day) => `${year}-${pad2(month)}-${pad2(day)}`;

// Deduces the year of each date of a newest-first list, walking from the
// reference (run) date: an explicit year sets the running year; a year-less
// date later in the calendar than the previous resolved date belongs to the
// previous year. Unparseable dates resolve to null and change nothing.
function resolveListDates(dateStrs, referenceIso) {
  const [refYear, refMonth, refDay] = referenceIso.split("-").map(Number);
  let prev = { year: refYear, month: refMonth, day: refDay };

  return dateStrs.map((dateStr) => {
    const parsed = parsePtDate(dateStr);
    if (!parsed) return null;

    let year = parsed.year;
    if (year === null) {
      const later =
        parsed.month > prev.month || (parsed.month === prev.month && parsed.day > prev.day);
      year = later ? prev.year - 1 : prev.year;
    }

    if (!isRealIsoDate(toIso(year, parsed.month, parsed.day))) return null;
    prev = { year, month: parsed.month, day: parsed.day };
    return toIso(year, parsed.month, parsed.day);
  });
}

const isBeforeCutoff = (iso, cutoff) => iso !== null && iso < cutoff;

function excludeBeforeCutoff(entries, referenceIso, cutoff) {
  const dates = resolveListDates(
    entries.map((entry) => entry.dateStr),
    referenceIso
  );
  return entries.filter((_entry, idx) => !isBeforeCutoff(dates[idx], cutoff));
}

function reachedCutoff(entries, referenceIso, cutoff) {
  return resolveListDates(
    entries.map((entry) => entry.dateStr),
    referenceIso
  ).some((iso) => isBeforeCutoff(iso, cutoff));
}

// "31 de out." resolved to 2025-10-31 → "31 de out. de 2025". A date that
// already names its year, or one left unresolved, is returned unchanged.
function formatDateWithYear(dateStr, iso) {
  if (!iso) return dateStr;
  const parsed = parsePtDate(dateStr);
  if (!parsed || parsed.year !== null) return dateStr;
  return `${dateStr.trim()} de ${iso.slice(0, 4)}`;
}

// Every item written from a pack group takes the group's first list entry's
// resolved date; when that entry is unresolved the items keep their own date.
function stampGroupDate(items, firstEntry, firstEntryIso) {
  if (!firstEntryIso) return items.map((item) => ({ ...item }));
  const dateStr = formatDateWithYear(firstEntry.dateStr, firstEntryIso);
  return items.map((item) => ({ ...item, dateStr }));
}

const baseOrderId = (orderId) => String(orderId || "").replace(/-p\d+$/, "");

// The batch is authoritative from the cutoff on; existing entries absent from
// the batch survive only when dated before the cutoff (year made explicit,
// resolved against the file's reference date) or when their date is unreadable.
function mergeWithExisting(batch, existing, existingReferenceIso, cutoff) {
  const batchIds = new Set(batch.map((entry) => baseOrderId(entry.orderId)));
  const dates = existingReferenceIso
    ? resolveListDates(
        existing.map((entry) => entry.dateStr),
        existingReferenceIso
      )
    : existing.map(() => null);

  const kept = [];
  existing.forEach((entry, idx) => {
    if (batchIds.has(baseOrderId(entry.orderId))) return;
    const iso = dates[idx];
    if (iso === null) {
      kept.push(entry);
    } else if (iso < cutoff) {
      kept.push({ ...entry, dateStr: formatDateWithYear(entry.dateStr, iso) });
    }
  });

  return { purchases: [...batch, ...kept], preserved: kept.length };
}

function parseExistingPurchases(content) {
  let parsed;
  try {
    parsed = JSON.parse(content);
  } catch (err) {
    throw new Error(`mercado_livre_compras.json existente não é JSON válido (${err.message})`);
  }
  if (!Array.isArray(parsed)) {
    throw new Error("mercado_livre_compras.json existente não é uma lista (array) JSON");
  }
  return parsed;
}

// Automatic wait for the purchases list (CL-103): instead of an ENTER prompt,
// the scraper polls the page until a purchase row renders, warning once when
// a login is needed, and gives up after LOGIN_TIMEOUT_MS (default 5 minutes).
const DEFAULT_LOGIN_TIMEOUT_MS = 300_000;
const POLL_INTERVAL_MS = 1_000;
const LOGIN_TIMEOUT_MESSAGE =
  "Tempo limite esgotado aguardando a lista de compras do Mercado Livre carregar (login ou carregamento não concluído).";

function resolveLoginTimeoutMs(env = {}) {
  const raw = env.LOGIN_TIMEOUT_MS;
  if (raw === undefined || raw === "") return DEFAULT_LOGIN_TIMEOUT_MS;
  if (!/^\d+$/.test(raw) || Number(raw) <= 0) {
    throw new Error(
      `LOGIN_TIMEOUT_MS inválido: "${raw}" (use um número inteiro positivo de milissegundos)`
    );
  }
  return Number(raw);
}

const LOGIN_HOSTS = ["www.mercadolivre.com", "auth.mercadolivre.com.br"];
const LOGIN_PATH_MARKERS = ["/jms/", "/login", "/authentication", "/gz/account-verification"];

function isLoginUrl(url) {
  if (!url || typeof url !== "string") return false;
  let parsed;
  try {
    parsed = new URL(url);
  } catch (_err) {
    return false;
  }
  if (LOGIN_HOSTS.includes(parsed.hostname)) return true;
  return LOGIN_PATH_MARKERS.some((marker) => parsed.pathname.includes(marker));
}

function inspectPageReadiness({ url, hasPurchaseRow, hasLoginForm } = {}) {
  if (hasPurchaseRow) return "ready";
  if (isLoginUrl(url) || hasLoginForm) return "login_required";
  return "loading";
}

// Errors thrown while the page navigates between login steps; the poll tick
// counts as "loading" instead of aborting the wait.
function isTransientNavigationError(err) {
  const message = (err && err.message) || "";
  return /Execution context was destroyed|Navigation/i.test(message);
}

const defaultSleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function waitForPurchasesList({
  evaluateState,
  sleep = defaultSleep,
  now = Date.now,
  timeoutMs = DEFAULT_LOGIN_TIMEOUT_MS,
  pollIntervalMs = POLL_INTERVAL_MS,
  onLoginRequired = () => {}
} = {}) {
  const deadline = now() + timeoutMs;
  let notified = false;

  for (;;) {
    let state;
    try {
      state = await evaluateState();
    } catch (err) {
      if (!isTransientNavigationError(err)) throw err;
      state = "loading";
    }

    if (state === "ready") return;
    if (state === "login_required" && !notified) {
      notified = true;
      onLoginRequired();
    }

    if (now() >= deadline) throw new Error(LOGIN_TIMEOUT_MESSAGE);
    await sleep(pollIntervalMs);
  }
}

function extractRowData(row, placeholder = PLACEHOLDER_TITLE) {
  if (!row) return null;

  let links = Array.from(row.querySelectorAll("a"));
  if (row.tagName === "A") {
    links.unshift(row);
  }

  // Filter for valid purchase links and ignore non-purchase links
  const purchaseLinksWithMeta = links
    .map((link) => {
      const href = link.href || link.getAttribute("href") || "";
      const parsed = parsePurchaseUrl(href);
      return parsed ? { link, parsed } : null;
    })
    .filter(Boolean);

  if (purchaseLinksWithMeta.length === 0) return null;

  // Pick the best purchase link: prefer the link containing <p> tags (the title block),
  // or fall back to the first purchase link found in the row.
  let primary = purchaseLinksWithMeta.find(({ link }) => link.querySelectorAll("p").length > 0);
  if (!primary) {
    primary = purchaseLinksWithMeta[0];
  }

  const { link: primaryLink, parsed: parsedUrl } = primary;
  const pTags = primaryLink.querySelectorAll("p");

  let title = "";
  let dateAndPriceText = "";

  if (pTags.length >= 1) {
    title = (pTags[0].innerText || "").trim();
  }
  if (pTags.length >= 2) {
    dateAndPriceText = (pTags[1].innerText || "").trim();
  }

  if (!title) {
    const titleEl = row.querySelector(
      '.bf-ui-row-with-ellipsis__title, [class*="title"], [class*="link"], h3, h4'
    );
    if (titleEl) {
      title = (titleEl.innerText || "").trim();
    }
  }

  if (!title) {
    title = placeholder;
  }

  // Extract date string
  const textCandidate = dateAndPriceText || row.innerText || "";
  const dateMatch = textCandidate.match(
    /\d{1,2}\s+de\s+[a-zçáéíóúâêô]+\.?(?:\s+de\s+\d{4})?/i
  );
  const dateStr = dateMatch ? dateMatch[0] : "Data não encontrada";

  // Extract price string
  let priceStr = "0,00";

  // Check dateAndPriceText first if present
  // The second <p> is a single line ("Comprado em 31 de out. | R$ 210"): a
  // price without a comma is a whole-real amount, never split cents.
  if (dateAndPriceText) {
    const matchComma = dateAndPriceText.match(/R\$\s*([\d.]+,\d{2})/i);
    if (matchComma) {
      priceStr = matchComma[1];
    } else {
      const matchInteger = dateAndPriceText.match(/R\$\s*(\d[\d.]*)/i);
      if (matchInteger) {
        priceStr = matchInteger[1];
      }
    }
  }

  // Fallback to meta, small-price or row innerText if price was not resolved
  if (priceStr === "0,00") {
    const priceMeta = row.querySelector('meta[itemprop="price"]');
    const priceSmallEl = row.querySelector('.bf-ui-price-small, [class*="price-small"]');

    if (priceMeta && priceMeta.content && priceMeta.content !== "null") {
      priceStr = priceMeta.content.replace("null", ",");
    } else if (priceSmallEl) {
      const priceCentsEl = row.querySelector(
        '.bf-ui-price-small-cents, [class*="price-cents"], [class*="price-small-cents"]'
      );
      const cents = priceCentsEl ? priceCentsEl.innerText.trim() : "00";
      priceStr = `${priceSmallEl.innerText.trim()},${cents}`;
    } else {
      const rowText = row.innerText || "";
      const matchComma = rowText.match(/R\$\s*([\d.]+,\d{2})/i);
      if (matchComma) {
        priceStr = matchComma[1];
      } else {
        // Cents rendered in their own element show up as a separate token
        // ("R$ 21 90"). Require the separator and a standalone two-digit token
        // not starting a date ("R$ 210\n31 de out.") so a whole-real price is
        // never split; otherwise keep the integer and let the detail page
        // resolve the cents.
        const matchSplitCents = rowText.match(
          /R\$\s*(\d[\d.]*)[\s\xa0]+(\d{2})(?!\d)(?![\s\xa0]+de\b)/i
        );
        const matchInteger = rowText.match(/R\$\s*(\d[\d.]*)/i);
        if (matchSplitCents) {
          priceStr = `${matchSplitCents[1]},${matchSplitCents[2]}`;
        } else if (matchInteger) {
          priceStr = matchInteger[1];
        }
      }
    }
  }

  return {
    orderId: parsedUrl.orderId,
    packKey: parsedUrl.packKey,
    title,
    priceStr,
    dateStr,
    url: parsedUrl.url
  };
}

function extractListPurchases(root = (typeof document !== "undefined" ? document : null), placeholder = PLACEHOLDER_TITLE) {
  if (!root) return [];
  const results = [];

  let rows = Array.from(root.querySelectorAll("li.andes-list__item"));
  if (rows.length === 0) {
    rows = Array.from(root.querySelectorAll(".bf-ui-card, [class*='card']"));
  }

  if (rows.length > 0) {
    for (const row of rows) {
      const data = extractRowData(row, placeholder);
      if (data) {
        results.push(data);
      }
    }
  } else {
    // Legacy fallback: scan all anchor tags
    const links = Array.from(root.querySelectorAll("a"));
    for (const link of links) {
      const parsed = parsePurchaseUrl(link.href || link.getAttribute("href"));
      if (parsed) {
        const card =
          link.closest(".bf-ui-card") ||
          link.closest('[class*="card"]') ||
          link.closest("li") ||
          link;
        const data = extractRowData(card, placeholder);
        if (data && !results.some((r) => r.orderId === data.orderId)) {
          results.push(data);
        }
      }
    }
  }

  return results;
}

function extractDetailDom(
  root = typeof document !== "undefined" ? document : null,
  {
    fallbackId = "",
    fallbackDate = "",
    fallbackItemTitle = "",
    placeholder = PLACEHOLDER_TITLE,
    fallbackIds = []
  } = {}
) {
  if (!root) return [];

  const subtitleEl = root.querySelector(".bf-ui-ticket__subtitle");
  const subtitleText = subtitleEl ? subtitleEl.innerText : "";

  let dateStr = fallbackDate || "Data não encontrada";
  if (subtitleText.includes("|")) {
    const parts = subtitleText.split("|");
    if (parts[0] && parts[0].trim()) {
      dateStr = parts[0].trim();
    }
  }

  const titleEls = Array.from(root.querySelectorAll(".bf-ui-row-with-ellipsis__title"));
  const isMultiItem = titleEls.length > 1 || (fallbackIds && fallbackIds.length > 1);

  // On multi-item pack pages, extract each item's individual title, price and URL
  // instead of duplicating checkout payment rows or the first item's URL across items.
  if (isMultiItem && titleEls.length > 0) {
    const items = [];
    for (let idx = 0; idx < titleEls.length; idx++) {
      const titleEl = titleEls[idx];
      const itemTitle = (titleEl.innerText || "").trim() || placeholder;
      const container =
        (titleEl.closest &&
          titleEl.closest(
            ".bf-ui-card, .bf-ui-item-row, .bf-ui-row-with-ellipsis, .bf-ui-row, [class*='item'], [class*='product'], li, tr"
          )) ||
        titleEl.parentElement;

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
            const match = (richPriceEl.innerText || "").match(/R\$\s*([\d.]+,\d{2})/);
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
      let itemUrl = "";
      if (container) {
        const links = Array.from(container.querySelectorAll("a"));
        const ancestorLink = titleEl.closest && titleEl.closest("a");
        if (ancestorLink) links.unshift(ancestorLink);

        for (const link of links) {
          const href = link.href || (link.getAttribute && link.getAttribute("href")) || "";
          const m = href.match(/order[I_]d=(\d+)/);
          if (m) {
            itemOrderId = m[1];
            itemUrl = href;
            break;
          }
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
        title: itemTitle,
        url: itemUrl
      });
    }

    return items;
  }

  const titles = titleEls.map((el) => (el.innerText || "").trim()).filter((t) => t !== "");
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
  const detailRows = Array.from(root.querySelectorAll(".bf-ui-detail-row"));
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
  const paymentRows = Array.from(root.querySelectorAll('[id^="payments_row_"]'));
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
          const match = (priceEl.innerText || "").match(/R\$\s*([\d.]+,\d{2})/);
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
  const totalRow = root.querySelector('[id^="total_row_"]');
  let priceStr = "0,00";
  if (totalRow) {
    const priceMeta = totalRow.querySelector('meta[itemprop="price"]');
    if (priceMeta && priceMeta.content) {
      priceStr = priceMeta.content.replace("null", ",");
    } else {
      const priceEl = totalRow.querySelector(".bf-ui-rich-price");
      if (priceEl) {
        const match = (priceEl.innerText || "").match(/R\$\s*([\d.]+,\d{2})/);
        if (match) priceStr = match[1];
      }
    }
  }

  return [{ orderId: fallbackId, dateStr, priceStr, title }];
}

const parser = {
  PLACEHOLDER_TITLE,
  parsePurchaseUrl,
  lacksCents,
  normalizeListPrice,
  resolveDetailPrices,
  assertNonEmptyPurchases,
  extractRowData,
  extractListPurchases,
  extractDetailDom,
  SCROLL_DELAY_MIN_MS,
  SCROLL_DELAY_MAX_MS,
  MAX_CONSECUTIVE_NO_NEW,
  MAX_SCROLLS,
  scrollDelayMs,
  shouldStopScrolling,
  resolveCutoff,
  parsePtDate,
  resolveListDates,
  excludeBeforeCutoff,
  reachedCutoff,
  formatDateWithYear,
  stampGroupDate,
  mergeWithExisting,
  parseExistingPurchases,
  DEFAULT_LOGIN_TIMEOUT_MS,
  POLL_INTERVAL_MS,
  resolveLoginTimeoutMs,
  isLoginUrl,
  inspectPageReadiness,
  waitForPurchasesList
};

if (typeof module !== "undefined" && module.exports) {
  module.exports = parser;
  module.exports.PLACEHOLDER_TITLE = PLACEHOLDER_TITLE;
  module.exports.parsePurchaseUrl = parsePurchaseUrl;
  module.exports.lacksCents = lacksCents;
  module.exports.normalizeListPrice = normalizeListPrice;
  module.exports.resolveDetailPrices = resolveDetailPrices;
  module.exports.assertNonEmptyPurchases = assertNonEmptyPurchases;
  module.exports.extractRowData = extractRowData;
  module.exports.extractListPurchases = extractListPurchases;
  module.exports.extractDetailDom = extractDetailDom;
  module.exports.SCROLL_DELAY_MIN_MS = SCROLL_DELAY_MIN_MS;
  module.exports.SCROLL_DELAY_MAX_MS = SCROLL_DELAY_MAX_MS;
  module.exports.MAX_CONSECUTIVE_NO_NEW = MAX_CONSECUTIVE_NO_NEW;
  module.exports.MAX_SCROLLS = MAX_SCROLLS;
  module.exports.scrollDelayMs = scrollDelayMs;
  module.exports.shouldStopScrolling = shouldStopScrolling;
  module.exports.resolveCutoff = resolveCutoff;
  module.exports.parsePtDate = parsePtDate;
  module.exports.resolveListDates = resolveListDates;
  module.exports.excludeBeforeCutoff = excludeBeforeCutoff;
  module.exports.reachedCutoff = reachedCutoff;
  module.exports.formatDateWithYear = formatDateWithYear;
  module.exports.stampGroupDate = stampGroupDate;
  module.exports.mergeWithExisting = mergeWithExisting;
  module.exports.parseExistingPurchases = parseExistingPurchases;
  module.exports.DEFAULT_LOGIN_TIMEOUT_MS = DEFAULT_LOGIN_TIMEOUT_MS;
  module.exports.POLL_INTERVAL_MS = POLL_INTERVAL_MS;
  module.exports.resolveLoginTimeoutMs = resolveLoginTimeoutMs;
  module.exports.isLoginUrl = isLoginUrl;
  module.exports.inspectPageReadiness = inspectPageReadiness;
  module.exports.waitForPurchasesList = waitForPurchasesList;
}

if (typeof window !== "undefined") {
  window.MercadoLivreParser = parser;
}
