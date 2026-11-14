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

// Decide which prices to keep for a pack whose list price lacked cents:
// the detail page's when it has any, otherwise the list's own (normalized).
function resolveDetailPrices(extracted, entries, placeholder = PLACEHOLDER_TITLE) {
  const detailItems = extracted || [];
  if (detailItems.some((item) => item.priceStr && item.priceStr !== "0,00")) {
    return { items: detailItems, source: "detail" };
  }

  const items = (entries || []).map((entry, idx) => {
    const detail = detailItems.find((item) => item.orderId === entry.orderId) || detailItems[idx];
    const detailTitle = detail && detail.title !== placeholder ? detail.title : "";
    return {
      orderId: entry.orderId,
      title: entry.title && entry.title !== placeholder ? entry.title : detailTitle || placeholder,
      priceStr: normalizeListPrice(entry.priceStr),
      dateStr: (detail && detail.dateStr) || entry.dateStr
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

const parser = {
  PLACEHOLDER_TITLE,
  parsePurchaseUrl,
  lacksCents,
  normalizeListPrice,
  resolveDetailPrices,
  assertNonEmptyPurchases,
  extractRowData,
  extractListPurchases,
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
  parseExistingPurchases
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
}

if (typeof window !== "undefined") {
  window.MercadoLivreParser = parser;
}
