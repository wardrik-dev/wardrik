import { Wardrik } from "@wardrik/sdk";
import { z } from "zod";

const wardrik = new Wardrik({ name: "shop" }); // reads WARDRIK_URL

// Agents call this function, and it runs here, in your app.
wardrik.tool({
  name: "find_order",
  description: "Find an order by its number.",
  input: z.object({ number: z.string() }),
  readOnly: true,
  execute: ({ number }) => ({ number, status: "shipped", arrives: "Tuesday" }),
});

const stop = new AbortController();
process.on("SIGTERM", () => stop.abort());
process.on("SIGINT", () => stop.abort());
const working = wardrik.work({ signal: stop.signal });

// The agent is created once. Later runs find it, with its conversations.
const [found] = await wardrik.agents.find("default", { name: "support" });
const { id } =
  found ??
  (await wardrik.agents.create("default", {
    name: "support",
    model: process.env.MODEL ?? "anthropic:claude-haiku-4-5",
    instructions: "Answer questions about orders, in plain words.",
    tools: ["workers/find_order"],
  }));

const reply = await wardrik.agent(id).reply("Where is order 1042?");
console.log(reply.status === "completed" ? reply.text : reply);

await working;
