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
  # token, as in `https://wdk_...@agents.example.com`, or the token can come from `token:` or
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
    # @raise [ArgumentError] without a token, or with a token in both the URL and `token:` or `WARDRIK_TOKEN`
    def initialize(url: nil, token: nil, user: nil, timeout: 60, stream_timeout: 300)
      @url, @token = split_token(url || ENV.fetch("WARDRIK_URL", "http://127.0.0.1:4747"), token || ENV["WARDRIK_TOKEN"])
      @user = user
      @options = {timeout: timeout, stream_timeout: stream_timeout}
      @runner = Runner.new(Http.new(url: @url, token: @token, user: user, **@options))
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
    # @param id [String] the operation's ID, as the HTTP API reference names it
    # @return [Wardrik::Record, Wardrik::Page, Array, String, nil]
    def run(id, **input)
      runner.call(id, input)
    end

    # Yields each event of some agents whose type is one of `types`, with the cursor after it,
    # until you `break`. Each event arrives at least once, so drop repeats by the event's ID.
    #
    #   client.listen(agents: ["support"], types: ["wardrik.run.completed"], after: saved) do |event, cursor|
    #     save(event, cursor)
    #   end
    #
    # @param agents [Array<String>] the agents' IDs
    # @param types [Array<String>] the event types
    # @param after [String, nil] the cursor to resume after, or nil for events from now on
    # @yieldparam event [Wardrik::Record]
    # @yieldparam cursor [String] the cursor after the event
    def listen(agents:, types:, after: nil)
      events = runner.stream("events.list", {agents: agents, types: types, after: after})
      events.each { |event| yield event, events.cursor }
    end

    def inspect = "#<#{self.class} url=#{@url.inspect} user=#{@user.inspect}>"

    private

    attr_reader :runner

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
