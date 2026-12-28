(() => {
  const meta = (name) => document.querySelector(`meta[name='${name}']`).getAttribute("content")
  // A <time> shows in the deployment's time zone. When the reader's browser is in another zone, the
  // zone's abbreviation shows beside it, so a teammate elsewhere can tell whose clock it is.
  const markZone = (el) => {
    const here = Intl.DateTimeFormat().resolvedOptions().timeZone
    el.classList.toggle("away", here !== el.dataset.zone)
  }
  const hooks = {
    // A list in the sidebar that the person opened stays open from page to page, in this tab. The
    // list of the open page is always open.
    Fold: {
      mounted() {
        const key = `wardrik:${this.el.id}`
        const page = this.el.querySelector(".nav.on:not(.sub, .thread)")
        this.el.open = !!page || sessionStorage.getItem(key) === "open"
        this.el.firstElementChild.addEventListener("click", () => {
          sessionStorage.setItem(key, this.el.open ? "closed" : "open")
        })
      }
    },
    LocalTime: { mounted() { markZone(this.el) } },
    // A timeline stays at its end while the reader is there, whatever makes it grow: a new message,
    // the composer box below it, an image that loads. Scrolling up stops it until they scroll back down.
    // The timeline scrolls with the window, or inside a box marked data-follow, such as the chat beside
    // a settings page, whose first child holds what grows.
    FollowEnd: {
      mounted() {
        const box = this.el.closest("[data-follow]")
        const scroller = box || document.scrollingElement
        const scrolled = box || window
        let pinned = true
        const atEnd = () => scroller.clientHeight + scroller.scrollTop >= scroller.scrollHeight - 80
        const toEnd = () => { scroller.scrollTop = scroller.scrollHeight }
        this.watch = () => { pinned = atEnd() }
        this.grown = new ResizeObserver(() => { if (pinned) toEnd() })
        this.scrolled = scrolled
        scrolled.addEventListener("scroll", this.watch, { passive: true })
        this.grown.observe(box ? box.firstElementChild : document.body)
        toEnd()
      },
      destroyed() {
        this.scrolled.removeEventListener("scroll", this.watch)
        this.grown.disconnect()
      }
    },
    // Shows a button while the reader is well above the timeline's end, and takes them there.
    JumpToEnd: {
      mounted() {
        const end = document.getElementById("timeline-end")
        const box = end && end.closest("[data-follow]")
        const scroller = box || document.scrollingElement
        this.scrolled = box || window
        this.watch = () => {
          this.el.hidden = scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 400
        }
        this.scrolled.addEventListener("scroll", this.watch, { passive: true })
        this.el.addEventListener("click", () => { scroller.scrollTop = scroller.scrollHeight })
        this.watch()
      },
      destroyed() { this.scrolled.removeEventListener("scroll", this.watch) }
    },

    // Sends the composer's form on Enter; Shift+Enter makes a new line. On a touchscreen Enter
    // makes a new line and the Send button sends. Empties it once sent.
    SendOnEnter: {
      mounted() {
        const touch = window.matchMedia("(pointer: coarse)")
        this.el.addEventListener("keydown", (e) => {
          if (e.key !== "Enter" || e.shiftKey || e.isComposing || touch.matches) return
          e.preventDefault()
          this.el.form.requestSubmit()
        })
        // A message that isn't sent yet survives a reload of the tab, for each page on its own.
        const draft = `composer:${location.pathname}${location.search}`
        const keep = () => {
          if (this.el.value) sessionStorage.setItem(draft, this.el.value)
          else sessionStorage.removeItem(draft)
        }
        if (!this.el.value) this.el.value = sessionStorage.getItem(draft) || ""
        this.el.addEventListener("input", keep)
        this.handleEvent("composer:sent", () => { this.el.value = ""; keep() })
        // A message the agent didn't get comes back, unless a new one is being written.
        this.handleEvent("composer:unsent", ({ content }) => {
          if (!this.el.value) this.el.value = content
          keep()
        })
      }
    },
    // Colors the YAML in a text box as it's typed: the box is transparent over a colored copy.
    // Tab indents by two spaces.
    YamlEditor: {
      mounted() {
        const area = this.el.querySelector("textarea")
        const pre = this.el.querySelector("pre")
        const code = pre.querySelector("code")
        const mark = document.createElement("span")
        mark.className = "problem-mark"
        pre.appendChild(mark)
        const place = () => {
          mark.hidden = !this.at
          if (!this.at) return
          const lines = area.value.split("\n")
          const index = Math.min(this.at.line, lines.length) - 1
          const text = lines[index]
          const column = Math.min(this.at.column, text.length + 1) - 1
          mark.style.top = `${12 + index * 20 + 17}px`
          mark.style.left = `calc(14px + ${column}ch)`
          mark.style.width = `${Math.max(text.length - column, 1)}ch`
        }
        const sync = () => {
          code.textContent = area.value + "\n"
          Prism.highlightElement(code)
          code.dataset.colored = code.textContent
          place()
        }
        // The server says where the YAML stops reading, as line and column from 1, or nothing.
        this.handleEvent("yaml-problem", (at) => { this.at = at.line ? at : null; place() })
        area.addEventListener("input", sync)
        area.addEventListener("scroll", () => { pre.scrollTop = area.scrollTop; pre.scrollLeft = area.scrollLeft })
        area.addEventListener("keydown", (e) => {
          if (e.key !== "Tab" || e.shiftKey) return
          e.preventDefault()
          area.setRangeText("  ", area.selectionStart, area.selectionEnd, "end")
          area.dispatchEvent(new Event("input", { bubbles: true }))
        })
        sync()
      }
    },
    // Shows a hidden list of models as a box that people search by name. Text that matches no model
    // can be used as it is, for a model that isn't listed.
    ModelPicker: {
      mounted() {
        this.select = this.el.querySelector("select")
        this.input = this.el.querySelector("[role=combobox]")
        this.list = this.el.querySelector("[role=listbox]")
        this.showChosen()
        this.input.addEventListener("click", () => this.open())
        this.input.addEventListener("blur", () => this.close())
        this.input.addEventListener("keydown", (e) => this.press(e))
        this.input.addEventListener("change", (e) => e.stopPropagation())
        this.input.addEventListener("input", (e) => { e.stopPropagation(); this.show(this.input.value) })
        this.list.addEventListener("mousedown", (e) => e.preventDefault())
        this.list.addEventListener("click", (e) => {
          const item = e.target.closest("[role=option]")
          if (item) this.choose(item)
        })
      },
      updated() { if (this.list.hidden) this.showChosen() },
      showChosen() {
        const chosen = this.select.selectedOptions[0]
        this.input.value = chosen && chosen.value ? chosen.text : ""
        this.input.placeholder = "Search models"
      },
      open() {
        if (!this.list.hidden) return
        this.input.select()
        this.show("")
      },
      close() {
        this.list.hidden = true
        this.input.setAttribute("aria-expanded", "false")
        this.input.removeAttribute("aria-activedescendant")
        this.showChosen()
      },
      show(search) {
        const simplify = (text) => text.toLowerCase().replace(/[^\p{L}\p{N}]/gu, "")
        const words = search.split(/\s+/).map(simplify)
        const options = [...this.select.options].filter((option) => {
          const text = simplify(option.text + option.value)
          return words.every((word) => text.includes(word))
        })
        const items = options.map(({ text, value, selected }) => this.build(text, value, selected))
        const typed = search.trim()
        if (typed && !options.some((option) => option.value === typed)) {
          items.push(this.build(`Use “${typed}”`, typed, false))
        }
        items.forEach((item, index) => { item.id = `${this.list.id}-${index}` })
        this.list.replaceChildren(...items)
        this.list.hidden = false
        this.input.setAttribute("aria-expanded", "true")
        this.activate(typed ? 0 : Math.max(0, options.findIndex((option) => option.selected)))
      },
      build(text, value, selected) {
        const item = document.createElement("li")
        item.setAttribute("role", "option")
        item.setAttribute("aria-selected", String(selected))
        item.dataset.value = value
        item.append(text)
        if (value && !text.includes(value)) {
          const id = document.createElement("code")
          id.append(value)
          item.append(id)
        }
        return item
      },
      activate(index) {
        const items = this.list.children
        this.index = (index + items.length) % items.length
        for (const item of items) delete item.dataset.active
        const active = items[this.index]
        active.dataset.active = ""
        active.scrollIntoView({ block: "nearest" })
        this.input.setAttribute("aria-activedescendant", active.id)
      },
      press(e) {
        if (e.key === "Enter") {
          e.preventDefault()
          if (!this.list.hidden) this.choose(this.list.children[this.index])
        } else if (e.key === "Escape") {
          this.close()
        } else if (e.key === "ArrowDown" || e.key === "ArrowUp") {
          e.preventDefault()
          if (this.list.hidden) this.open()
          else this.activate(this.index + (e.key === "ArrowDown" ? 1 : -1))
        }
      },
      choose(item) {
        const value = item.dataset.value
        const changed = this.select.value !== value
        if (![...this.select.options].some((option) => option.value === value)) {
          this.select.add(new Option(value, value))
        }
        this.select.value = value
        this.close()
        if (changed) this.select.dispatchEvent(new Event("input", { bubbles: true }))
      }
    },
    // Zooms a workflow's graph. A graph wider than its view starts zoomed out to fit, but no smaller
    // than its text stays readable; the view scrolls to show the rest. The buttons
    // with data-zoom zoom in, out, or fit the graph again; Ctrl and the wheel zoom too. Dragging the
    // background scrolls the view. The zoom stays when the page updates the graph.
    Zoom: {
      mounted() {
        this.view = this.el.querySelector(".graph-view")
        this.box = this.el.querySelector(".graph-zoom")
        const plane = () => this.box.firstElementChild
        const set = (zoom) => {
          this.zoom = Math.min(2, Math.max(0.3, zoom))
          this.box.style.zoom = this.zoom
        }
        const fit = () => set(Math.min(1, this.view.clientWidth / plane().offsetWidth))
        fit()
        set(Math.max(0.6, this.zoom))
        this.el.addEventListener("click", (e) => {
          const button = e.target.closest("[data-zoom]")
          if (!button) return
          const how = button.dataset.zoom
          if (how === "fit") fit()
          else set(this.zoom * (how === "in" ? 1.25 : 0.8))
        })
        this.view.addEventListener("wheel", (e) => {
          if (!e.ctrlKey) return
          e.preventDefault()
          set(this.zoom * (e.deltaY < 0 ? 1.1 : 0.9))
        }, { passive: false })
        this.view.addEventListener("pointerdown", (e) => {
          if (e.button !== 0 || e.target.closest("button, a")) return
          const start = { x: e.clientX, y: e.clientY, left: this.view.scrollLeft, top: this.view.scrollTop }
          this.view.classList.add("dragging")
          const move = (m) => {
            this.view.scrollLeft = start.left - (m.clientX - start.x)
            this.view.scrollTop = start.top - (m.clientY - start.y)
          }
          const end = () => {
            this.view.classList.remove("dragging")
            window.removeEventListener("pointermove", move)
            window.removeEventListener("pointerup", end)
          }
          window.addEventListener("pointermove", move)
          window.addEventListener("pointerup", end)
        })
      }
    },
    // Counts the time since data-since, as 0:42 or 1:05:09.
    Elapsed: {
      mounted() {
        const tick = () => {
          const s = Math.max(0, Math.floor((Date.now() - Date.parse(this.el.dataset.since)) / 1000))
          const [h, m, r] = [Math.floor(s / 3600), Math.floor(s / 60) % 60, s % 60]
          const pad = (n) => String(n).padStart(2, "0")
          this.el.textContent = h > 0 ? `${h}:${pad(m)}:${pad(r)}` : `${m}:${pad(r)}`
        }
        tick()
        this.timer = setInterval(tick, 1000)
      },
      destroyed() { clearInterval(this.timer) }
    },
    // Tells the reader, by a browser notification, when more calls wait for their approval while
    // the tab is in the background. Offers a button to allow notifications until they're decided.
    NotifyWaiting: {
      mounted() {
        this.count = Number(this.el.dataset.count)
        if (!("Notification" in window) || Notification.permission !== "default") return
        const button = document.getElementById("notify-me")
        if (!button) return
        button.hidden = false
        button.addEventListener("click", () => {
          Notification.requestPermission().then(() => { button.hidden = true })
        })
      },
      updated() {
        const count = Number(this.el.dataset.count)
        const more = count > this.count
        this.count = count
        if (more && document.hidden && "Notification" in window && Notification.permission === "granted") {
          new Notification(document.title, { body: this.el.dataset.text, tag: "wardrik-waiting" })
        }
      }
    }
  }
  // A section of a page that the person opened or folded stays that way, by the section's ID.
  window.addEventListener("wardrik:fold", ({ target }) => {
    const saved = localStorage.getItem(target.id)
    if (saved) target.open = saved === "open"
  })
  window.addEventListener("click", ({ target }) => {
    const fold = target.closest?.("[data-remember] > summary")?.parentElement
    if (fold) localStorage.setItem(fold.id, fold.open ? "closed" : "open")
  })
  const liveSocket = new LiveView.LiveSocket(meta("wardrik-socket"), Phoenix.Socket, {
    params: { _csrf_token: meta("csrf-token") },
    hooks,
    // A <details> the reader opened or closed stays that way when the page updates. Until then,
    // the page decides. A colored code block whose text is unchanged stays as it is.
    dom: {
      onBeforeElUpdated(from, to) {
        if (from.tagName === "CODE" && from.dataset.colored === to.textContent) return false
        if (from.tagName === "DETAILS" && from.dataset.toggled) {
          to.open = from.open
          to.dataset.toggled = "1"
        }
      }
    }
  })
  // Colors the JSON and YAML code blocks with Prism, when one appears and when its text changes.
  // Each block remembers the text it was colored for: text with nothing to color has no tokens,
  // so checking for tokens would color it again on every change Prism makes. A block in a closed
  // <details> is colored when the reader opens it: coloring makes an element for each token, and
  // a long chat would hold more than the page can update.
  const blocks = "code.language-json, code.language-yaml, code.language-yml"
  const highlight = (code) => {
    if (code.dataset.colored === code.textContent || code.closest("details:not([open])")) return
    Prism.highlightElement(code)
    code.dataset.colored = code.textContent
  }
  const highlightIn = (element) => element.querySelectorAll(blocks).forEach(highlight)
  new MutationObserver((changes) => {
    const changed = new Set()
    for (const { target, addedNodes } of changes) {
      const element = target.nodeType === Node.ELEMENT_NODE ? target : target.parentElement
      const block = element && element.closest(blocks)
      if (block) { changed.add(block); continue }
      for (const node of addedNodes) {
        if (node.nodeType !== Node.ELEMENT_NODE) continue
        if (node.matches(blocks)) changed.add(node)
        node.querySelectorAll(blocks).forEach((code) => changed.add(code))
      }
    }
    changed.forEach(highlight)
  }).observe(document.body, { childList: true, subtree: true, characterData: true })
  document.addEventListener("toggle", (e) => { if (e.target.open) highlightIn(e.target) }, true)
  highlightIn(document)
  document.addEventListener("click", (e) => {
    const summary = e.target.closest("summary")
    if (summary && summary.parentElement.tagName === "DETAILS") summary.parentElement.dataset.toggled = "1"
  })
  // Copies an answer or a block of code. Browsers offer the clipboard only over HTTPS and on
  // localhost, so elsewhere a hidden text box copies.
  const copyText = async (text) => {
    if (navigator.clipboard) return navigator.clipboard.writeText(text)
    const area = document.createElement("textarea")
    area.value = text
    area.style.cssText = "position: fixed; opacity: 0"
    document.body.append(area)
    area.select()
    const copied = document.execCommand("copy")
    area.remove()
    if (!copied) throw new Error("The browser didn't copy the text.")
  }

  const say = (button, text) => {
    button.textContent = text
    setTimeout(() => { button.textContent = "Copy" }, 1500)
  }

  document.addEventListener("click", (e) => {
    const button = e.target.closest("[data-copy], [data-copy-code]")
    if (!button) return
    const text = button.dataset.copy ?? button.parentElement.querySelector("pre").textContent
    copyText(text).then(() => say(button, "Copied"), () => say(button, "Not copied"))
  })

  // An approval card whose decision didn't reach the agent can be used again.
  window.addEventListener("phx:timeline:undecided", (e) => {
    const card = document.querySelector(`.ask[data-interrupt="${CSS.escape(e.detail.interrupt)}"]`)
    if (card) liveSocket.execJS(card, card.dataset.undecided)
  })
  const confirmation = () => {
    const dialog = document.createElement("dialog")
    dialog.className = "confirm"
    dialog.innerHTML =
      '<form method="dialog"><p class="confirm-text"></p><div class="confirm-actions">' +
      '<button class="btn" value="cancel" autofocus>Cancel</button>' +
      '<button class="btn danger confirm-go" value="go"></button></div></form>'
    document.body.append(dialog)
    return dialog
  }
  const ask = (element) => {
    const dialog = document.querySelector("dialog.confirm") || confirmation()
    dialog.querySelector(".confirm-text").textContent = element.dataset.confirm
    dialog.querySelector(".confirm-go").textContent = element.textContent.trim() || "Confirm"
    dialog.returnValue = ""
    dialog.onclose = () => {
      if (dialog.returnValue !== "go") return
      const message = element.getAttribute("data-confirm")
      element.removeAttribute("data-confirm")
      element.click()
      element.setAttribute("data-confirm", message)
    }
    dialog.showModal()
  }
  window.addEventListener("click", (e) => {
    const element = e.target.closest("[data-confirm]")
    if (!element) return
    e.preventDefault()
    e.stopImmediatePropagation()
    ask(element)
  }, true)
  liveSocket.connect()
  window.liveSocket = liveSocket
})()
