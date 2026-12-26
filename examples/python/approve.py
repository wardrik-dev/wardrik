"""Ask about each tool call that waits for a person, then approve or deny it.

    pip install httpx
    export WARDRIK_URL=http://admin:PASSWORD@127.0.0.1:4747
    python approve.py
"""

import os

import httpx

wardrik = httpx.Client(base_url=os.environ["WARDRIK_URL"], timeout=60)


def call(method, path, **options):
    response = wardrik.request(method, path, **options)
    if response.is_error:
        raise SystemExit(response.json()["error"]["message"])
    return response.json()


for waiting in call("GET", "/v1/interrupts")["interrupts"]:
    interrupt = waiting["interrupt"]
    path = f"/v1/agents/{waiting['agent']['id']}/interrupts/{interrupt['id']}"

    print(interrupt["message"], interrupt.get("arguments", ""))
    if input("Approve it? [y/N] ").strip().lower() == "y":
        call("POST", f"{path}/approve", json={})
    else:
        call("POST", f"{path}/deny", json={"reason": input("Why not? ")})
