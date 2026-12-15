import {test} from "node:test";
import assert from "node:assert/strict";
import {formatCents, MoneyMask} from "./money_mask.js";

test("digits are read as cents", () => {
  assert.equal(formatCents("12345"), "123,45");
  assert.equal(formatCents("5"), "0,05");
  assert.equal(formatCents("50"), "0,50");
});

test("integer part is grouped in thousands", () => {
  assert.equal(formatCents("123456"), "1.234,56");
  assert.equal(formatCents("123456789"), "1.234.567,89");
});

test("backspace on 123,45 reformats the remaining digits", () => {
  assert.equal(formatCents("123,4"), "12,34");
});

test("non-digit characters are discarded", () => {
  assert.equal(formatCents("12a3b45"), "123,45");
  assert.equal(formatCents("R$ 1.234,56"), "1.234,56");
});

test("a minus keeps the amount negative", () => {
  assert.equal(formatCents("-12345"), "-123,45");
  assert.equal(formatCents("-1.234,56"), "-1.234,56");
  assert.equal(formatCents("-"), "-");
});

test("a plus typed after a minus makes the amount positive", () => {
  assert.equal(formatCents("-123,45+"), "123,45");
  assert.equal(formatCents("+-123,45"), "-123,45");
});

test("empty and zero values", () => {
  assert.equal(formatCents(""), "");
  assert.equal(formatCents("abc"), "");
  assert.equal(formatCents("000"), "0,00");
  assert.equal(formatCents("0"), "0,00");
  assert.equal(formatCents("-0"), "-0,00");
  assert.equal(formatCents("00123"), "1,23");
});

test("caps at 13 digits, ignoring extra ones", () => {
  assert.equal(formatCents("12345678901234"), "12.345.678.901,23");
});

test("never goes through floating point", () => {
  assert.equal(formatCents("9999999999999"), "99.999.999.999,99");
});

test("unsigned mode discards every sign", () => {
  assert.equal(formatCents("-12345", {unsigned: true}), "123,45");
  assert.equal(formatCents("+-5", {unsigned: true}), "0,05");
  assert.equal(formatCents("-", {unsigned: true}), "");
  assert.equal(formatCents("-1.234,56", {unsigned: true}), "1.234,56");
});

test("signed mode stays the default", () => {
  assert.equal(formatCents("-12345", {}), "-123,45");
  assert.equal(formatCents("-12345", {unsigned: false}), "-123,45");
});

// Minimal stand-in for an <input> element.
function fakeInput(value, dataset = {}) {
  const listeners = {};
  return {
    value,
    dataset,
    selection: null,
    addEventListener(name, fn) {
      listeners[name] = fn;
    },
    removeEventListener(name, fn) {
      if (listeners[name] === fn) delete listeners[name];
    },
    setSelectionRange(start, end) {
      this.selection = [start, end];
    },
    fire(name) {
      listeners[name]?.();
    },
    listeners
  };
}

test("hook formats the value on mount", () => {
  const el = fakeInput("-1.234,56");
  const hook = Object.assign(Object.create(MoneyMask), {el});
  hook.mounted();
  assert.equal(el.value, "-1.234,56");
});

test("hook reformats on input and puts the caret at the end", () => {
  const el = fakeInput("");
  const hook = Object.assign(Object.create(MoneyMask), {el});
  hook.mounted();
  el.value = "12345";
  el.fire("input");
  assert.equal(el.value, "123,45");
  assert.deepEqual(el.selection, [6, 6]);
});

test("hook honours data-unsigned on its element", () => {
  const el = fakeInput("-1.234,56", {unsigned: ""});
  const hook = Object.assign(Object.create(MoneyMask), {el});
  hook.mounted();
  assert.equal(el.value, "1.234,56");
  el.value = "-12345";
  el.fire("input");
  assert.equal(el.value, "123,45");
});

test("hook without data-unsigned keeps the sign", () => {
  const el = fakeInput("-12345", {});
  const hook = Object.assign(Object.create(MoneyMask), {el});
  hook.mounted();
  assert.equal(el.value, "-123,45");
});

test("hook removes its listener when destroyed", () => {
  const el = fakeInput("");
  const hook = Object.assign(Object.create(MoneyMask), {el});
  hook.mounted();
  hook.destroyed();
  assert.equal(el.listeners.input, undefined);
});
