const { test, describe } = require("node:test");
const assert = require("node:assert");

const { createInvoiceActions, REQUEST_TIMEOUT_MS } = require("./mercado_livre_invoice_actions");

// A stand-in for Playwright's BrowserContext: its `request` sends the context's cookies.
function fakeContext(answer) {
  const requested = [];
  return {
    requested,
    request: {
      get: async (url, options) => {
        requested.push({ url, options });
        return answer(url);
      }
    }
  };
}

describe("createInvoiceActions", () => {
  test("fetchUrl GETs the url through the browser context and returns its status and bytes", async () => {
    const body = Buffer.from("%PDF-1.4 x");
    const context = fakeContext(() => ({ status: () => 200, body: async () => body }));

    const result = await createInvoiceActions(context).fetchUrl("https://example.com/nf/pdf");

    assert.deepStrictEqual(result, { status: 200, body });
    assert.deepStrictEqual(context.requested, [
      {
        url: "https://example.com/nf/pdf",
        options: { timeout: REQUEST_TIMEOUT_MS, failOnStatusCode: false }
      }
    ]);
  });

  test("fetchUrl returns an error status instead of throwing", async () => {
    const body = Buffer.from('{"error":"Error downloading invoice file"}');
    const context = fakeContext(() => ({ status: () => 500, body: async () => body }));

    assert.deepStrictEqual(await createInvoiceActions(context).fetchUrl("https://example.com/x"), {
      status: 500,
      body
    });
  });

  test("fetchUrl lets a request error propagate", async () => {
    const context = fakeContext(() => {
      throw new Error("Timeout 30000ms exceeded");
    });

    await assert.rejects(createInvoiceActions(context).fetchUrl("https://example.com/x"), {
      message: "Timeout 30000ms exceeded"
    });
  });

  test("offers no page or click action", () => {
    assert.deepStrictEqual(Object.keys(createInvoiceActions(fakeContext(() => null))), ["fetchUrl"]);
  });
});
