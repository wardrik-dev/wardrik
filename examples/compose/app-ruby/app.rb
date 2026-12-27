require "wardrik"

$stdout.sync = true
client = Wardrik::Client.new(name: "shop")

client.tool("find_order", description: "Find an order by its number.", read_only: true,
  input: {number: {type: "string"}}) do |number:|
  {number: number, status: "shipped", arrives: "Tuesday"}
end

working = Thread.new { client.work }

support = client.agents.find("default", name: "support").first ||
  client.agents.create("default",
    name: "support",
    model: ENV.fetch("MODEL", "anthropic:claude-haiku-4-5"),
    instructions: "Answer questions about orders, in plain words.",
    tools: ["workers/find_order"])

reply = client.agent(support.id).reply("Where is order 1042?")
puts reply.completed? ? reply.text : reply.inspect

working.join
