"""Give an agent a function in this process, and ask the agent about it.

export WARDRIK_URL=http://admin:PASSWORD@127.0.0.1:4747
uv run examples/quickstart.py
"""

import os
import threading

from wardrik import Wardrik

wardrik = Wardrik(name="shop")


@wardrik.tool(read_only=True)
def find_order(number: str) -> dict[str, str]:
    """Find an order by its number."""
    print(f"[worker] finding order {number}")
    return {"number": number, "status": "shipped", "arrives": "Tuesday"}


threading.Thread(target=wardrik.work, daemon=True).start()

# The agent is created once. Later runs find it, with its conversations.
found = wardrik.agents.find("default", name="python-support")
created = (
    found[0]
    if found
    else wardrik.agents.create(
        "default",
        name="python-support",
        model=os.environ.get("MODEL", "anthropic:claude-haiku-4-5"),
        instructions="Answer questions about orders, in plain words.",
        tools=["workers/find_order"],
    )
)

reply = wardrik.agent(created["id"]).reply(content="Where is order 1042?")
print(reply.text if reply.status == "completed" else reply)
