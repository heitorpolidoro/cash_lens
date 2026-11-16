import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";
import {
  parsePurchaseUrl,
  extractRowData,
  extractListPurchases,
  extractDetailDom,
  lacksCents,
  assertNonEmptyPurchases,
  normalizeListPrice,
  resolveDetailPrices,
  scrollDelayMs,
  shouldStopScrolling,
  SCROLL_DELAY_MIN_MS,
  SCROLL_DELAY_MAX_MS,
  MAX_CONSECUTIVE_NO_NEW,
  resolveCutoff,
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
} from "./mercado_livre_parser.js";
import fs from "node:fs";

const scrapersDir = path.dirname(fileURLToPath(import.meta.url));

test("login timeout uses LOGIN_TIMEOUT_MS or defaults to 300000", () => {
  assert.equal(DEFAULT_LOGIN_TIMEOUT_MS, 300000);
  assert.equal(POLL_INTERVAL_MS, 1000);
  assert.equal(resolveLoginTimeoutMs({}), 300000);
  assert.equal(resolveLoginTimeoutMs(), 300000);
  assert.equal(resolveLoginTimeoutMs({ LOGIN_TIMEOUT_MS: "" }), 300000);
  assert.equal(resolveLoginTimeoutMs({ LOGIN_TIMEOUT_MS: "45000" }), 45000);
  for (const invalid of ["0", "-5", "abc", "1.5", "10s"]) {
    assert.throws(() => resolveLoginTimeoutMs({ LOGIN_TIMEOUT_MS: invalid }), /LOGIN_TIMEOUT_MS/);
  }
});

test("isLoginUrl recognizes Mercado Livre authentication pages", () => {
  assert.equal(isLoginUrl("https://www.mercadolivre.com/jms/mlb/lgz/login?platform_id=ML"), true);
  assert.equal(isLoginUrl("https://auth.mercadolivre.com.br/something"), true);
  assert.equal(isLoginUrl("https://www.mercadolivre.com.br/login"), true);
  assert.equal(isLoginUrl("https://www.mercadolivre.com.br/authentication/x"), true);
  assert.equal(isLoginUrl("https://www.mercadolivre.com.br/gz/account-verification?x=1"), true);
  assert.equal(isLoginUrl("https://myaccount.mercadolivre.com.br/my_purchases/list"), false);
  assert.equal(isLoginUrl(""), false);
  assert.equal(isLoginUrl(null), false);
  assert.equal(isLoginUrl("not a url"), false);
});

test("inspectPageReadiness distinguishes ready, login_required, and loading states", () => {
  const loginUrl = "https://www.mercadolivre.com/jms/mlb/lgz/login?platform_id=ML&go=x";
  const listUrl = "https://myaccount.mercadolivre.com.br/my_purchases/list";
  assert.equal(inspectPageReadiness({ url: loginUrl, hasPurchaseRow: true, hasLoginForm: true }), "ready");
  assert.equal(inspectPageReadiness({ url: listUrl, hasPurchaseRow: true }), "ready");
  assert.equal(inspectPageReadiness({ url: loginUrl, hasPurchaseRow: false }), "login_required");
  assert.equal(
    inspectPageReadiness({ url: listUrl, hasPurchaseRow: false, hasLoginForm: true }),
    "login_required"
  );
  assert.equal(
    inspectPageReadiness({ url: listUrl, hasPurchaseRow: false, hasLoginForm: false }),
    "loading"
  );
  assert.equal(inspectPageReadiness({}), "loading");
});

// Fake clock: sleep advances time instantly so polling tests run fast
function fakeClock() {
  let current = 0;
  return {
    now: () => current,
    sleep: async (ms) => {
      current += ms;
    }
  };
}

test("waitForPurchasesList logs login notice once and resolves when purchase row appears", async () => {
  const states = ["loading", "login_required", "login_required", "ready"];
  let calls = 0;
  let notices = 0;
  const clock = fakeClock();

  await waitForPurchasesList({
    evaluateState: async () => states[calls++],
    sleep: clock.sleep,
    now: clock.now,
    timeoutMs: 60000,
    pollIntervalMs: 1000,
    onLoginRequired: () => {
      notices++;
    }
  });

  assert.equal(calls, 4);
  assert.equal(notices, 1);
});

test("waitForPurchasesList survives transient navigation errors and rejects on timeout", async () => {
  let calls = 0;
  let notices = 0;
  const clock = fakeClock();

  await assert.rejects(
    waitForPurchasesList({
      evaluateState: async () => {
        calls++;
        if (calls === 1) {
          throw new Error("page.evaluate: Execution context was destroyed, most likely because of a navigation");
        }
        if (calls === 2) {
          throw new Error("page.evaluate: Navigation interrupted");
        }
        return "login_required";
      },
      sleep: clock.sleep,
      now: clock.now,
      timeoutMs: 5000,
      pollIntervalMs: 1000,
      onLoginRequired: () => {
        notices++;
      }
    }),
    /Tempo limite esgotado aguardando a lista de compras do Mercado Livre/
  );

  assert.ok(calls > 2, "keeps polling after transient errors");
  assert.equal(notices, 1);
  assert.ok(clock.now() >= 5000);
});

test("waitForPurchasesList propagates non-transient evaluation errors", async () => {
  const clock = fakeClock();
  await assert.rejects(
    waitForPurchasesList({
      evaluateState: async () => {
        throw new Error("Target page, context or browser has been closed");
      },
      sleep: clock.sleep,
      now: clock.now,
      timeoutMs: 5000,
      pollIntervalMs: 1000
    }),
    /has been closed/
  );
});

test("waitForPurchasesList uses real timers by default", async () => {
  let calls = 0;
  await waitForPurchasesList({
    evaluateState: async () => (++calls >= 2 ? "ready" : "loading"),
    timeoutMs: 1000,
    pollIntervalMs: 5
  });
  assert.equal(calls, 2);
});

test("scraper does not use readline or fail on closed/piped stdin", () => {
  const scriptPath = path.join(scrapersDir, "mercado_livre_orders.js");
  const source = fs.readFileSync(scriptPath, "utf-8");
  assert.doesNotMatch(source, /readline/);
  assert.doesNotMatch(source, /\[ENTER\]/);

  for (const stdio of [["pipe", "pipe", "pipe"], ["ignore", "pipe", "pipe"]]) {
    const result = spawnSync("node", [scriptPath], {
      encoding: "utf-8",
      input: stdio[0] === "pipe" ? "\n" : undefined,
      stdio,
      env: { ...process.env, LOGIN_TIMEOUT_MS: "invalid" },
      timeout: 15000
    });
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /LOGIN_TIMEOUT_MS/);
    assert.doesNotMatch(result.stderr, /ERR_USE_AFTER_CLOSE/);
    assert.doesNotMatch(result.stdout, /Iniciando navegador/);
  }
});

test("cutoff uses SINCE over MIN_YEAR", () => {
  assert.equal(resolveCutoff({ SINCE: "2026-10-01", MIN_YEAR: "2024" }), "2026-10-01");
  assert.equal(resolveCutoff({ MIN_YEAR: "2024" }), "2024-01-01");
  assert.equal(resolveCutoff({}), "2025-01-01");
  assert.equal(resolveCutoff({ SINCE: "", MIN_YEAR: "" }), "2025-01-01");
});

test("invalid cutoff is rejected", () => {
  assert.throws(() => resolveCutoff({ SINCE: "2026-13-01" }), /SINCE/);
  assert.throws(() => resolveCutoff({ SINCE: "01/10/2026" }), /SINCE/);
  assert.throws(() => resolveCutoff({ SINCE: "2026-02-30" }), /SINCE/);
  assert.throws(() => resolveCutoff({ MIN_YEAR: "25" }), /MIN_YEAR/);
});

test("years are deduced from list order", () => {
  assert.deepEqual(
    resolveListDates(
      ["5 de fev.", "20 de dez.", "3 de jan.", "15 de nov. de 2024", "2 de out."],
      "2026-02-10"
    ),
    ["2026-02-05", "2025-12-20", "2025-01-03", "2024-11-15", "2024-10-02"]
  );
  assert.deepEqual(
    resolveListDates(["5 de fev.", "Data não encontrada", "20 de dez."], "2026-02-10"),
    ["2026-02-05", null, "2025-12-20"]
  );
});

test("entries before the cutoff are excluded", () => {
  const entries = [
    { orderId: "1", dateStr: "20 de dez." },
    { orderId: "2", dateStr: "Data não encontrada" },
    { orderId: "3", dateStr: "19 de dez." }
  ];
  const kept = excludeBeforeCutoff(entries, "2026-01-05", "2025-12-20");
  assert.deepEqual(
    kept.map((e) => e.orderId),
    ["1", "2"]
  );
  assert.equal(reachedCutoff(entries, "2026-01-05", "2025-12-20"), true);
  assert.equal(reachedCutoff(entries.slice(0, 2), "2026-01-05", "2025-12-20"), false);
});

test("merge keeps older orders", () => {
  const existing = [
    { orderId: "A", title: "a", priceStr: "1,00", dateStr: "1 de nov.", url: "ua" },
    { orderId: "B", title: "b", priceStr: "2,00", dateStr: "1 de jun.", url: "ub" },
    { orderId: "C-p2", title: "c-old", priceStr: "3,00", dateStr: "1 de mai.", url: "uc" },
    { orderId: "U", title: "u", priceStr: "4,00", dateStr: "Data não encontrada", url: "uu" }
  ];
  const batch = [
    { orderId: "N", title: "n", priceStr: "5,00", dateStr: "1 de jan. de 2026", url: "un" },
    { orderId: "C", title: "c", priceStr: "6,00", dateStr: "1 de mai. de 2025", url: "uc" }
  ];

  const { purchases, preserved } = mergeWithExisting(batch, existing, "2026-01-15", "2025-10-01");

  assert.deepEqual(
    purchases.map((p) => p.orderId),
    ["N", "C", "B", "U"]
  );
  assert.equal(preserved, 2);
  assert.deepEqual(purchases[0], batch[0]);
  assert.deepEqual(purchases[1], batch[1]);
  assert.deepEqual(purchases[2], { ...existing[1], dateStr: "1 de jun. de 2025" });
  assert.deepEqual(purchases[3], existing[3]);
});

test("existing purchase file must be a JSON array", () => {
  assert.deepEqual(parseExistingPurchases('[{"orderId":"1"}]'), [{ orderId: "1" }]);
  assert.throws(() => parseExistingPurchases('{"orderId":"1"}'), /mercado_livre_compras\.json/);
  assert.throws(() => parseExistingPurchases("not json"), /mercado_livre_compras\.json/);
});

test("written dates carry the year", () => {
  assert.equal(formatDateWithYear("31 de out.", "2025-10-31"), "31 de out. de 2025");
  assert.equal(formatDateWithYear("15 de nov. de 2024", "2024-11-15"), "15 de nov. de 2024");
  assert.equal(formatDateWithYear("Data não encontrada", null), "Data não encontrada");
});

test("repriced items take the group's list date", () => {
  const items = [
    { orderId: "X-1", title: "t1", priceStr: "1,00", dateStr: "31 de out." },
    { orderId: "X-p2", title: "t2", priceStr: "2,00", dateStr: "10 de maio de 2026" }
  ];

  const stamped = stampGroupDate(items, { orderId: "X", dateStr: "31 de out." }, "2025-10-31");
  assert.deepEqual(
    stamped.map((i) => [i.orderId, i.dateStr]),
    [
      ["X-1", "31 de out. de 2025"],
      ["X-p2", "31 de out. de 2025"]
    ]
  );

  const unresolved = stampGroupDate(items, { orderId: "X", dateStr: "Data não encontrada" }, null);
  assert.deepEqual(
    unresolved.map((i) => i.dateStr),
    ["31 de out.", "10 de maio de 2026"]
  );
});

test("scraper exits non-zero on an invalid SINCE before launching a browser", () => {
  const scriptPath = path.join(scrapersDir, "mercado_livre_orders.js");
  const result = spawnSync("node", [scriptPath], {
    encoding: "utf-8",
    input: "",
    env: { ...process.env, SINCE: "2026-13-01" },
    timeout: 15000
  });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /SINCE/);
  assert.doesNotMatch(result.stdout, /Iniciando navegador/);
});

test("scraper script parses (node --check)", () => {
  const scriptPath = path.join(scrapersDir, "mercado_livre_orders.js");
  const result = spawnSync("node", ["--check", scriptPath], { encoding: "utf-8" });
  assert.equal(result.status, 0, result.stderr);
});

test("scrollDelayMs returns a randomized delay between 2 and 4 seconds", () => {
  assert.equal(SCROLL_DELAY_MIN_MS, 2000);
  assert.equal(SCROLL_DELAY_MAX_MS, 4000);
  assert.equal(scrollDelayMs(() => 0), 2000);
  assert.equal(scrollDelayMs(() => 0.5), 3000);
  assert.ok(scrollDelayMs(() => 0.999999) <= 4000);

  const samples = new Set();
  for (let i = 0; i < 50; i++) {
    const delay = scrollDelayMs();
    assert.ok(delay >= 2000 && delay <= 4000, `delay ${delay} out of range`);
    assert.ok(Number.isInteger(delay));
    samples.add(delay);
  }
  assert.ok(samples.size > 1, "delay must not be a fixed constant");
});

test("shouldStopScrolling only stops after at least 5 consecutive empty attempts", () => {
  assert.ok(MAX_CONSECUTIVE_NO_NEW >= 5);
  for (let n = 0; n < MAX_CONSECUTIVE_NO_NEW; n++) {
    assert.equal(shouldStopScrolling(n, 1, 200), false);
  }
  assert.equal(shouldStopScrolling(MAX_CONSECUTIVE_NO_NEW, 1, 200), true);
});

test("shouldStopScrolling stops at the safety scroll limit", () => {
  assert.equal(shouldStopScrolling(0, 199, 200), false);
  assert.equal(shouldStopScrolling(0, 200, 200), true);
});

// Minimal mock DOM node for unit testing DOM extraction without launching a full browser
function mockElement(tagName, { attributes = {}, text = "", children = [] } = {}) {
  const el = {
    tagName: tagName.toUpperCase(),
    attributes: { ...attributes },
    children: [...children],
    innerText: text,
    href: attributes.href || "",
    parentElement: null,
    getAttribute(name) {
      return this.attributes[name] || null;
    },
    querySelectorAll(selector) {
      return findDescendants(this, selector);
    },
    querySelector(selector) {
      const results = findDescendants(this, selector);
      return results.length > 0 ? results[0] : null;
    },
    closest(selector) {
      let current = this;
      while (current) {
        if (elementMatches(current, selector)) return current;
        current = current.parentElement;
      }
      return null;
    }
  };

  for (const child of children) {
    child.parentElement = el;
  }

  // If text is not provided, aggregate from children
  if (!text && children.length > 0) {
    Object.defineProperty(el, "innerText", {
      get() {
        return this.children.map((c) => c.innerText).join(" ");
      }
    });
  }

  return el;
}

function elementMatches(el, selector) {
  if (!el || !selector) return false;
  const parts = selector.split(",").map((s) => s.trim());
  return parts.some((part) => {
    if (part.startsWith(".")) {
      const className = part.slice(1);
      const classAttr = el.attributes.class || "";
      return classAttr.split(/\s+/).includes(className);
    }
    if (part.includes(".")) {
      const [tag, className] = part.split(".");
      const classAttr = el.attributes.class || "";
      return (
        el.tagName.toLowerCase() === tag.toLowerCase() &&
        classAttr.split(/\s+/).includes(className)
      );
    }
    if (part.startsWith("[") && part.endsWith("]")) {
      const inside = part.slice(1, -1);
      if (inside.includes("*=")) {
        const [attr, val] = inside.split("*=");
        const cleanVal = val.replace(/["']/g, "");
        return (el.attributes[attr] || "").includes(cleanVal);
      }
      if (inside.includes("=")) {
        const [attr, val] = inside.split("=");
        const cleanVal = val.replace(/["']/g, "");
        return el.attributes[attr] === cleanVal;
      }
      return Boolean(el.attributes[inside]);
    }
    return el.tagName.toLowerCase() === part.toLowerCase();
  });
}

function findDescendants(root, selector) {
  const matches = [];
  function walk(node) {
    for (const child of node.children) {
      if (elementMatches(child, selector)) {
        matches.push(child);
      }
      walk(child);
    }
  }
  walk(root);
  return matches;
}

test("parsePurchaseUrl matches post-purchase URL with orderId and packId query params", () => {
  const url =
    "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=456&orderId=789";
  const parsed = parsePurchaseUrl(url);

  assert.ok(parsed, "Should return a parsed result");
  assert.equal(parsed.purchaseId, "123");
  assert.equal(parsed.packId, "456");
  assert.equal(parsed.orderId, "789");
  assert.equal(parsed.packKey, "123");
  assert.equal(parsed.url, url);
});

test("parsePurchaseUrl matches hyphenated my-purchases status URLs", () => {
  const url =
    "https://myaccount.mercadolivre.com.br/my-purchases/987654/status?orderId=112233";
  const parsed = parsePurchaseUrl(url);

  assert.ok(parsed);
  assert.equal(parsed.purchaseId, "987654");
  assert.equal(parsed.orderId, "112233");
});

test("parsePurchaseUrl matches legacy /my_purchases/123/status URL", () => {
  const url = "https://myaccount.mercadolivre.com.br/my_purchases/123/status";
  const parsed = parsePurchaseUrl(url);

  assert.ok(parsed);
  assert.equal(parsed.purchaseId, "123");
  assert.equal(parsed.orderId, "123");
  assert.equal(parsed.packKey, "123");
});

test("parsePurchaseUrl matches legacy /purchases/pack/456/detail URL", () => {
  const url = "https://myaccount.mercadolivre.com.br/purchases/pack/456/detail";
  const parsed = parsePurchaseUrl(url);

  assert.ok(parsed);
  assert.equal(parsed.purchaseId, "456");
  assert.equal(parsed.orderId, "456");
  assert.equal(parsed.packKey, "456");
});

test("parsePurchaseUrl matches legacy /purchases/789/detail URL", () => {
  const url = "https://myaccount.mercadolivre.com.br/purchases/789/detail";
  const parsed = parsePurchaseUrl(url);

  assert.ok(parsed);
  assert.equal(parsed.purchaseId, "789");
  assert.equal(parsed.orderId, "789");
});

test("parsePurchaseUrl ignores produto.mercadolivre.com.br ('Comprar novamente') links", () => {
  const url =
    "https://produto.mercadolivre.com.br/MLB-12345678-50-unidades-grampo-para-cabo-de-aco";
  const parsed = parsePurchaseUrl(url);

  assert.equal(parsed, null);
});

test("parsePurchaseUrl ignores non-purchase links", () => {
  assert.equal(parsePurchaseUrl("https://www.mercadolivre.com.br/ajuda"), null);
  assert.equal(parsePurchaseUrl("https://myaccount.mercadolivre.com.br/summary"), null);
  assert.equal(parsePurchaseUrl(""), null);
  assert.equal(parsePurchaseUrl(null), null);
});

test("extractRowData extracts title from first <p> and date/price from second <p> on li.andes-list__item", () => {
  const purchaseLink = mockElement("a", {
    attributes: {
      href: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=456&orderId=789",
      class: "andes-list__item-link"
    },
    children: [
      mockElement("p", { text: "50 Unidades Grampo Para Cabo De Aço Leve 03-1/8" }),
      mockElement("p", { text: "Comprado em 31 de out. | R$ 21" })
    ]
  });

  const repurchaselink = mockElement("a", {
    attributes: {
      href: "https://produto.mercadolivre.com.br/MLB-12345678",
      class: "andes-button"
    },
    text: "Comprar novamente"
  });

  const detailLink = mockElement("a", {
    attributes: {
      href: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=456&orderId=789",
      class: "andes-button--loud"
    },
    text: "Ver detalhe"
  });

  const row = mockElement("li", {
    attributes: {
      class: "andes-list__item",
      id: "list-row-abc-123"
    },
    children: [purchaseLink, repurchaselink, detailLink]
  });

  const extracted = extractRowData(row);

  assert.ok(extracted);
  assert.equal(extracted.orderId, "789");
  assert.equal(extracted.packKey, "123");
  assert.equal(extracted.title, "50 Unidades Grampo Para Cabo De Aço Leve 03-1/8");
  assert.equal(extracted.dateStr, "31 de out.");
  assert.equal(extracted.priceStr, "21");
  assert.equal(lacksCents(extracted.priceStr), true);
});

function rowWithSecondParagraph(text) {
  const purchaseLink = mockElement("a", {
    attributes: {
      href: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/300/status?orderId=301"
    },
    children: [mockElement("p", { text: "Item" }), mockElement("p", { text })]
  });
  return mockElement("li", { attributes: { class: "andes-list__item" }, children: [purchaseLink] });
}

test("extractRowData keeps whole-real list prices of R$ 100 and up intact", () => {
  const extracted = extractRowData(rowWithSecondParagraph("Comprado em 31 de out. | R$ 210"));
  assert.equal(extracted.priceStr, "210");
  assert.equal(lacksCents(extracted.priceStr), true);
});

test("extractRowData keeps whole-real list prices with a thousands separator intact", () => {
  const extracted = extractRowData(rowWithSecondParagraph("Comprado em 31 de out. | R$ 1.299"));
  assert.equal(extracted.priceStr, "1.299");
  assert.equal(lacksCents(extracted.priceStr), true);
});

test("extractRowData does not split a whole-real price in the row text fallback", () => {
  const row = mockElement("div", {
    attributes: { class: "bf-ui-card" },
    text: "Item\nR$ 210\n31 de out.",
    children: [
      mockElement("a", {
        attributes: {
          href: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/400/status?orderId=401"
        }
      })
    ]
  });
  const extracted = extractRowData(row);
  assert.notEqual(extracted.priceStr, "2,10");
  assert.equal(lacksCents(extracted.priceStr), true);
});

test("extractRowData joins cents rendered as a separate token in the row text fallback", () => {
  const row = mockElement("div", {
    attributes: { class: "bf-ui-card" },
    text: "Item\nR$ 210\n90\n31 de out.",
    children: [
      mockElement("a", {
        attributes: {
          href: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/500/status?orderId=501"
        }
      })
    ]
  });
  assert.equal(extractRowData(row).priceStr, "210,90");
});

test("extractRowData extracts price with cents when present in second <p>", () => {
  const purchaseLink = mockElement("a", {
    attributes: {
      href: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/100/status?orderId=200"
    },
    children: [
      mockElement("p", { text: "Cabo USB-C Trançado 2m" }),
      mockElement("p", { text: "Comprado em 15 de nov. de 2025 | R$ 45,90" })
    ]
  });

  const row = mockElement("li", {
    attributes: { class: "andes-list__item" },
    children: [purchaseLink]
  });

  const extracted = extractRowData(row);

  assert.ok(extracted);
  assert.equal(extracted.orderId, "200");
  assert.equal(extracted.title, "Cabo USB-C Trançado 2m");
  assert.equal(extracted.dateStr, "15 de nov. de 2025");
  assert.equal(extracted.priceStr, "45,90");
  assert.equal(lacksCents(extracted.priceStr), false);
});

test("extractRowData falls back to card selectors when <p> tags are not inside title link", () => {
  const card = mockElement("div", {
    attributes: { class: "bf-ui-card" },
    children: [
      mockElement("a", {
        attributes: {
          href: "https://myaccount.mercadolivre.com.br/my_purchases/555/status"
        },
        text: "Ver detalhe"
      }),
      mockElement("div", {
        attributes: { class: "bf-ui-row-with-ellipsis__title" },
        text: "Mouse Sem Fio"
      }),
      mockElement("div", {
        attributes: { class: "bf-ui-price-small" },
        text: "89"
      }),
      mockElement("div", {
        attributes: { class: "bf-ui-price-small-cents" },
        text: "50"
      }),
      mockElement("span", {
        text: "Entregue em 10 de maio de 2026"
      })
    ]
  });

  const extracted = extractRowData(card);

  assert.ok(extracted);
  assert.equal(extracted.orderId, "555");
  assert.equal(extracted.title, "Mouse Sem Fio");
  assert.equal(extracted.priceStr, "89,50");
  assert.equal(extracted.dateStr, "10 de maio de 2026");
});

test("extractListPurchases extracts all purchase items from root and skips non-purchase links", () => {
  const row1 = mockElement("li", {
    attributes: { class: "andes-list__item" },
    children: [
      mockElement("a", {
        attributes: {
          href: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/1/status?orderId=10"
        },
        children: [
          mockElement("p", { text: "Item 1" }),
          mockElement("p", { text: "Comprado em 1 de jan. | R$ 10,00" })
        ]
      })
    ]
  });

  const row2 = mockElement("li", {
    attributes: { class: "andes-list__item" },
    children: [
      mockElement("a", {
        attributes: {
          href: "https://produto.mercadolivre.com.br/MLB-ignored"
        },
        text: "Banner publicitário ou comprar novamente"
      })
    ]
  });

  const row3 = mockElement("li", {
    attributes: { class: "andes-list__item" },
    children: [
      mockElement("a", {
        attributes: {
          href: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/2/status?orderId=20"
        },
        children: [
          mockElement("p", { text: "Item 2" }),
          mockElement("p", { text: "Comprado em 2 de jan. | R$ 20,00" })
        ]
      })
    ]
  });

  const root = mockElement("ul", {
    attributes: { class: "andes-list" },
    children: [row1, row2, row3]
  });

  const list = extractListPurchases(root);
  assert.equal(list.length, 2);
  assert.equal(list[0].orderId, "10");
  assert.equal(list[1].orderId, "20");
});

test("lacksCents correctly identifies prices needing detail resolution", () => {
  assert.equal(lacksCents("21"), true);
  assert.equal(lacksCents("0,00"), true);
  assert.equal(lacksCents(""), true);
  assert.equal(lacksCents(null), true);
  assert.equal(lacksCents("21,50"), false);
  assert.equal(lacksCents("1.234,56"), false);
});

test("normalizeListPrice appends ,00 to whole-real list prices", () => {
  assert.equal(normalizeListPrice("21"), "21,00");
  assert.equal(normalizeListPrice("1.217"), "1.217,00");
  assert.equal(normalizeListPrice("21,50"), "21,50");
  assert.equal(normalizeListPrice("0,00"), "0,00");
  assert.equal(normalizeListPrice(""), "0,00");
  assert.equal(normalizeListPrice(null), "0,00");
  assert.equal(normalizeListPrice("abc"), "0,00");
});

test("resolveDetailPrices keeps detail prices when the detail page has a value", () => {
  const entries = [{ orderId: "1", title: "Item", priceStr: "21", dateStr: "31 de out.", url: "u" }];
  const extracted = [{ orderId: "1", title: "Item", priceStr: "21,90", dateStr: "31 de out." }];

  const { items, source } = resolveDetailPrices(extracted, entries);

  assert.equal(source, "detail");
  assert.deepEqual(items, [{ ...extracted[0], url: "u" }]);
});

test("resolveDetailPrices preserves each item's own URL in a multi-item cart and never reuses another item's URL", () => {
  const entries = [
    {
      orderId: "2000016732243174",
      title: "Item 1",
      priceStr: "50",
      dateStr: "31 de out.",
      url: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=1&orderId=2000016732243174"
    },
    {
      orderId: "2000016732250838",
      title: "Item 2",
      priceStr: "30",
      dateStr: "31 de out.",
      url: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=2&orderId=2000016732250838"
    }
  ];
  const extracted = [
    {
      orderId: "2000016732243174",
      title: "Item 1",
      priceStr: "50,00",
      dateStr: "31 de out."
    },
    {
      orderId: "2000016732250838",
      title: "Item 2",
      priceStr: "30,50",
      dateStr: "31 de out."
    },
    {
      orderId: "2000018115231386",
      title: "Item 3 sem link próprio",
      priceStr: "15,00",
      dateStr: "31 de out."
    }
  ];

  const { items, source } = resolveDetailPrices(extracted, entries);

  assert.equal(source, "detail");
  assert.deepEqual(
    items.map((i) => ({ orderId: i.orderId, url: i.url })),
    [
      {
        orderId: "2000016732243174",
        url: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=1&orderId=2000016732243174"
      },
      {
        orderId: "2000016732250838",
        url: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=2&orderId=2000016732250838"
      },
      {
        orderId: "2000018115231386",
        url: ""
      }
    ]
  );
});

test("extractDetailDom extracts each item's own href on a multi-item pack detail page and leaves missing links empty", () => {
  const card1 = mockElement("div", {
    attributes: { class: "bf-ui-card" },
    children: [
      mockElement("div", {
        attributes: { class: "bf-ui-row-with-ellipsis__title" },
        text: "Produto A"
      }),
      mockElement("div", {
        attributes: { class: "bf-ui-rich-price" },
        text: "R$ 50,00"
      }),
      mockElement("a", {
        attributes: {
          href: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=1&orderId=2000016732243174"
        }
      })
    ]
  });

  const card2 = mockElement("div", {
    attributes: { class: "bf-ui-card" },
    children: [
      mockElement("div", {
        attributes: { class: "bf-ui-row-with-ellipsis__title" },
        text: "Produto B"
      }),
      mockElement("div", {
        attributes: { class: "bf-ui-rich-price" },
        text: "R$ 30,50"
      }),
      mockElement("a", {
        attributes: {
          href: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=2&orderId=2000016732250838"
        }
      })
    ]
  });

  const card3 = mockElement("div", {
    attributes: { class: "bf-ui-card" },
    children: [
      mockElement("div", {
        attributes: { class: "bf-ui-row-with-ellipsis__title" },
        text: "Produto C"
      }),
      mockElement("div", {
        attributes: { class: "bf-ui-rich-price" },
        text: "R$ 15,00"
      })
    ]
  });

  const root = mockElement("div", {
    children: [
      mockElement("div", {
        attributes: { class: "bf-ui-ticket__subtitle" },
        text: "31 de out. de 2026 | #123"
      }),
      card1,
      card2,
      card3
    ]
  });

  const items = extractDetailDom(root, {
    fallbackId: "2000016732243174",
    fallbackDate: "31 de out.",
    fallbackItemTitle: "Produto A",
    fallbackIds: ["2000016732243174", "2000016732250838", "2000016732241318"]
  });

  assert.deepEqual(items, [
    {
      orderId: "2000016732243174",
      dateStr: "31 de out. de 2026",
      priceStr: "50,00",
      title: "Produto A",
      url: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=1&orderId=2000016732243174"
    },
    {
      orderId: "2000016732250838",
      dateStr: "31 de out. de 2026",
      priceStr: "30,50",
      title: "Produto B",
      url: "https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=2&orderId=2000016732250838"
    },
    {
      orderId: "2000016732241318",
      dateStr: "31 de out. de 2026",
      priceStr: "15,00",
      title: "Produto C",
      url: ""
    }
  ]);
});

test("resolveDetailPrices falls back to the list price when the detail page has none", () => {
  const entries = [
    {
      orderId: "2000019267868214",
      title: "50 Unidades Grampo Para Cabo De Aço Leve 03-1/8",
      priceStr: "21",
      dateStr: "31 de out.",
      url: "u"
    }
  ];
  const extracted = [
    {
      orderId: "2000019267868214",
      title: "50 Unidades Grampo Para Cabo De Aço Leve 03-1/8",
      priceStr: "0,00",
      dateStr: "31 de out."
    }
  ];

  const { items, source } = resolveDetailPrices(extracted, entries);

  assert.equal(source, "list");
  assert.equal(items.length, 1);
  assert.equal(items[0].orderId, "2000019267868214");
  assert.equal(items[0].priceStr, "21,00");
  assert.equal(items[0].title, "50 Unidades Grampo Para Cabo De Aço Leve 03-1/8");
  assert.equal(items[0].dateStr, "31 de out.");
  assert.equal(items[0].url, "u");
});

test("resolveDetailPrices uses the detail title when the list only had the placeholder", () => {
  const entries = [
    { orderId: "5", title: "Produto Mercado Livre", priceStr: "40", dateStr: "1 de abr.", url: "u" }
  ];
  const extracted = [{ orderId: "5", title: "Flauta Doce", priceStr: "0,00", dateStr: "1 de abr." }];

  const { items, source } = resolveDetailPrices(extracted, entries);

  assert.equal(source, "list");
  assert.equal(items[0].title, "Flauta Doce");
  assert.equal(items[0].priceStr, "40,00");
  assert.equal(items[0].url, "u");
});

test("resolveDetailPrices keeps one record per list entry of a pack on list fallback with each entry's URL", () => {
  const entries = [
    { orderId: "a", title: "A", priceStr: "10", dateStr: "d", url: "u-a" },
    { orderId: "b", title: "B", priceStr: "20", dateStr: "d", url: "u-b" }
  ];
  const extracted = [
    { orderId: "a", title: "A", priceStr: "0,00", dateStr: "d" },
    { orderId: "b", title: "B", priceStr: "0,00", dateStr: "d" }
  ];

  const { items, source } = resolveDetailPrices(extracted, entries);

  assert.equal(source, "list");
  assert.deepEqual(
    items.map((i) => [i.orderId, i.priceStr, i.url]),
    [
      ["a", "10,00", "u-a"],
      ["b", "20,00", "u-b"]
    ]
  );
});

test("resolveDetailPrices reports none when neither detail nor list has a price", () => {
  const entries = [{ orderId: "9", title: "Devolução pendente", priceStr: "0,00", dateStr: "x", url: "u" }];
  const extracted = [{ orderId: "9", title: "Devolução pendente", priceStr: "0,00", dateStr: "x" }];

  const { items, source } = resolveDetailPrices(extracted, entries);

  assert.equal(source, "none");
  assert.equal(items[0].priceStr, "0,00");
});

test("assertNonEmptyPurchases throws on empty or null purchase list", () => {
  assert.throws(
    () => assertNonEmptyPurchases([]),
    /Nenhuma compra foi encontrada/
  );
  assert.throws(
    () => assertNonEmptyPurchases(null),
    /Nenhuma compra foi encontrada/
  );
});

test("assertNonEmptyPurchases succeeds on non-empty purchase list", () => {
  assert.doesNotThrow(() =>
    assertNonEmptyPurchases([{ orderId: "123", priceStr: "10,00" }])
  );
});

test("attempting to finalize an empty purchase list triggers an error and non-zero exit", () => {
  const currentDir = path.dirname(fileURLToPath(import.meta.url));
  const parserPath = path.join(currentDir, "mercado_livre_parser.js");

  const script = `
    const { assertNonEmptyPurchases } = require(${JSON.stringify(parserPath)});
    try {
      assertNonEmptyPurchases([]);
    } catch (err) {
      console.error(err.message);
      process.exit(1);
    }
  `;

  const result = spawnSync("node", ["-e", script], { encoding: "utf-8" });
  assert.equal(result.status, 1);
  assert.match(result.stderr, /Nenhuma compra foi encontrada/);
});
