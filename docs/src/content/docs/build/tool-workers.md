---
title: Tools in your app
description: "Register application tools with the TypeScript or Python SDK. Execute approved calls in your own process."
sidebar:
  order: 3
  label: Overview
---

Register functions as agent tools with the TypeScript or Python SDK. Your app executes the calls
using its own code, database, and API keys. This process is called a **tool worker**. It connects to
Wardrik over an outbound connection, so your app needs no inbound port.

```ts
import { Wardrik } from "@wardrik/sdk";
import { z } from "zod";

const wardrik = new Wardrik({ name: "shop" });

wardrik.tool({
  name: "refund_order",
  description: "Refund an order in full.",
  input: z.object({ orderId: z.string() }),
  idempotent: true,
  run: ({ orderId }, { idempotencyKey }) =>
    stripe.refunds.create({ payment_intent: orderId }, { idempotencyKey }),
});

await wardrik.work();
```

- Add `workers/*` to the agent’s tools, or `workers/refund_order` for this tool alone. Grant the
  tool worker’s token permission to `serve` tools.
- The agent's policy checks each call first. A refund needs approval unless the policy allows it.
- Requires Node 22.18+, Bun or Deno: `npm install @wardrik/sdk zod`.

## In Python

```sh
pip install wardrik
```

The function's annotations describe its arguments, and the model reads its docstring:

```python
from wardrik import ToolContext, Wardrik

wardrik = Wardrik(name="shop")


@wardrik.tool(idempotent=True)
def refund_order(order_id: str, context: ToolContext) -> dict[str, str]:
    """Refund an order in full."""
    refund = stripe.Refund.create(
        payment_intent=order_id, idempotency_key=context.idempotency_key
    )
    return {"refund": refund.id}


wardrik.work()
```

- Requires Python 3.11 or later.
- The pages in this section use TypeScript. The
  [Python SDK's README](https://github.com/wardrik-dev/wardrik/tree/main/sdk/python#tools) covers the
  same options in Python.

## In this section

- [Your first tool](/build/first-tool/): from an empty directory to a service.
- [Write tools](/build/write-tools/): arguments, results, errors, cost, and retries.
- [Host your tools](/build/host-tools/): in your app or standalone, and across deploys.

See all methods in the [TypeScript SDK reference](/sdk/typescript/readme/).
