const { test, describe, beforeEach, afterEach } = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const {
  downloadInvoices,
  invoiceDownloadUrl,
  classifyContent,
  formatSummary,
  normalizePurchaseKey,
  isPurchaseKeyValid
} = require("./mercado_livre_invoices");

const PDF = (text = "invoice") => Buffer.from(`%PDF-1.4 ${text}`);
const XML = Buffer.from('<?xml version="1.0"?><nfeProc><NFe>dados</NFe></nfeProc>');
const ERROR_JSON = Buffer.from('{"error":"Error downloading invoice file"}');
const LOGIN_HTML = Buffer.from("<!DOCTYPE html><html><body>Login</body></html>");

const pdfUrl = (key) => invoiceDownloadUrl(key, "pdf");
const xmlUrl = (key) => invoiceDownloadUrl(key, "xml");

// A stand-in for the browser's fetch: answers each endpoint URL from `responses`, and a URL it
// does not know with the site's answer for an order without an invoice.
function fakeFetch(responses = {}) {
  const fetched = [];
  const fetchUrl = async (url) => {
    fetched.push(url);
    const response = responses[url];
    if (typeof response === "function") return response();
    return response || { status: 500, body: ERROR_JSON };
  };
  return { fetched, fetchUrl };
}

describe("Mercado Livre Invoices Scraper", () => {
  let tmpDir;
  let lines;

  const run = (entries, actions, options = {}) =>
    downloadInvoices(entries, {
      outputDir: tmpDir,
      actions,
      delayMs: 0,
      log: (line) => lines.push(line),
      ...options
    });

  beforeEach(() => {
    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "ml-invoices-test-"));
    lines = [];
  });

  afterEach(() => {
    if (tmpDir && fs.existsSync(tmpDir)) {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  test("the download endpoint is built from the order id and the format", () => {
    assert.strictEqual(
      invoiceDownloadUrl("2000019450192484", "pdf"),
      "https://www.mercadolivre.com.br/emissor/omni/api/invoices-download/sale/2000019450192484/pdf"
    );
    assert.strictEqual(
      invoiceDownloadUrl("2000019450192484", "xml"),
      "https://www.mercadolivre.com.br/emissor/omni/api/invoices-download/sale/2000019450192484/xml"
    );
  });

  test("saves the invoice as <orderId>.pdf", async () => {
    const pdfBytes = PDF("sample invoice content");
    const { fetched, fetchUrl } = fakeFetch({ [pdfUrl("12345")]: { status: 200, body: pdfBytes } });

    const res = await run([{ orderId: "12345", url: "https://example.com/order/12345" }], { fetchUrl });

    assert.strictEqual(res.downloaded, 1);
    assert.deepStrictEqual(fetched, [pdfUrl("12345")]);
    assert.deepStrictEqual(fs.readdirSync(tmpDir), ["12345.pdf"]);
    assert.deepStrictEqual(fs.readFileSync(path.join(tmpDir, "12345.pdf")), pdfBytes);
    assert.ok(lines.includes("  [12345] nota fiscal salva (pdf)"));
  });

  test("saves an XML invoice as <orderId>.xml", async () => {
    const { fetched, fetchUrl } = fakeFetch({ [xmlUrl("67890")]: { status: 200, body: XML } });

    const res = await run([{ orderId: "67890" }], { fetchUrl });

    assert.strictEqual(res.downloaded, 1);
    assert.deepStrictEqual(fetched, [pdfUrl("67890"), xmlUrl("67890")]);
    assert.deepStrictEqual(fs.readdirSync(tmpDir), ["67890.xml"]);
    assert.deepStrictEqual(fs.readFileSync(path.join(tmpDir, "67890.xml")), XML);
  });

  test("the file is named from its bytes, not from the endpoint or the content type", async () => {
    // The site serves the XML with `Content-Type: application/pdf`.
    const { fetched, fetchUrl } = fakeFetch({
      [pdfUrl("67891")]: { status: 200, body: XML, contentType: "application/pdf" }
    });

    const res = await run([{ orderId: "67891" }], { fetchUrl });

    assert.strictEqual(res.downloaded, 1);
    assert.deepStrictEqual(fetched, [pdfUrl("67891")]);
    assert.deepStrictEqual(fs.readdirSync(tmpDir), ["67891.xml"]);
  });

  test("a split-payment entry shares its order's file", async () => {
    const { fetched, fetchUrl } = fakeFetch({ [pdfUrl("99999")]: { status: 200, body: PDF() } });

    const res = await run(
      [
        { orderId: "99999", url: "https://example.com/order/99999" },
        { orderId: "99999-p2", url: "https://example.com/order/99999" }
      ],
      { fetchUrl }
    );

    assert.deepStrictEqual(fetched, [pdfUrl("99999")]);
    assert.strictEqual(res.downloaded, 1);
    assert.deepStrictEqual(fs.readdirSync(tmpDir), ["99999.pdf"]);
  });

  test("each cart item is fetched by its own order id, with or without a url", async () => {
    const shared = PDF("one NF-e for two items");
    const { fetched, fetchUrl } = fakeFetch({
      [pdfUrl("2000016732250838")]: { status: 200, body: shared },
      [pdfUrl("2000016732241318")]: { status: 200, body: shared },
      [pdfUrl("2000016732243174")]: { status: 200, body: PDF("243174") }
    });

    const res = await run(
      [
        { orderId: "2000016732250838", url: "https://example.com/pack?orderId=2000016732250838" },
        { orderId: "2000016732241318", url: "" },
        { orderId: "2000016732243174" }
      ],
      { fetchUrl }
    );

    assert.strictEqual(res.downloaded, 3);
    assert.deepStrictEqual(fetched, [
      pdfUrl("2000016732250838"),
      pdfUrl("2000016732241318"),
      pdfUrl("2000016732243174")
    ]);
    assert.deepStrictEqual(fs.readdirSync(tmpDir).sort(), [
      "2000016732241318.pdf",
      "2000016732243174.pdf",
      "2000016732250838.pdf"
    ]);
  });

  test("an order without an invoice is counted as missing", async () => {
    const { fetched, fetchUrl } = fakeFetch({
      [pdfUrl("11111")]: { status: 500, body: ERROR_JSON },
      [xmlUrl("11111")]: { status: 404, body: Buffer.from("") }
    });

    const res = await run([{ orderId: "11111" }], { fetchUrl });

    assert.strictEqual(res.missing, 1);
    assert.strictEqual(res.downloaded + res.failed + res.alreadyPresent, 0);
    assert.deepStrictEqual(fetched, [pdfUrl("11111"), xmlUrl("11111")]);
    assert.strictEqual(fs.readdirSync(tmpDir).length, 0);
    assert.ok(lines.includes("  [11111] sem nota fiscal"));
  });

  test("an error JSON with status 200 is also no invoice", async () => {
    const { fetchUrl } = fakeFetch({
      [pdfUrl("11112")]: { status: 200, body: ERROR_JSON },
      [xmlUrl("11112")]: { status: 200, body: Buffer.from(' \n{"error":"x"}') }
    });

    const res = await run([{ orderId: "11112" }], { fetchUrl });

    assert.strictEqual(res.missing, 1);
    assert.strictEqual(fs.readdirSync(tmpDir).length, 0);
  });

  test("a control that is not a link is reported as failed: no page control is read, a page instead of the file is failed", async () => {
    // The site's invoice control is a button behind a modal; the endpoint is fetched instead, so
    // no page is opened and nothing is clicked. What a click flow used to hide, an HTML page where
    // the file should be (the login page of an expired session), is failed with its reason.
    let pageOrClick = false;
    const { fetched, fetchUrl } = fakeFetch({ [pdfUrl("22222")]: { status: 200, body: LOGIN_HTML } });

    const res = await run([{ orderId: "22222", url: "https://example.com/order/22222" }], {
      fetchUrl,
      openPage: async () => {
        pageOrClick = true;
      },
      downloadFromModal: async () => {
        pageOrClick = true;
      }
    });

    assert.strictEqual(res.failed, 1);
    assert.strictEqual(pageOrClick, false);
    assert.deepStrictEqual(fetched, [pdfUrl("22222")]);
    assert.strictEqual(fs.readdirSync(tmpDir).length, 0);
    assert.ok(lines.includes(`  [22222] falha: conteúdo não é PDF ou XML (html, ${LOGIN_HTML.length} bytes)`));
  });

  test("content that is not a PDF or XML is not saved", async () => {
    const zipBytes = Buffer.from("PK\x03\x041234567890");
    const { fetchUrl } = fakeFetch({
      [pdfUrl("33331")]: { status: 200, body: LOGIN_HTML },
      [pdfUrl("33332")]: { status: 200, body: zipBytes },
      [pdfUrl("33333")]: { status: 500, body: ERROR_JSON },
      [xmlUrl("33333")]: { status: 200, body: Buffer.from("plain text") }
    });

    const res = await run([{ orderId: "33331" }, { orderId: "33332" }, { orderId: "33333" }], {
      fetchUrl
    });

    assert.strictEqual(res.failed, 3);
    assert.strictEqual(res.downloaded, 0);
    assert.strictEqual(fs.readdirSync(tmpDir).length, 0);
    assert.ok(lines.some((line) => line.includes("[33331]") && line.includes("html")));
    assert.ok(lines.some((line) => line.includes("[33332]") && line.includes("zip")));
    assert.ok(lines.some((line) => line.includes("[33333]") && line.includes("unknown")));
  });

  test("an error on one order does not stop the run", async () => {
    const { fetchUrl } = fakeFetch({
      [pdfUrl("44441")]: () => {
        throw new Error("Network timeout");
      },
      [pdfUrl("44442")]: { status: 200, body: PDF("ok") }
    });

    const res = await run([{ orderId: "44441" }, { orderId: "44442" }], { fetchUrl });

    assert.strictEqual(res.failed, 1);
    assert.strictEqual(res.downloaded, 1);
    assert.deepStrictEqual(fs.readdirSync(tmpDir), ["44442.pdf"]);
    assert.ok(lines.includes("  [44441] falha: Network timeout"));
  });

  test("an error on the xml attempt is failed, not missing", async () => {
    const { fetchUrl } = fakeFetch({
      [xmlUrl("44443")]: () => {
        throw new Error("Timeout 30000ms exceeded");
      }
    });

    const res = await run([{ orderId: "44443" }], { fetchUrl });

    assert.strictEqual(res.failed, 1);
    assert.ok(lines.includes("  [44443] falha: Timeout 30000ms exceeded"));
  });

  test("a save error on one order is failed and does not stop the run", async () => {
    const blocker = path.join(tmpDir, "not-a-directory");
    fs.writeFileSync(blocker, "");
    const { fetchUrl } = fakeFetch({
      [pdfUrl("33336")]: { status: 200, body: PDF() },
      [pdfUrl("33337")]: { status: 200, body: PDF() }
    });

    const res = await run([{ orderId: "33336" }, { orderId: "33337" }], { fetchUrl }, {
      outputDir: path.join(blocker, "notas")
    });

    assert.strictEqual(res.failed, 2);
    assert.strictEqual(res.downloaded, 0);
  });

  test("the invoice directory is created when first needed", async () => {
    const outputDir = path.join(tmpDir, "statements", "notas");
    const { fetchUrl } = fakeFetch({ [pdfUrl("33338")]: { status: 200, body: PDF() } });

    const res = await run([{ orderId: "33338" }], { fetchUrl }, { outputDir });

    assert.strictEqual(res.downloaded, 1);
    assert.deepStrictEqual(fs.readdirSync(outputDir), ["33338.pdf"]);
  });

  test("a run with no invoice to save creates no directory", async () => {
    const outputDir = path.join(tmpDir, "notas");
    const { fetchUrl } = fakeFetch();

    await run([{ orderId: "33339" }], { fetchUrl }, { outputDir });

    assert.strictEqual(fs.existsSync(outputDir), false);
  });

  test("an existing invoice is not downloaded again", async () => {
    fs.writeFileSync(path.join(tmpDir, "55551.pdf"), "%PDF-1.4 existing");
    fs.writeFileSync(path.join(tmpDir, "55552.xml"), "<nfeProc>existing</nfeProc>");
    fs.writeFileSync(path.join(tmpDir, "55553.pdf.part"), "incomplete part");
    const { fetched, fetchUrl } = fakeFetch({ [pdfUrl("55553")]: { status: 200, body: PDF("new") } });

    const res = await run([{ orderId: "55551" }, { orderId: "55552" }, { orderId: "55553" }], {
      fetchUrl
    });

    assert.strictEqual(res.alreadyPresent, 2);
    assert.strictEqual(res.downloaded, 1);
    assert.deepStrictEqual(fetched, [pdfUrl("55553")]);
    assert.deepStrictEqual(fs.readFileSync(path.join(tmpDir, "55553.pdf")), PDF("new"));
    assert.ok(lines.includes("  [55551] já existe"));
  });

  test("an unsafe order id touches no file", async () => {
    const { fetched, fetchUrl } = fakeFetch();

    const res = await run([{ orderId: "../x" }, { orderId: "" }], { fetchUrl });

    assert.deepStrictEqual(fetched, []);
    assert.strictEqual(res.failed, 2);
    assert.strictEqual(fs.readdirSync(tmpDir).length, 0);
    assert.ok(lines.includes("  [../x] falha: id do pedido inválido (../x)"));
  });

  test("every entry with an unusable id gets its own failed count", async () => {
    const res = await run(
      [{ orderId: "" }, {}, { orderId: "../x" }, { orderId: "../x" }, null],
      fakeFetch()
    );

    assert.strictEqual(res.failed, 5);
  });

  test("purchase keys drop the split-payment suffix and must be digits", () => {
    assert.strictEqual(normalizePurchaseKey("123-p2"), "123");
    assert.strictEqual(normalizePurchaseKey(" 123 "), "123");
    assert.strictEqual(normalizePurchaseKey(null), "");
    assert.strictEqual(isPurchaseKeyValid("123"), true);
    assert.strictEqual(isPurchaseKeyValid("../1"), false);
    assert.strictEqual(isPurchaseKeyValid(""), false);
  });

  test("classifies PDF, XML, HTML and error JSON bodies", () => {
    assert.strictEqual(classifyContent(Buffer.from("%PDF-1.4 header bytes and content")), "pdf");

    const bomXmlBuf = Buffer.concat([
      Buffer.from([0xef, 0xbb, 0xbf]),
      Buffer.from('<?xml version="1.0" encoding="UTF-8"?><nfeProc></nfeProc>')
    ]);
    assert.strictEqual(classifyContent(bomXmlBuf), "xml");
    assert.strictEqual(classifyContent(Buffer.from('<nfeProc versao="4.00"><NFe></NFe></nfeProc>')), "xml");
    assert.strictEqual(classifyContent(Buffer.from("<?xml version=\"1.0\"?><html></html>")), "html");
    assert.strictEqual(classifyContent(LOGIN_HTML), "html");
    assert.strictEqual(classifyContent(ERROR_JSON), "json");
    assert.strictEqual(classifyContent(Buffer.from("[]")), "json");
    assert.strictEqual(classifyContent(Buffer.from("PK\x03\x04abc")), "zip");
    assert.strictEqual(classifyContent(Buffer.from("")), null);
    assert.strictEqual(classifyContent(null), null);
    assert.strictEqual(classifyContent(Buffer.from("plain text")), "unknown");
  });

  test("waits between purchases that make requests, not for one already present", async () => {
    fs.writeFileSync(path.join(tmpDir, "2.pdf"), "%PDF-1.4 existing");
    const delayMs = 30;
    const requests = [];
    const fetchUrl = async (url) => {
      requests.push({ url, at: Date.now() });
      return { status: 200, body: PDF() };
    };

    await run([{ orderId: "1" }, { orderId: "2" }, { orderId: "3" }], { fetchUrl }, { delayMs });

    assert.deepStrictEqual(
      requests.map(({ url }) => url),
      [pdfUrl("1"), pdfUrl("3")]
    );
    assert.ok(requests[1].at - requests[0].at >= delayMs - 5);
  });

  test("the summary line lists the four counts", async () => {
    assert.strictEqual(
      formatSummary({ downloaded: 12, alreadyPresent: 3, missing: 590, failed: 0 }),
      "Notas fiscais: 12 baixadas, 3 já existentes, 590 sem nota, 0 com falha"
    );
    assert.strictEqual(formatSummary(), "Notas fiscais: 0 baixadas, 0 já existentes, 0 sem nota, 0 com falha");

    fs.writeFileSync(path.join(tmpDir, "2.pdf"), "%PDF-1.4 existing");
    const { fetchUrl } = fakeFetch({
      [pdfUrl("1")]: { status: 200, body: PDF("new") },
      [pdfUrl("4")]: { status: 200, body: LOGIN_HTML }
    });

    const res = await run(
      [
        { orderId: "1" },
        { orderId: "1-p2" },
        { orderId: "2" },
        { orderId: "3" },
        { orderId: "4" },
        { orderId: "../5" }
      ],
      { fetchUrl }
    );

    assert.deepStrictEqual(
      { downloaded: res.downloaded, alreadyPresent: res.alreadyPresent, missing: res.missing, failed: res.failed },
      { downloaded: 1, alreadyPresent: 1, missing: 1, failed: 2 }
    );
    // Five purchases: "1" and "1-p2" are one purchase.
    assert.strictEqual(res.downloaded + res.alreadyPresent + res.missing + res.failed, 5);
    assert.strictEqual(res.summary, "Notas fiscais: 1 baixadas, 1 já existentes, 1 sem nota, 2 com falha");
    assert.strictEqual(lines.at(-1), res.summary);
    assert.strictEqual(lines.filter((line) => line.startsWith("Notas fiscais:")).length, 1);
  });
});
