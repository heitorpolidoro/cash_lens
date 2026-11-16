// Browser action used by the Mercado Livre invoice download.
// It takes Playwright's BrowserContext; mercado_livre_invoices.js decides what gets saved.
const REQUEST_TIMEOUT_MS = 30000;

function createInvoiceActions(context) {
  return {
    // A GET through the context's request API sends the logged-in session's cookies, with no tab
    // and no click. An error status is returned, not thrown: the caller reads it as "no invoice".
    fetchUrl: async (url) => {
      const response = await context.request.get(url, {
        timeout: REQUEST_TIMEOUT_MS,
        failOnStatusCode: false
      });
      return { status: response.status(), body: await response.body() };
    }
  };
}

module.exports = { createInvoiceActions, REQUEST_TIMEOUT_MS };
