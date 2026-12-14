import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/cash_lens"
import Chart from 'chart.js/auto';
import DOMPurify from 'dompurify';
import flatpickr from 'flatpickr';
import {MoneyMask} from "./money_mask.js"
import {StickToBottom} from "./stick_to_bottom.js"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longTimeout: 60000,
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {
    ...colocatedHooks,
    MoneyMask,
    StickToBottom,
    // The collapsed sidebar is a class on <html>, written by the root layout
    // before the body paints and never touched by a patch. This hook owns the
    // two things that DO live inside the patched DOM: the click, and the
    // button's own label and `aria-expanded`. `updated` re-asserts them,
    // because every patch restores the attributes the server rendered -- which
    // always say "expanded", the server having no idea what this browser chose.
    SidebarToggle: {
      mounted() {
        this.sync();

        this.onClick = () => {
          const collapsed = !this.collapsed();

          try {
            localStorage.setItem("sidebar-collapsed", String(collapsed));
          } catch (_) {
            /* Storage blocked: the choice still applies, just not next load. */
          }

          document.documentElement.classList.toggle("sidebar-collapsed", collapsed);
          this.sync();
        };

        this.el.addEventListener("click", this.onClick);
      },

      updated() {
        this.sync();
      },

      destroyed() {
        this.el.removeEventListener("click", this.onClick);
      },

      collapsed() {
        return document.documentElement.classList.contains("sidebar-collapsed");
      },

      sync() {
        const collapsed = this.collapsed();
        const label = collapsed ? "Expandir menu" : "Recolher menu";

        this.el.setAttribute("title", label);
        this.el.setAttribute("aria-label", label);
        this.el.setAttribute("aria-expanded", collapsed ? "false" : "true");
      }
    },
    // The financial assistant panel (CL-72), a sticky LiveView. The server owns
    // the conversation; this hook owns what only the browser knows:
    //   - the screen location, sent with every question (the sticky LiveView
    //     gets no handle_params from the screen it sits on);
    //   - the conversation id and open state across full page loads, kept in
    //     localStorage and sent back with "restore" when the panel mounts;
    //   - Enter to send (Shift+Enter breaks a line) and scrolling to the
    //     newest message.
    AssistantPanel: {
      mounted() {
        this.form = () => this.el.querySelector("#assistant-form");
        this.input = () => this.el.querySelector("[data-assistant-input]");

        this.onSubmit = (event) => {
          const location = event.target.querySelector("[data-assistant-location]");
          if (location) location.value = window.location.pathname + window.location.search;
        };

        this.onKeyDown = (event) => {
          if (!event.target.matches("[data-assistant-input]")) return;
          if (event.key !== "Enter" || event.shiftKey || event.isComposing) return;

          event.preventDefault();
          const form = this.form();
          const button = form && form.querySelector("button[type='submit']");
          // While a reply is pending the send button is disabled: keep the text.
          if (!form || (button && button.disabled)) return;
          form.requestSubmit();
        };

        // Capture phase: runs before LiveView serializes the form.
        this.el.addEventListener("submit", this.onSubmit, true);
        this.el.addEventListener("keydown", this.onKeyDown);

        this.handleEvent("assistant:sent", () => {
          const input = this.input();
          if (input) input.value = "";
        });

        this.handleEvent("assistant:forget", () => this.store(this.conversationKey, null));

        this.pushEvent("restore", {
          conversation_id: this.load(this.conversationKey),
          open: this.load(this.openKey) === "true"
        });

        this.scrollToBottom();
      },

      updated() {
        this.store(this.conversationKey, this.el.dataset.conversationId || null);
        this.store(this.openKey, this.el.dataset.open === "true" ? "true" : null);
        this.scrollToBottom();
      },

      destroyed() {
        this.el.removeEventListener("submit", this.onSubmit, true);
        this.el.removeEventListener("keydown", this.onKeyDown);
      },

      conversationKey: "cashlens.assistant.conversation",
      openKey: "cashlens.assistant.open",

      load(key) {
        try {
          return localStorage.getItem(key);
        } catch (_) {
          return null; /* Storage blocked: every load starts a fresh panel. */
        }
      },

      store(key, value) {
        try {
          if (value === null) localStorage.removeItem(key);
          else localStorage.setItem(key, value);
        } catch (_) {
          /* Storage blocked: the panel still works, it just won't survive a reload. */
        }
      },

      scrollToBottom() {
        const history = this.el.querySelector("[data-assistant-history]");
        if (history) history.scrollTop = history.scrollHeight;
      }
    },
    // Enter fires a modal's primary action, mirroring Escape closing it.
    //
    // The target button opts in with `data-modal-default`; it is never inferred
    // from a class. Several modals carry `btn-primary` on inline row actions
    // that are not the modal's primary action at all, and destructive
    // confirmations are deliberately left unmarked so a stray Enter cannot
    // delete anything.
    ModalEnter: {
      mounted() {
        this.onKeyDown = (event) => {
          if (event.key !== "Enter" || event.isComposing) return;
          if (!this.el.classList.contains("modal-open")) return;

          // Enter keeps inserting a newline in free text; only the explicit
          // Cmd/Ctrl+Enter reaches the primary action from there.
          const target = event.target;
          const inFreeText =
            target instanceof Element &&
            (target.closest("textarea") || target.closest("[contenteditable='true']"));
          const withModifier = event.metaKey || event.ctrlKey;

          if (inFreeText && !withModifier) return;
          if (event.altKey || event.shiftKey) return;

          const button = this.el.querySelector("[data-modal-default]");
          if (!button) return;
          if (button.disabled || button.getAttribute("aria-disabled") === "true") return;

          event.preventDefault();
          button.click();
        };

        // One listener, on window: a single keydown bubbling to both the modal
        // and window would otherwise click the button twice. Listening on
        // window alone also catches Enter while nothing inside the modal holds
        // focus, which is the state a freshly opened modal is in.
        window.addEventListener("keydown", this.onKeyDown);
      },
      destroyed() {
        window.removeEventListener("keydown", this.onKeyDown);
      }
    },
    ForecastChart: {
      mounted() {
        this.initChart();
      },
      updated() {
        this.initChart();
      },
      destroyed() {
        if (this.chart) this.chart.destroy();
      },
      initChart() {
        const rawPoints = this.el.getAttribute("data-points");
        if (!rawPoints) return;
        const points = JSON.parse(rawPoints);

        if (this.chart) {
          this.chart.destroy();
        }

        // A daily series over 12 months is ~366 points, so a label per point
        // would repeat each month 30 times; the axis is thinned by
        // maxTicksLimit below and reads day/month.
        const dates = points.map(p => new Date(p.date + "T00:00:00"));
        const labels = dates.map(d =>
          d.toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit" })
        );
        const fullDates = dates.map(d =>
          d.toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit", year: "numeric" })
        );
        const balances = points.map(p => Number(p.balance));

        // Vertical rules on the two days worth naming: where the balance first
        // reaches zero, and — when it never does — where it comes closest. Both
        // dates come from the server, so a rule and the bankruptcy card beside
        // it can never disagree about them.
        const ruleAt = (id, date, color, label) => {
          const index = date ? points.findIndex(p => p.date === date) : -1;

          return {
            id,
            afterDatasetsDraw(chart) {
              if (index < 0) return;
              const x = chart.scales.x.getPixelForValue(index);
              const {top, bottom} = chart.chartArea;
              const c = chart.ctx;

              c.save();
              c.beginPath();
              c.setLineDash([5, 4]);
              c.lineWidth = 2;
              c.strokeStyle = color;
              c.moveTo(x, top);
              c.lineTo(x, bottom);
              c.stroke();

              c.setLineDash([]);
              c.fillStyle = color;
              c.font = 'bold 10px sans-serif';
              c.textBaseline = 'top';
              // Flip the label to the left of the rule when it would overflow.
              const width = c.measureText(label).width;
              const overflows = x + width + 6 > chart.chartArea.right;
              c.textAlign = overflows ? 'right' : 'left';
              c.fillText(label, overflows ? x - 6 : x + 6, top + 2);
              c.restore();
            }
          };
        };

        const zeroLinePlugin = ruleAt(
          'zeroLine',
          this.el.getAttribute("data-zero-date"),
          'rgb(239, 68, 68)',
          'Saldo zera'
        );

        const troughLinePlugin = ruleAt(
          'troughLine',
          this.el.getAttribute("data-trough-date"),
          'rgb(249, 115, 22)',
          'Menor saldo'
        );

        const ctx = this.el.getContext("2d");
        this.chart = new Chart(ctx, {
          type: 'line',
          plugins: [zeroLinePlugin, troughLinePlugin],
          data: {
            labels,
            datasets: [{
              label: 'Saldo Projetado',
              data: balances,
              borderColor: 'rgb(59, 130, 246)',
              backgroundColor: 'rgba(59, 130, 246, 0.05)',
              borderWidth: 3,
              fill: true,
              tension: 0.2,
              // 366 visible dots merge into a solid band; the point only
              // appears under the cursor.
              pointRadius: 0,
              pointHoverRadius: 5,
              pointBackgroundColor: balances.map(b => b < 0 ? 'rgb(239, 68, 68)' : 'rgb(59, 130, 246)'),
              pointBorderColor: '#fff',
              pointBorderWidth: 1,
              segment: {
                borderColor: ctx => {
                  const y0 = ctx.p0.parsed.y;
                  const y1 = ctx.p1.parsed.y;
                  return (y0 < 0 || y1 < 0) ? 'rgb(239, 68, 68)' : 'rgb(59, 130, 246)';
                }
              }
            }]
          },
          options: {
            responsive: true,
            maintainAspectRatio: false,
            interaction: { mode: 'index', intersect: false },
            plugins: {
              legend: { display: false },
              tooltip: {
                callbacks: {
                  title: items => (items.length ? fullDates[items[0].dataIndex] : ''),
                  label: function(context) {
                    let label = context.dataset.label || '';
                    if (label) label += ': ';
                    if (context.parsed.y !== null) {
                      label += new Intl.NumberFormat('pt-BR', { style: 'currency', currency: 'BRL' }).format(context.parsed.y);
                    }
                    return label;
                  }
                }
              }
            },
            scales: {
              x: {
                grid: { display: false },
                ticks: {
                  maxTicksLimit: 12,
                  font: { size: 10 }
                }
              },
              y: {
                // The zero line is the whole point of the chart: it is where
                // the curve turns red and the bankruptcy date is read off.
                grid: {
                  color: ctx => (ctx.tick.value === 0 ? 'rgba(239, 68, 68, 0.5)' : 'rgba(0,0,0,0.05)'),
                  lineWidth: ctx => (ctx.tick.value === 0 ? 2 : 1)
                },
                ticks: {
                  callback: function(value) {
                    return new Intl.NumberFormat('pt-BR', { style: 'currency', currency: 'BRL', maximumSignificantDigits: 3 }).format(value);
                  },
                  font: { size: 10 }
                }
              }
            }
          }
        });
      }
    },
    DirectoryUpload: {
      mounted() {
        this.el.addEventListener("change", e => {
          const liveInput = document.querySelector('input[data-phx-hook="Phoenix.LiveFileUpload"]');
          if (!liveInput) return;
          const dt = new DataTransfer();
          Array.from(e.target.files).forEach(file => {
            if (file.name.toLowerCase().endsWith('.csv')) { dt.items.add(file); }
          });
          liveInput.files = dt.files;
          liveInput.dispatchEvent(new Event('change', {bubbles: true}));
        });
      }
    },
    InfiniteScroll: {
      mounted() {
        this.observer = new IntersectionObserver(entries => {
          const entry = entries[0];
          if (entry.isIntersecting) { this.pushEvent("load-more"); }
        });
        this.observer.observe(this.el);
      },
      destroyed() { if (this.observer) this.observer.disconnect(); }
    },
    SharedCategoryPicker: {
      mounted() {
        this.activeTransactionId = null;
        this.activeTrigger = null;
        this.categories = this.parseCategories();

        const searchInput = this.searchInput();
        const list = this.optionsList();

        this.onSearchInput = (e) => {
          this.renderOptions(e.target.value);
          this.positionPicker();
        };

        this.onListClick = (e) => {
          if (e.target.closest(".new-option")) {
            if (this.activeTransactionId) {
              const txId = this.activeTransactionId;
              const input = this.searchInput();
              const name = input ? input.value || "" : "";
              this.hide();
              this.pushEvent("open_quick_category", { id: txId, name });
            }
            return;
          }

          const optBtn = e.target.closest("button[data-cat-id]");
          if (optBtn && this.activeTransactionId) {
            const txId = this.activeTransactionId;
            const categoryId = optBtn.dataset.catId;
            this.hide();
            this.pushEvent("update_category", {
              transaction_id: txId,
              category_id: categoryId
            });
          }
        };

        this.onDocumentClick = (e) => {
          const trigger = e.target.closest("[data-category-trigger]");
          if (trigger) {
            this.openForTrigger(trigger);
            return;
          }

          if (
            !this.el.classList.contains("hidden") &&
            !this.el.contains(e.target) &&
            (!this.activeTrigger || !this.activeTrigger.contains(e.target))
          ) {
            this.hide();
          }
        };

        this.onDocumentKeyDown = (e) => {
          if (e.key === "Escape" && !this.el.classList.contains("hidden")) {
            this.hide();
          }
        };

        this.onViewportChange = () => this.positionPicker();

        if (searchInput) searchInput.addEventListener("input", this.onSearchInput);
        if (list) list.addEventListener("click", this.onListClick);
        document.addEventListener("click", this.onDocumentClick);
        document.addEventListener("keydown", this.onDocumentKeyDown);
        window.addEventListener("scroll", this.onViewportChange, true);
        window.addEventListener("resize", this.onViewportChange);

        this.renderOptions("");
      },
      updated() {
        this.categories = this.parseCategories();
        const input = this.searchInput();
        this.renderOptions(input ? input.value : "");
      },
      destroyed() {
        const searchInput = this.searchInput();
        const list = this.optionsList();
        if (searchInput && this.onSearchInput) {
          searchInput.removeEventListener("input", this.onSearchInput);
        }
        if (list && this.onListClick) {
          list.removeEventListener("click", this.onListClick);
        }
        if (this.onDocumentClick) {
          document.removeEventListener("click", this.onDocumentClick);
        }
        if (this.onDocumentKeyDown) {
          document.removeEventListener("keydown", this.onDocumentKeyDown);
        }
        if (this.onViewportChange) {
          window.removeEventListener("scroll", this.onViewportChange, true);
          window.removeEventListener("resize", this.onViewportChange);
        }
      },
      searchInput() {
        return this.el.querySelector("#category-search-input");
      },
      optionsList() {
        return this.el.querySelector("#category-options-list");
      },
      parseCategories() {
        try {
          return JSON.parse(this.el.getAttribute("data-categories") || "[]");
        } catch (_) {
          return [];
        }
      },
      normalize(str) {
        return (str || "")
          .normalize("NFD")
          .replace(/[\u0300-\u036f]/g, "")
          .toLowerCase();
      },
      openForTrigger(trigger) {
        this.activeTrigger = trigger;
        this.activeTransactionId = trigger.getAttribute("data-transaction-id");
        const input = this.searchInput();
        if (input) input.value = "";
        this.renderOptions("");
        this.el.classList.remove("hidden");
        this.positionPicker();
        if (input) input.focus();
      },
      hide() {
        this.el.classList.add("hidden");
        this.activeTransactionId = null;
        this.activeTrigger = null;
        const input = this.searchInput();
        if (input) input.value = "";
      },
      positionPicker() {
        if (!this.activeTrigger || this.el.classList.contains("hidden")) return;
        const rect = this.activeTrigger.getBoundingClientRect();
        this.el.style.top = `${rect.bottom + 4}px`;
        this.el.style.left = `${rect.left}px`;
        this.el.style.width = `${rect.width}px`;
        this.el.style.minWidth = "250px";
      },
      renderOptions(filter = "") {
        const list = this.optionsList();
        if (!list) return;

        const newOpt = list.querySelector(".new-option");
        list.innerHTML = "";
        if (newOpt) {
          const trimmed = filter.trim();
          const span = newOpt.querySelector("span");
          if (span) {
            span.textContent = trimmed ? `+ Criar "${trimmed}"` : "+ Nova Categoria";
          }
          list.appendChild(newOpt);
        }

        const normalizedFilter = this.normalize(filter);
        const filtered = (this.categories || [])
          .filter(c => this.normalize(c.name).includes(normalizedFilter))
          .sort((a, b) => a.name.localeCompare(b.name));

        filtered.forEach(cat => {
          const li = document.createElement("li");
          const btn = document.createElement("button");
          btn.type = "button";
          btn.textContent = cat.name;
          btn.className = "text-[10px] py-1 font-medium";
          btn.dataset.catId = cat.id;
          btn.dataset.catName = cat.name;
          li.appendChild(btn);
          list.appendChild(li);
        });
      }
    },
    CategoryAutocomplete: {
      mounted() {
        this.init();
      },
      updated() {
        this.init();
      },
      init() {
        const input = this.el.querySelector('input');
        const dropdown = this.el.querySelector('.dropdown-content');
        const list = dropdown.querySelector('ul');
        const txId = this.el.getAttribute('data-transaction-id');
        const categories = JSON.parse(this.el.getAttribute('data-categories'));

        const positionDropdown = () => {
          const rect = input.getBoundingClientRect();
          dropdown.style.top = `${rect.bottom + 4}px`;
          dropdown.style.left = `${rect.left}px`;
          dropdown.style.width = `${rect.width}px`;
          dropdown.style.minWidth = "250px";
        };

        const targetInput = this.el.getAttribute('data-target')
          ? document.querySelector(this.el.getAttribute('data-target'))
          : null;

        const selectCategory = (id, name) => {
          if (targetInput) {
            targetInput.value = id;
            targetInput.dispatchEvent(new Event('input', { bubbles: true }));
          } else {
            this.pushEvent("update_category", { transaction_id: txId, category_id: id });
          }
          dropdown.classList.add('hidden');
          input.value = "";
          input.placeholder = name;
        };

        const clearCategory = () => {
          if (targetInput) {
            targetInput.value = "";
            targetInput.dispatchEvent(new Event('input', { bubbles: true }));
          }
          input.placeholder = txId ? "Pendente" : "Nenhuma";
          input.value = "";
        };

        const renderOptions = (filter = "") => {
          const newOpt = list.querySelector('.new-option');
          list.innerHTML = '';
          list.appendChild(newOpt);
          if (txId) {
            const newLabel = filter ? `+ Criar "${filter}"...` : "+ Nova Categoria...";
            newOpt.querySelector('span').innerText = newLabel;
            newOpt.classList.remove('hidden');
          } else {
            newOpt.classList.add('hidden');
          }
          const filtered = categories
            .filter(c => c.name.toLowerCase().includes(filter.toLowerCase()))
            .sort((a, b) => a.name.localeCompare(b.name));
          filtered.forEach(cat => {
            const li = document.createElement('li');
            const btn = document.createElement('button');
            btn.type = "button";
            btn.innerText = cat.name;
            btn.className = "text-[10px] py-1 font-medium";
            // No per-button onclick closure (those would go stale after a LiveView
            // re-render/reconnect). Clicks are handled by delegation below.
            btn.dataset.catId = cat.id;
            btn.dataset.catName = cat.name;
            li.appendChild(btn);
            list.appendChild(li);
          });
        };

        // Clean up all previous listeners before re-attaching (prevents accumulation on updated())
        if (this.focusHandler) input.removeEventListener("focus", this.focusHandler);
        if (this.inputHandler) input.removeEventListener("input", this.inputHandler);
        if (this.changeHandler) input.removeEventListener("change", this.changeHandler);
        if (this.scrollHandler) window.removeEventListener('scroll', this.scrollHandler, true);
        if (this.resizeHandler) window.removeEventListener('resize', this.resizeHandler);
        if (this.clickHandler) document.removeEventListener("click", this.clickHandler);

        this.focusHandler = () => {
          dropdown.classList.remove('hidden');
          positionDropdown();
          renderOptions(input.value);
        };

        this.inputHandler = (e) => {
          // stopPropagation prevents the input event from bubbling to the parent
          // phx-change="apply_filters" form, which would trigger a stream reset
          // and close the dropdown on every keystroke
          e.stopPropagation();
          renderOptions(e.target.value);
          positionDropdown();
        };

        // This input has no name and sits inside the phx-change="apply_filters" form;
        // stop its change events from bubbling so they never trigger a filter reset.
        this.changeHandler = (e) => e.stopPropagation();

        this.scrollHandler = positionDropdown;
        this.resizeHandler = positionDropdown;
        this.clickHandler = (e) => {
          if (!this.el.contains(e.target) && !dropdown.contains(e.target)) {
            dropdown.classList.add('hidden');
            input.value = "";
          }
        };

        input.addEventListener("focus", this.focusHandler);
        input.addEventListener("input", this.inputHandler);
        input.addEventListener("change", this.changeHandler);
        window.addEventListener('scroll', this.scrollHandler, true);
        window.addEventListener('resize', this.resizeHandler);
        document.addEventListener("click", this.clickHandler);

        // Delegated click handler on the dropdown. Stored on the element so a re-mount
        // (after a LiveView re-render/reconnect) replaces the previous one and the
        // handler always belongs to the CURRENT hook instance — clicks never go to a
        // stale, dead pushEvent.
        if (dropdown.__catOptHandler) {
          dropdown.removeEventListener("click", dropdown.__catOptHandler);
        }

        dropdown.__catOptHandler = (e) => {
          const connected = window.liveSocket && window.liveSocket.isConnected();

          if (e.target.closest(".new-option")) {
            console.log("[CategoryAutocomplete] new category", { txId, connected });
            this.pushEvent("open_quick_category", { name: input.value || "", id: txId });
            dropdown.classList.add("hidden");
            return;
          }

          const optBtn = e.target.closest("button[data-cat-id]");
          if (optBtn) {
            console.log("[CategoryAutocomplete] select", {
              txId,
              catId: optBtn.dataset.catId,
              connected
            });
            selectCategory(optBtn.dataset.catId, optBtn.dataset.catName);
          }
        };

        dropdown.addEventListener("click", dropdown.__catOptHandler);
      }
    },
    MarkdownRenderer: {
      mounted() { this.render(); },
      updated() { this.render(); },
      render() {
        // TODO: Implement a robust Markdown-to-HTML renderer (e.g., using a library like marked or shiki)
        const raw = this.el.getAttribute("data-content") || "";
        this.el.innerHTML = DOMPurify.sanitize(raw);
      }
    },
    FlashAutoClose: {
      mounted() {
        this.timer = setTimeout(() => {
          this.el.style.transition = "opacity 0.5s ease";
          this.el.style.opacity = "0";
          setTimeout(() => this.el.remove(), 500);
        }, 5000);
      },
      destroyed() {
        clearTimeout(this.timer);
      }
    },
    DateRangePicker: {
      mounted() {
        const input = this.el.querySelector('input');
        const clearBtn = this.el.querySelector('.date-clear-btn');
        // Prevent flatpickr's input change events from bubbling to phx-change forms
        input.addEventListener('change', e => e.stopPropagation());
        this.fp = flatpickr(input, {
          mode: 'range',
          dateFormat: 'Y-m-d',
          locale: { rangeSeparator: ' → ' },
          onChange: (selectedDates) => {
            if (selectedDates.length === 2) {
              const fmt = d => d.toISOString().slice(0, 10);
              clearBtn.classList.remove('hidden');
              this.pushEvent('set_date_range', {
                date_from: fmt(selectedDates[0]),
                date_to: fmt(selectedDates[1])
              });
            } else if (selectedDates.length === 0) {
              clearBtn.classList.add('hidden');
              this.pushEvent('set_date_range', { date_from: '', date_to: '' });
            }
          }
        });
        clearBtn.addEventListener('mousedown', (e) => {
          e.stopPropagation();
          e.preventDefault();
          this.fp.clear();
        });
      },
      updated() {
        const from = this.el.getAttribute('data-from');
        const to = this.el.getAttribute('data-to');
        if (from && to) {
          this.fp.setDate([from, to], false);
        } else if (!from && !to && this.fp.selectedDates.length === 0) {
          this.fp.clear(false);
        }
      },
      destroyed() { this.fp.destroy(); }
    }
  }
})

// connect if there are any LiveViews on the page
liveSocket.connect()
window.liveSocket = liveSocket

// Chart Initialization
window.addEventListener("load", () => {
  const ctx = document.getElementById('balanceChart');
  if (ctx) {
    const rawData = ctx.getAttribute('data-history');
    if (rawData) {
      const history = JSON.parse(rawData);
      const labels = history.map(item => `${item.month}/${item.year}`);
      const today = new Date();
      const currentMonthLabel = `${today.getMonth() + 1}/${today.getFullYear()}`;
      
      const chart = new Chart(ctx, {
        type: 'line',
        data: {
          labels,
          datasets: [
            {
              label: 'Saldo Final',
              data: history.map(item => item.final_balance),
              borderColor: 'rgb(59, 130, 246)',
              backgroundColor: 'rgba(59, 130, 246, 0.1)',
              borderWidth: 3,
              fill: true,
              tension: 0.4
            },
            {
              label: 'Entradas',
              data: history.map(item => item.income),
              borderColor: 'rgb(34, 197, 94)',
              borderWidth: 2,
              borderDash: [5, 5],
              tension: 0.4
            },
            {
              label: 'Saídas',
              data: history.map(item => item.expenses),
              borderColor: 'rgb(239, 68, 68)',
              borderWidth: 2,
              borderDash: [5, 5],
              tension: 0.4
            },
            {
              label: 'Balanço do Mês (Líquido)',
              type: 'bar',
              data: history.map(item => item.balance),
              backgroundColor: history.map(item =>
                item.balance >= 0 ? 'rgba(34, 197, 94, 0.5)' : 'rgba(239, 68, 68, 0.5)'
              ),
              borderRadius: 4
            }
          ]
        },
        options: {
          responsive: true,
          maintainAspectRatio: false,
          interaction: { mode: 'index', intersect: false },
          elements: {
            point: {
              radius: (ctx) => {
                const item = history[ctx.dataIndex];
                if (`${item.month}/${item.year}` === currentMonthLabel) return 8;
                return 3;
              },
              hoverRadius: 10,
              backgroundColor: (ctx) => {
                const item = history[ctx.dataIndex];
                if (`${item.month}/${item.year}` === currentMonthLabel) return 'rgb(59, 130, 246)';
                return undefined;
              }
            }
          },
          plugins: {
            tooltip: {
              callbacks: {
                label: function(context) {
                  let label = context.dataset.label || '';
                  if (label) label += ': ';
                  if (context.parsed.y !== null) {
                    label += new Intl.NumberFormat('pt-BR', { style: 'currency', currency: 'BRL' }).format(context.parsed.y);
                  }
                  return label;
                }
              }
            }
          },
          scales: {
            y: {
              ticks: {
                callback: function(value) {
                  return new Intl.NumberFormat('pt-BR', { style: 'currency', currency: 'BRL', maximumSignificantDigits: 3 }).format(value);
                }
              }
            }
          }
        }
      });
      console.debug("Balance chart initialized", chart.id);
    }
  }

});
