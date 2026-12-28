# frozen_string_literal: true

require "uri"

module Wardrik
  # A client for one server.
  #
  #   client = Wardrik::Client.new
  #   reply = client.agent("support").reply("What's on fire?")
  #   puts reply.text if reply.completed?
  #
  # The URL defaults to `ENV["WARDRIK_URL"]`, then http://127.0.0.1:4747. The URL can carry the
  # token, such as `https://wdk_...@agents.example.com`, or the token can come from `token:` or
  # `ENV["WARDRIK_TOKEN"]`.
  #
  # Each group of operations is a method that returns its resource, such as `client.agents`,
  # `client.tokens` and `client.interrupts`. Methods take the IDs in the path by position and
  # everything else as keywords.
  class Client
    include Resources::Catalog

    # @return [String] the server's URL, without its token
    attr_reader :url

    # @return [String, nil] the person an app token acts for
    attr_reader :user

    # @param url [String, nil] the server's URL, which can carry the token
    # @param token [String, nil] sent as `Authorization: Bearer`
    # @param user [String, nil] the person an app token acts for, by their ID in your app. Sent as `Wardrik-User`.
    # @param timeout [Numeric] the seconds a request may take
    # @param stream_timeout [Numeric] the seconds a stream may stay quiet before it reconnects
    # @param max_retries [Integer] how many times a request is sent again after the server answers
    #   503 with a `Retry-After` header, waiting the seconds it names. 2 by default.
    # @param name [String] this process's name as a tool worker
    # @param default_tools [#call] returns the tool classes that #work offers when it starts, beside
    #   those added with #tool and #with_tools. Wardrik.client passes `config.tools` and the
    #   policies in `config.policies`.
    # @raise [ArgumentError] without a token, or with a token in both the URL and `token:` or `WARDRIK_TOKEN`
    def initialize(url: nil, token: nil, user: nil, timeout: 60, stream_timeout: 300, max_retries: 2, name: "wardrik-ruby", default_tools: -> { [] })
      @url, @token = split_token(url || ENV.fetch("WARDRIK_URL", "http://127.0.0.1:4747"), token || ENV["WARDRIK_TOKEN"])
      @user = user
      @options = {timeout: timeout, stream_timeout: stream_timeout, max_retries: max_retries, name: name}
      @runner = Runner.new(Http.new(url: @url, token: @token, user: user, timeout: timeout, stream_timeout: stream_timeout, max_retries: max_retries))
      @worker = Worker.new(name, logger: Wardrik.logger)
      @default_tools = default_tools
    end

    # Returns a client that acts for one person, with an app token. Makes no request.
    #
    # An app token acts for the people of its org. Each request names one of them by their ID in
    # your app, and reaches only what that person owns. An operation that takes an owner takes
    # "me" for the person.
    #
    #   client = Wardrik::Client.new(token: ENV.fetch("WARDRIK_APP_TOKEN"))
    #   client.as(current_user.id.to_s).agents.create("me", name: "assistant", model: "anthropic:claude-haiku-4-5")
    #
    # @param user [String] the person's ID in your app
    # @return [Wardrik::Client]
    def as(user)
      self.class.new(url: @url, token: @token, user: user, **@options)
    end

    # Returns everything the deployment holds about the person this client acts for, one line at a
    # time. The first line names the person, and each line after it has a `type`, such as
    # `conversation` or `secret`. A secret's line has its name and kind, never its value. With a
    # block, yields each line; without one, returns an Enumerator that reads the export when it's
    # iterated.
    #
    #   File.open("export.ndjson", "w") do |file|
    #     client.as(current_user.id.to_s).export_data { |line| file.puts(JSON.generate(line.to_h)) }
    #   end
    #
    # @raise [Wardrik::APIConnectionError] if the export ends before its last line, so a loop that
    #   finishes has read the whole export
    # @return [Enumerator<Wardrik::Record>, nil]
    def export_data(&block)
      lines = person.export("me")
      block ? lines.each(&block) && nil : lines
    end

    # Deletes everything the deployment holds about the person this client acts for: their tokens,
    # agents, private conversations, secrets, saved settings, knowledge and workflow runs. Calling it
    # again removes nothing more.
    #
    #   erasure = client.as(current_user.id.to_s).erase_data
    #   erasure.removed.agents # => 1
    #
    # @return [Wardrik::Record] how many of each it removed, under `removed`, and what it kept and
    #   why, under `kept`
    def erase_data
      person.erase("me")
    end

    # Returns an agent, or one of its conversations. Makes no request.
    #
    # @param id [String] the agent's ID or name
    # @param conversation [String, nil] one of the agent's conversations. See Wardrik.new_conversation_id.
    # @return [Wardrik::Agent]
    def agent(id, conversation: nil)
      Agent.new(runner, id, conversation)
    end

    # Runs an operation by its ID, with all its parameters as keywords.
    #
    #   client.run("agent.ask", agent: "support", content: "Hi")
    #
    # @param id [String] the operation's ID from the HTTP API reference
    # @return [Wardrik::Record, Wardrik::Page, Array, String, nil]
    def run(id, **input)
      runner.call(id, input)
    end

    # Offers a block to agents as a tool. The block runs in this process, in a thread of its own,
    # once #work runs.
    #
    #   client.tool("order_status", description: "Return an order's status.", read_only: true,
    #     input: {order_id: {type: "string", description: "The order's ID, such as ord_1234"}}) do |order_id:|
    #     {order_id: order_id, status: "shipped"}
    #   end
    #
    # Agents whose tools include `workers/*`, or `workers/order_status` for this tool alone, can
    # call it. The block takes each argument as a keyword. A required keyword is a required
    # argument, and a keyword with a default is optional. A block that takes `context:` gets the
    # call's Wardrik::ToolContext. Return a string, a hash, an array or nil. Raise an exception to
    # fail the call: the model reads the exception's message.
    #
    # @param name [String] 1 to 55 letters, digits, `_` and `-`
    # @param description [String] what the tool does. The model reads it.
    # @param input [Hash{Symbol => Hash}] the JSON Schema of each argument, by the block's keyword
    # @param title [String, nil] a display name
    # @param read_only [Boolean] says that the tool changes nothing. A call to any other tool waits
    #   for a person's approval, unless the agent's policy allows the call.
    # @param idempotent [Boolean] says that running the tool again with the same idempotency key
    #   has no further effect. If a call is interrupted, the server runs it again only if the tool
    #   is idempotent or read-only.
    # @param open_world [Boolean] says that every result holds content from strangers, such as web
    #   pages or email. A block that returns such content only sometimes calls `context.label("outside")`
    #   on those results instead.
    # @param timeout [Numeric, nil] the seconds the server waits for an answer, 60 by default
    # @param max_result_bytes [Integer, nil] the most bytes of an answer that the model reads,
    #   65,536 by default
    # @return [String] the tool's name
    # @raise [ArgumentError] for a name that isn't allowed, or without a block
    def tool(name, description:, input: {}, title: nil, read_only: false, idempotent: false, open_world: false, timeout: nil, max_result_bytes: nil, &block)
      tool = BlockTool.new(name, description: description, input: input, title: title, read_only: read_only,
        idempotent: idempotent, open_world: open_world, timeout: timeout, max_result_bytes: max_result_bytes, block: block)
      @worker.add(tool)
      tool.name
    end

    # Offers an array of tool classes to agents. Each entry is a Wardrik::Tool subclass or an instance
    # of one. A class gets a new instance for each call; an instance answers every call itself. An
    # object that answers `to_tool` is offered as the tool that `to_tool` returns. `nil` entries are skipped,
    # and `with_tools(nil)` removes every tool.
    #
    #   client.with_tools([LookupOrder, RefundOrder]).work
    #   client.with_tools(ApplicationTool.descendants).work
    #
    # @param tools [Array<Class, Wardrik::Tool, Array, nil>]
    # @return [Wardrik::Client] the client
    # @raise [ArgumentError] for a tool whose name isn't allowed
    def with_tools(*tools)
      @worker.clear if tools == [nil]
      tools.flatten.compact.each { |tool| @worker.add(offer(tool)) }
      self
    end

    # Serves app policies: Wardrik::Policy classes, by the pattern of the calls that each one
    # decides. Agents never get them as tools. See Wardrik::Policy.
    #
    #   client.with_tools([LookupOrder]).with_policies("crm/delete_*" => SubscriberDeletion).work
    #
    # @param policies [Hash{String => Class}]
    # @return [Wardrik::Client] the client
    def with_policies(policies)
      with_tools(Policy.bind(policies))
    end

    # Answers calls to the tools added with #tool and #with_tools, until #stop or the process stops.
    # The client from Wardrik.client also offers `Wardrik.config.tools`: the classes set with
    # `config.tools`, or else every loaded Wardrik::Tool subclass, which in a Rails app includes the
    # classes in `app/tools`. It serves `Wardrik.config.policies` too. Reconnects after a drop. In a Rails app, `bin/tools` and Puma's
    # `plugin :wardrik` call `Wardrik.client.work`.
    #
    # @return [void]
    # @raise [Wardrik::APIStatusError] if the server refuses the token
    def work
      with_tools(@default_tools.call)
      @worker.work(url: @url, token: @token)
    end

    # Returns a Rack app that answers calls to the same tools as #work, one signed HTTP request from
    # the server at a time. Mount it at the URL that the deployment's `workers:` setting names. Use
    # it in place of #work when the server can reach your app and every tool answers within your
    # HTTP timeout.
    #
    #   # config.ru
    #   map("/wardrik/tools") { run client.handler }
    #
    # The app refuses a request that isn't signed with the secret, or was signed more than five
    # minutes ago, with `401`. Each call runs in the thread of its request, and its
    # ToolCall#cancelled? stays false. The client from Wardrik.client also offers
    # `Wardrik.config.tools`, read again for each request. In a Rails app, mount Wardrik.handler.
    #
    # @param secret [String, Array<String>, nil] the secret that the server signs each request
    #   with, which starts with `whsec_`. Pass an array while you rotate it: the app accepts a
    #   request that any of them signed. Defaults to `ENV["WARDRIK_WORKER_SECRET"]`.
    # @return [Wardrik::Handler]
    # @raise [ArgumentError] without a secret
    def handler(secret: nil)
      Handler.new(@worker.name, -> { @worker.tools.merge(offer_defaults) }, secret: secret, logger: Wardrik.logger)
    end

    # Stops #work from another thread. It answers no new calls, waits up to `timeout` seconds for
    # the calls that are running, then disconnects.
    #
    # @param timeout [Numeric] seconds
    # @return [void]
    def stop(timeout: 25)
      @worker.stop(timeout: timeout)
    end

    # Yields each event of some agents whose type is one of `types`, with the cursor after it,
    # until you `break`. Each event arrives at least once, so drop repeats by the event's ID.
    # Without a block, it returns an Enumerator.
    #
    #   client.listen(agents: ["support"], types: ["wardrik.run.completed"], after: saved) do |event, cursor|
    #     save(event, cursor)
    #   end
    #
    #   client.listen(agents: ["support"], types: ["wardrik.run.completed"]).first(10)
    #
    # @param agents [Array<String>] the agents' IDs
    # @param types [Array<String>] the event types
    # @param after [String, nil] the cursor to resume after, or nil for events from now on
    # @yieldparam event [Wardrik::Record]
    # @yieldparam cursor [String] the cursor after the event
    # @return [Enumerator, void] an Enumerator without a block
    def listen(agents:, types:, after: nil)
      return enum_for(:listen, agents: agents, types: types, after: after) unless block_given?

      events = runner.stream("events.list", {agents: agents, types: types, after: after})
      events.each { |event| yield event, events.cursor }
    end

    # @return [String] the client's URL and person, never its token
    def inspect = "#<#{self.class} url=#{@url.inspect} user=#{@user.inspect}>"

    private

    attr_reader :runner

    def offer_defaults
      offers = Array(@default_tools.call).flatten.compact.map { |tool| offer(tool) }
      offers.to_h { |each| [each.name, each] }
    end

    def offer(tool)
      tool = tool.to_tool if tool.respond_to?(:to_tool)
      ToolOffer.new(tool)
    end

    def split_token(url, token)
      parsed = URI(url)
      carried = URI.decode_www_form_component(parsed.password || parsed.user || "")
      raise ArgumentError, "The URL and the token option or WARDRIK_TOKEN both carry a token. Remove one of them." if !carried.empty? && token
      raise ArgumentError, "A token is needed: pass token:, put it in the URL, or set WARDRIK_TOKEN." if carried.empty? && token.nil?
      return [url, token] if carried.empty?

      [url.sub("#{parsed.userinfo}@", ""), carried]
    end
  end

  # Returns a new conversation ID: `conv_` and 16 random base32 characters.
  #
  # @return [String]
  def self.new_conversation_id
    alphabet = "abcdefghijklmnopqrstuvwxyz234567"
    bits = SecureRandom.random_bytes(10).unpack1("B*")
    "conv_#{bits.scan(/.{5}/).map { |chunk| alphabet[chunk.to_i(2)] }.join}"
  end
end
