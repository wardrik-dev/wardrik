(() => {
  const meta = (name) => document.querySelector(`meta[name='${name}']`).getAttribute("content")
  const hooks = {
    // Keeps a growing timeline pinned to its end while the reader is already there.
    FollowEnd: {
      mounted() { window.scrollTo(0, document.body.scrollHeight) },
      beforeUpdate() { this.pinned = window.innerHeight + window.scrollY >= document.body.scrollHeight - 80 },
      updated() { if (this.pinned) window.scrollTo(0, document.body.scrollHeight) }
    },
    // Sends the composer's form on Enter; Shift+Enter makes a new line. Empties it once sent.
    SendOnEnter: {
      mounted() {
        this.el.addEventListener("keydown", (e) => {
          if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); this.el.form.requestSubmit() }
        })
        this.handleEvent("composer:sent", () => { this.el.value = "" })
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
  liveSocket.connect()
  window.liveSocket = liveSocket
})()
