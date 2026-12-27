import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["input", "output", "status"]
  static values = { url: String }

  ask(event) {
    event.preventDefault()
    this.source?.close()
    this.outputTarget.textContent = ""
    this.statusTarget.textContent = ""

    const url = `${this.urlValue}?${new URLSearchParams({ content: this.inputTarget.value })}`
    this.source = new EventSource(url)
    this.source.addEventListener("delta", (message) => {
      this.outputTarget.textContent += JSON.parse(message.data).delta
    })
    this.source.addEventListener("reply", (message) => {
      const reply = JSON.parse(message.data)
      if (reply.status === "waiting") this.statusTarget.textContent = "A call waits for a person. Answer it on the conversation's page."
      this.source.close()
    })
  }

  disconnect() {
    this.source?.close()
  }
}
