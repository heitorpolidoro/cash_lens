// Sticky-bottom scroll hook for streaming log containers (CL-123).
//
// Keeps the element scrolled to its last line while the user is at the end.
// Once the user scrolls up to read earlier lines, new children leave scrollTop
// untouched and an optional jump button (named by `data-scroll-button`) is
// shown; scrolling back to the end or clicking the button resumes following.

const DEFAULT_TOLERANCE = 24;

export function isAtBottom(el, tolerance = DEFAULT_TOLERANCE) {
  return el.scrollHeight - el.scrollTop - el.clientHeight <= tolerance;
}

export const StickToBottom = {
  mounted() {
    this.following = true;
    this.button = this.findButton();

    this.onScroll = () => {
      this.following = isAtBottom(this.el);
      this.syncButton();
    };

    this.onButtonClick = () => {
      this.following = true;
      this.scrollToBottom();
      this.syncButton();
    };

    this.el.addEventListener("scroll", this.onScroll, {passive: true});
    if (this.button) {
      this.button.addEventListener("click", this.onButtonClick);
    }

    const Observer =
      this.el.ownerDocument?.defaultView?.MutationObserver || globalThis.MutationObserver;

    if (Observer) {
      this.observer = new Observer(() => this.onContentChange());
      this.observer.observe(this.el, {childList: true});
    }

    this.scrollToBottom();
    this.syncButton();
  },

  updated() {
    this.onContentChange();
  },

  destroyed() {
    this.el.removeEventListener("scroll", this.onScroll);
    if (this.button && this.onButtonClick) {
      this.button.removeEventListener("click", this.onButtonClick);
    }
    if (this.observer) {
      this.observer.disconnect();
    }
  },

  onContentChange() {
    if (this.following) {
      this.scrollToBottom();
    }
    this.syncButton();
  },

  scrollToBottom() {
    this.el.scrollTop = Math.max(0, this.el.scrollHeight - this.el.clientHeight);
  },

  findButton() {
    const id = this.el.getAttribute?.("data-scroll-button");
    if (!id) return null;
    const doc = this.el.ownerDocument || (typeof document !== "undefined" ? document : null);
    return doc?.getElementById?.(id) || null;
  },

  syncButton() {
    if (this.button) {
      this.button.hidden = this.following;
    }
  }
};
