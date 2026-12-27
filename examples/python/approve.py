"""Ask about each tool call that waits for a person, then approve or deny it.

pip install wardrik
export WARDRIK_URL=http://admin:PASSWORD@127.0.0.1:4747
python approve.py
"""

from wardrik import Wardrik

wardrik = Wardrik()

for waiting in wardrik.interrupts.list():
    agent = wardrik.agent(waiting["agent"]["id"], conversation=waiting.get("conversation"))
    call = waiting["interrupt"]

    print(call["message"], call.get("arguments", ""))
    if input("Approve it? [y/N] ").strip().lower() == "y":
        agent.approve(call["id"])
    else:
        agent.deny(call["id"], reason=input("Why not? "))
