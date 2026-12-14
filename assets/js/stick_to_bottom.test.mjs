import {test} from "node:test";
import assert from "node:assert/strict";
import {isAtBottom, StickToBottom} from "./stick_to_bottom.js";

test("isAtBottom returns true when at the exact bottom or within default tolerance", () => {
  assert.equal(isAtBottom({scrollHeight: 500, clientHeight: 200, scrollTop: 300}), true);
  assert.equal(isAtBottom({scrollHeight: 500, clientHeight: 200, scrollTop: 280}), true);
  assert.equal(isAtBottom({scrollHeight: 500, clientHeight: 200, scrollTop: 276}), true);
});

test("isAtBottom returns false when scrolled past the tolerance", () => {
  assert.equal(isAtBottom({scrollHeight: 500, clientHeight: 200, scrollTop: 275}), false);
  assert.equal(isAtBottom({scrollHeight: 500, clientHeight: 200, scrollTop: 0}), false);
});

test("isAtBottom returns true when content does not overflow", () => {
  assert.equal(isAtBottom({scrollHeight: 100, clientHeight: 200, scrollTop: 0}), true);
  assert.equal(isAtBottom({scrollHeight: 200, clientHeight: 200, scrollTop: 0}), true);
});

test("isAtBottom respects a custom tolerance", () => {
  assert.equal(isAtBottom({scrollHeight: 500, clientHeight: 200, scrollTop: 295}, 10), true);
  assert.equal(isAtBottom({scrollHeight: 500, clientHeight: 200, scrollTop: 289}, 10), false);
});

function fakeEventTarget() {
  const listeners = {};
  return {
    listeners,
    addEventListener(name, fn) {
      listeners[name] = fn;
    },
    removeEventListener(name, fn) {
      if (listeners[name] === fn) delete listeners[name];
    },
    fire(name) {
      listeners[name]?.();
    }
  };
}

function createFakeObserverClass() {
  const instances = [];

  class FakeMutationObserver {
    constructor(callback) {
      this.callback = callback;
      this.observed = null;
      this.disconnected = false;
      instances.push(this);
    }

    observe(target, options) {
      this.observed = {target, options};
    }

    disconnect() {
      this.disconnected = true;
    }

    trigger(records = [{type: "childList"}]) {
      if (!this.disconnected) this.callback(records, this);
    }
  }

  return {FakeMutationObserver, instances};
}

function mountHook({
  scrollHeight = 200,
  clientHeight = 200,
  scrollTop = 0,
  withButton = true
} = {}) {
  const {FakeMutationObserver, instances} = createFakeObserverClass();
  const button = withButton
    ? Object.assign(fakeEventTarget(), {id: "ml-scroll-to-end", hidden: true})
    : null;

  const el = Object.assign(fakeEventTarget(), {
    scrollHeight,
    clientHeight,
    scrollTop,
    attributes: withButton ? {"data-scroll-button": "ml-scroll-to-end"} : {},
    getAttribute(name) {
      return this.attributes[name] ?? null;
    },
    ownerDocument: {
      getElementById(id) {
        return button && button.id === id ? button : null;
      },
      defaultView: {
        MutationObserver: FakeMutationObserver
      }
    }
  });

  const hook = Object.assign(Object.create(StickToBottom), {el});
  hook.mounted();

  return {hook, el, button, observer: instances[0]};
}

test("mounted on an already-filled element scrolls to the end and hides the button", () => {
  const {el, button} = mountHook({scrollHeight: 800, clientHeight: 224, scrollTop: 0});

  assert.equal(el.scrollTop, 576);
  assert.equal(button.hidden, true);
});

test("content growing while following scrolls to scrollHeight - clientHeight", () => {
  const {el, button, observer} = mountHook({scrollHeight: 400, clientHeight: 200, scrollTop: 0});

  assert.equal(el.scrollTop, 200);
  assert.deepEqual(observer.observed, {target: el, options: {childList: true}});

  // Simulate a large burst of lines arriving at once (growth >> 24px tolerance).
  el.scrollHeight = 950;
  observer.trigger();

  assert.equal(el.scrollTop, 750);
  assert.equal(button.hidden, true);
});

test("updated while following keeps the element scrolled to the end", () => {
  const {hook, el, button} = mountHook({scrollHeight: 400, clientHeight: 200, scrollTop: 0});

  el.scrollHeight = 620;
  hook.updated();

  assert.equal(el.scrollTop, 420);
  assert.equal(button.hidden, true);
});

test("scrolling up stops following, keeps scrollTop on new lines, and shows the jump button", () => {
  const {hook, el, button, observer} = mountHook({scrollHeight: 600, clientHeight: 200});

  // User scrolls up to read earlier lines.
  el.scrollTop = 100;
  el.fire("scroll");

  assert.equal(button.hidden, false);

  // New lines arrive via stream mutation.
  el.scrollHeight = 900;
  observer.trigger();

  assert.equal(el.scrollTop, 100);
  assert.equal(button.hidden, false);

  // Even if a LiveView patch resets the hidden attribute, updated() restores it.
  button.hidden = true;
  hook.updated();

  assert.equal(el.scrollTop, 100);
  assert.equal(button.hidden, false);
});

test("scrolling back to the end hides the button and resumes following", () => {
  const {el, button, observer} = mountHook({scrollHeight: 600, clientHeight: 200});

  el.scrollTop = 100;
  el.fire("scroll");
  assert.equal(button.hidden, false);

  // User scrolls back within tolerance of the bottom.
  el.scrollTop = 390;
  el.fire("scroll");
  assert.equal(button.hidden, true);

  // Subsequent new lines follow automatically again.
  el.scrollHeight = 850;
  observer.trigger();
  assert.equal(el.scrollTop, 650);
  assert.equal(button.hidden, true);
});

test("clicking the jump button scrolls to the end, hides it, and resumes following", () => {
  const {el, button, observer} = mountHook({scrollHeight: 600, clientHeight: 200});

  el.scrollTop = 50;
  el.fire("scroll");
  assert.equal(button.hidden, false);

  el.scrollHeight = 900;
  observer.trigger();
  assert.equal(el.scrollTop, 50);

  button.fire("click");
  assert.equal(el.scrollTop, 700);
  assert.equal(button.hidden, true);

  el.scrollHeight = 1100;
  observer.trigger();
  assert.equal(el.scrollTop, 900);
  assert.equal(button.hidden, true);
});

test("works without a jump button configured", () => {
  const {el, observer} = mountHook({scrollHeight: 500, clientHeight: 200, withButton: false});

  assert.equal(el.scrollTop, 300);

  el.scrollTop = 40;
  el.fire("scroll");
  el.scrollHeight = 700;
  observer.trigger();
  assert.equal(el.scrollTop, 40);
});

test("destroyed removes all listeners and disconnects the observer", () => {
  const {hook, el, button, observer} = mountHook({scrollHeight: 500, clientHeight: 200});

  hook.destroyed();

  assert.equal(el.listeners.scroll, undefined);
  assert.equal(button.listeners.click, undefined);
  assert.equal(observer.disconnected, true);
});
