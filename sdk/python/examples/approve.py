"""Stream a run that waits for approval, and approve its call. This is the async client.

export WARDRIK_URL=http://admin:PASSWORD@127.0.0.1:4747
uv run examples/approve.py
"""

import asyncio
import os

from wardrik import AsyncWardrik, ToolContext, new_conversation_id


async def main() -> None:
    async with AsyncWardrik(name="shop") as wardrik:

        @wardrik.tool(idempotent=True)
        async def refund_order(order_id: str, context: ToolContext) -> dict[str, str]:
            """Refund an order in full."""
            print(f"\n[worker] refunding {order_id} under {context.idempotency_key}")
            return {"refund": f"re_{order_id}", "status": "succeeded"}

        working = asyncio.create_task(wardrik.work())

        found = await wardrik.agents.find("default", name="python-refunds")
        created = (
            found[0]
            if found
            else await wardrik.agents.create(
                "default",
                name="python-refunds",
                model=os.environ.get("MODEL", "anthropic:claude-haiku-4-5"),
                instructions="Refund orders when asked, with refund_order, and say what you did.",
                tools=["workers/refund_order"],
            )
        )
        agent = wardrik.agent(created["id"], conversation=new_conversation_id())

        async for event in agent.stream(content="Please refund order o_42."):
            if event["type"] == "wardrik.message.delta":
                print(event["data"]["delta"], end="", flush=True)
            elif event["type"] == "wardrik.run.interrupted":
                for interrupt in event["data"]["interrupts"]:
                    print(f"\n[agent] waiting on: {interrupt['message']} Approving.")
                    await agent.approve(interrupt["id"])
            elif event["type"] == "wardrik.run.failed":
                print(f"\n[agent] failed: {event['data']['error']['message']}")

        print()
        working.cancel()


asyncio.run(main())
