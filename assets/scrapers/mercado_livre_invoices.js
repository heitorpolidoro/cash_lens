// Mercado Livre invoice scraper (write-only)
// Downloads each purchase's NF-e straight from the site's invoice endpoint, by order id. The
// order page's invoice control is a button behind a modal and a menu whose "Baixar em PDF/XML"
// buttons only open this endpoint, so no page is opened and nothing is clicked.
const fs = require("fs");
const path = require("path");

const INVOICE_ENDPOINT = "https://www.mercadolivre.com.br/emissor/omni/api/invoices-download/sale";
const FORMATS = ["pdf", "xml"];

function invoiceDownloadUrl(key, format) {
  return `${INVOICE_ENDPOINT}/${key}/${format}`;
}

function normalizePurchaseKey(orderId) {
  if (orderId == null) return "";
  return String(orderId).trim().replace(/-p\d+$/, "");
}

function isPurchaseKeyValid(key) {
  return /^\d+$/.test(key);
}

// The type is read from the bytes only: the site serves its XML as `application/pdf`.
function classifyContent(buffer) {
  if (!buffer || buffer.length === 0) return null;
  const buf = Buffer.isBuffer(buffer) ? buffer : Buffer.from(buffer);

  if (buf.length >= 5 && buf.subarray(0, 5).toString("latin1") === "%PDF-") {
    return "pdf";
  }

  const first2k = buf.subarray(0, 2048).toString("utf-8");
  const trimmed2k = first2k.replace(/^\uFEFF/, "").trimStart();

  if (/<html\b|^<!DOCTYPE\s+html/i.test(trimmed2k)) return "html";
  if (/^(<\?xml|<nfeProc|<NFe)\b/i.test(trimmed2k)) return "xml";
  if (/^[{[]/.test(trimmed2k)) return "json";

  if (buf.length >= 4 && buf[0] === 0x50 && buf[1] === 0x4b && [0x03, 0x05, 0x07].includes(buf[2])) {
    return "zip";
  }

  return "unknown";
}

function formatSummary(counts) {
  const { downloaded = 0, alreadyPresent = 0, missing = 0, failed = 0 } = counts || {};
  return `Notas fiscais: ${downloaded} baixadas, ${alreadyPresent} já existentes, ${missing} sem nota, ${failed} com falha`;
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

// One lookup per purchase: `X` and `X-p2` share a file. Entries with an unusable id have no
// purchase to share, so each of them stays on its own and is counted.
function uniquePurchases(entries) {
  const seenKeys = new Set();
  const purchases = [];

  for (const entry of entries || []) {
    const rawId = entry && entry.orderId != null ? String(entry.orderId) : "";
    const key = normalizePurchaseKey(rawId);
    if (isPurchaseKeyValid(key)) {
      if (seenKeys.has(key)) continue;
      seenKeys.add(key);
    }
    purchases.push({ rawId, key });
  }
  return purchases;
}

// Written under a temporary name and renamed once complete, so a file with its final name is
// always whole and "already present" stays trustworthy after an interrupted run.
function saveInvoice(key, body, ext, outputDir) {
  fs.mkdirSync(outputDir, { recursive: true });
  const finalPath = path.join(outputDir, `${key}.${ext}`);
  const tempPath = `${finalPath}.part`;
  fs.writeFileSync(tempPath, body);
  fs.renameSync(tempPath, finalPath);
}

// What one endpoint answer means: an invoice to save, no invoice in this format (a non-2xx
// status or the site's error JSON), or a failure (anything else, such as the login page an
// expired session returns, which must not be taken for "no invoice").
function readResponse(response) {
  if (response.status < 200 || response.status >= 300) return { kind: "none" };

  const type = classifyContent(response.body);
  if (type === "pdf" || type === "xml") return { kind: "invoice", ext: type };
  if (type === "json") return { kind: "none" };

  const size = response.body ? response.body.length : 0;
  return {
    kind: "failed",
    reason: `conteúdo não é PDF ou XML (${type || "vazio"}, ${size} bytes)`
  };
}

async function processPurchase({ key, rawId }, { outputDir, actions, beforeRequest }) {
  if (!isPurchaseKeyValid(key)) {
    return { count: "failed", line: `  [${rawId || "sem-id"}] falha: id do pedido inválido (${rawId})` };
  }

  if (
    fs.existsSync(path.join(outputDir, `${key}.pdf`)) ||
    fs.existsSync(path.join(outputDir, `${key}.xml`))
  ) {
    return { count: "alreadyPresent", line: `  [${key}] já existe` };
  }

  await beforeRequest();
  for (const format of FORMATS) {
    const response = await actions.fetchUrl(invoiceDownloadUrl(key, format));
    const result = readResponse(response);

    if (result.kind === "invoice") {
      saveInvoice(key, response.body, result.ext, outputDir);
      return { count: "downloaded", line: `  [${key}] nota fiscal salva (${result.ext})` };
    }
    if (result.kind === "failed") {
      return { count: "failed", line: `  [${key}] falha: ${result.reason}` };
    }
  }

  return { count: "missing", line: `  [${key}] sem nota fiscal` };
}

async function downloadInvoices(entries, options = {}) {
  const outputDir =
    options.outputDir || path.resolve(__dirname, "../../statements/mercado_livre_notas");
  const actions = options.actions || {};
  const delayMs = options.delayMs !== undefined ? options.delayMs : 1000;
  const logger = options.log || console.log;

  const counts = { downloaded: 0, alreadyPresent: 0, missing: 0, failed: 0 };

  // Waits only between purchases that reach the site: one already present costs no time.
  let requested = false;
  const beforeRequest = async () => {
    if (requested && delayMs > 0) await sleep(delayMs);
    requested = true;
  };

  for (const purchase of uniquePurchases(entries)) {
    let outcome;
    try {
      outcome = await processPurchase(purchase, { outputDir, actions, beforeRequest });
    } catch (err) {
      outcome = { count: "failed", line: `  [${purchase.key}] falha: ${err.message}` };
    }
    counts[outcome.count]++;
    logger(outcome.line);
  }

  const summary = formatSummary(counts);
  logger(summary);

  return { ...counts, summary };
}

module.exports = {
  downloadInvoices,
  invoiceDownloadUrl,
  classifyContent,
  formatSummary,
  normalizePurchaseKey,
  isPurchaseKeyValid
};
