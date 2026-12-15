// Cents mask for pt-BR money inputs (CL-94, CL-114).
//
// An input carrying `data-unsigned` is masked without a sign (CL-114).
//
// The user types only digits; they are read as cents and shown formatted
// ("12345" -> "123,45", "123456" -> "1.234,56"). A "-" makes the amount
// negative (an expense) and a "+" typed after it makes it positive again.
// Everything is done on strings so no amount is ever rounded by floating point.

const MAX_DIGITS = 13;

function groupThousands(integer) {
  return integer.replace(/\B(?=(\d{3})+(?!\d))/g, ".");
}

// With `{unsigned: true}` every "-"/"+" is discarded (CL-114): the field's
// meaning comes from elsewhere, so it never shows a sign ("-12345" -> "123,45").
export function formatCents(raw, {unsigned = false} = {}) {
  const value = String(raw ?? "");
  const lastMinus = value.lastIndexOf("-");
  const negative = !unsigned && lastMinus !== -1 && lastMinus > value.lastIndexOf("+");
  const sign = negative ? "-" : "";
  const allDigits = value.replace(/\D/g, "");

  if (allDigits === "") return sign;

  const digits = allDigits.replace(/^0+/, "").slice(0, MAX_DIGITS).padStart(3, "0");
  const integer = digits.slice(0, -2).replace(/^0+(?=\d)/, "");
  const cents = digits.slice(-2);

  return `${sign}${groupThousands(integer)},${cents}`;
}

export const MoneyMask = {
  mounted() {
    // Listening on the input itself runs before LiveView's form-level
    // phx-change handler, so the server always receives the masked string.
    this.onInput = () => {
      this.apply();
      // Only on input (the field is focused): moving the caret of an
      // unfocused field can steal focus in some browsers.
      const end = this.el.value.length;
      this.el.setSelectionRange(end, end);
    };
    this.el.addEventListener("input", this.onInput);
    this.apply();
  },

  apply() {
    const unsigned = this.el.dataset?.unsigned !== undefined;
    const formatted = formatCents(this.el.value, {unsigned});
    if (this.el.value !== formatted) this.el.value = formatted;
  },

  destroyed() {
    this.el.removeEventListener("input", this.onInput);
  }
};
