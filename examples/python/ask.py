"""Create an agent, send it a message and print its reply as it arrives.

    pip install httpx
    export WARDRIK_URL=http://admin:PASSWORD@127.0.0.1:4747
    python ask.py "How do I reset my password?"
"""

import json
import os
import sys

import httpx

wardrik = httpx.Client(base_url=os.environ["WARDRIK_URL"], timeout=60)


def call(method, path, **options):
    response = wardrik.request(method, path, **options)
    if response.is_error:
        raise SystemExit(response.json()["error"]["message"])
    return response.json()


def find_or_create(name, **definition):
    found = call("GET", "/v1/owners/default/agents", params={"name": name})["agents"]
    if found:
        return found[0]["id"]
    return call("POST", "/v1/owners/default/agents", json={"name": name, **definition})["id"]


def events(agent, cursor):
    """Yield the agent's events after a cursor, as they happen."""
    with wardrik.stream(
        "GET",
        f"/v1/agents/{agent}/events",
        params={"after": cursor},
        headers={"accept": "text/event-stream"},
        timeout=None,
    ) as response:
        response.raise_for_status()
        for line in response.iter_lines():
            if line.startswith("data: "):
                yield json.loads(line.removeprefix("data: "))


agent = find_or_create(
    "helpdesk",
    model=os.environ.get("MODEL", "anthropic:claude-haiku-4-5"),
    instructions="Answer customers' questions in plain words. Save a note when asked to.",
    tools=["files"],
    policy={"ask": ["write_file"]},
)

question = sys.argv[1] if len(sys.argv) > 1 else "How do I reset my password?"
sent = call("POST", f"/v1/agents/{agent}/messages", json={"content": question})

for event in events(agent, sent["message"]["cursor"]):
    match event["type"]:
        case "wardrik.message.delta":
            print(event["data"]["delta"], end="", flush=True)
        case "wardrik.run.interrupted":
            print("\nA tool call waits for a person. Run approve.py.")
            break
        case "wardrik.run.completed":
            print()
            break
        case "wardrik.run.failed" | "wardrik.run.cancelled":
            raise SystemExit(f"The run stopped: {event['data']}")
