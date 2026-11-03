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
  shouldStopScrolling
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
}

if (typeof window !== "undefined") {
  window.MercadoLivreParser = parser;
}
