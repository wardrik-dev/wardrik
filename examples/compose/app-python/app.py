import os
import signal
import sys
import threading

from wardrik import Wardrik

wardrik = Wardrik(name="shop")  # reads WARDRIK_URL


# Agents call this function, and it runs here, in your app.
@wardrik.tool(read_only=True)
def find_order(number: str) -> dict[str, str]:
    """Find an order by its number."""
    return {"number": number, "status": "shipped", "arrives": "Tuesday"}


signal.signal(signal.SIGTERM, lambda *_: sys.exit())
signal.signal(signal.SIGINT, lambda *_: sys.exit())
working = threading.Thread(target=wardrik.work, daemon=True)
working.start()

# The agent is created once. Later runs find it, with its conversations.
found = wardrik.agents.find("default", name="support")
support = found[0] if found else wardrik.agents.create(
    "default",
    name="support",
    model=os.environ.get("MODEL", "anthropic:claude-haiku-4-5"),
    instructions="Answer questions about orders, in plain words.",
    tools=["workers/find_order"],
)

reply = wardrik.agent(support["id"]).reply(content="Where is order 1042?")
print(reply.text if reply.status == "completed" else reply)

working.join()
