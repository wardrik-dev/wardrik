# frozen_string_literal: true

require "json"

module Wardrik
  # One argument of a tool, which Tool.parameter declares.
  #
  #   parameter :ids, type: :array, of: :integer, description: "The orders' IDs"
  class Parameter
    TYPES = {"integer" => "integer", "int" => "integer", "number" => "number", "float" => "number",
             "double" => "number", "boolean" => "boolean", "array" => "array", "object" => "object"}.freeze
    private_constant :TYPES

    # @return [Symbol] the argument's name
    attr_reader :name

    # @return [String, Symbol] its JSON type, such as "string", :integer or "array"
    attr_reader :type

    # @return [String, nil] what the model reads about it
    attr_reader :description

    # @return [Boolean] whether the model must give it
    attr_reader :required

    # @return [String, Symbol, nil] the type of each item of an array, "string" when not given
    attr_reader :of

    # @param name [Symbol]
    # @param type [String, Symbol]
    # @param description [String, nil]
    # @param required [Boolean]
    # @param of [String, Symbol, nil] the type of each item, for an array
    # @raise [ArgumentError] when `of:` is given for a type that isn't an array
    def initialize(name, type: "string", description: nil, required: true, of: nil)
      @name = name
      @type = type
      @description = description
      @required = required
      @of = of
      return unless of && json_type != "array"

      raise ArgumentError, "The parameter #{name} has type #{type}, so it can't take of:. Give it type: :array, or remove of:."
    end

    # @return [Hash] the argument's JSON Schema
    def to_schema
      schema = {"type" => json_type, "description" => description}.compact
      (json_type == "array") ? schema.merge("items" => {"type" => TYPES.fetch(of.to_s, "string")}) : schema
    end

    private

    def json_type = TYPES.fetch(type.to_s, "string")
  end

  # A tool that agents call: a class whose `execute` runs in your app, with your app's code and
  # database.
  #
  #   class LookupOrder < Wardrik::Tool
  #     description "Finds an order by its number"
  #     read_only
  #
  #     def execute(number:)
  #       Order.find_by!(number:).slice(:number, :status, :total)
  #     end
  #   end
  #
  # ::description, ::parameter and ::parameters describe the tool to the model. ::title,
  # ::read_only, ::idempotent, ::open_world, ::timeout and ::max_result_bytes set what the
  # deployment reads about the tool.
  #
  # When no parameters are declared, the arguments come from `execute`'s keywords: a required
  # keyword is a required string, and a keyword with a default is optional. Declare a parameter to
  # give it a type or a description.
  #
  # `execute` returns the result: a String, a Hash, an Array or nil. A raised exception fails the
  # call, and the model reads its message, unless a ::rescue_from handler returns a result instead.
  #
  # A tool keeps its rules in hooks, apart from what it does. #deny refuses a call, and #confirm has
  # a person confirm it first:
  #
  #   class RefundTool < ApplicationTool
  #     before_execute :check_limits
  #
  #     def execute(order_id:, amount:)
  #       Refund.create!(order_id:, amount:)
  #     end
  #
  #     private
  #
  #     def check_limits
  #       deny "Refunds over $5,000 aren't allowed." if arguments[:amount] > 5_000
  #       confirm "Refund $#{arguments[:amount]} on #{arguments[:order_id]}?" if arguments[:amount] > 500
  #     end
  #   end
  #
  # See Wardrik::Callbacks for ::before_execute, ::around_execute and ::after_execute.
  class Tool
    include Callbacks

    KEYWORD_PARAMETER_KINDS = %i[keyreq key].freeze
    TOOL_CALL_KEYWORD = :tool_call
    HALT = :wardrik_tool_halt
    CALL = :wardrik_tool_call
    ARGUMENTS = :wardrik_tool_arguments
    NAME = /\A[A-Za-z0-9_-]{1,55}\z/
    UNDERSCORE_BOUNDARY = /(?<=[a-z\d])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])/

    Halt = Data.define(:outcome)
    private_constant :KEYWORD_PARAMETER_KINDS, :TOOL_CALL_KEYWORD, :HALT, :CALL, :ARGUMENTS, :UNDERSCORE_BOUNDARY, :Halt

    INHERITED = %i[@description @namespace @namespace_description @parameters_schema_definition
      @requires_approval @approval_resolver @deferred @exclusive @background @max_run_time
      @inline_limit @timeout @title @read_only @idempotent @open_world @max_result_bytes].freeze
    private_constant :INHERITED

    class << self
      # @api private
      def inherited(subclass)
        super
        subclass.instance_variable_set(:@declared_parameters, declared_parameters.dup)
        subclass.instance_variable_set(:@provider_options, provider_options.dup)
        subclass.instance_variable_set(:@rescue_handlers, [])
        subclass.instance_variable_set(:@execute_hooks, execute_hooks.dup)
        INHERITED.each { |ivar| subclass.instance_variable_set(ivar, instance_variable_get(ivar)) }
      end

      # Returns the name the model calls the tool by, from the class's name: underscored, reduced
      # to ASCII, with a trailing "_tool" removed. Override it to choose another name.
      #
      #   LookupOrderTool.tool_name  # => "lookup_order"
      #
      # @return [String]
      def tool_name
        normalized = name.to_s.dup.force_encoding("UTF-8").unicode_normalize(:nfkd)
        ascii = normalized.encode("ASCII", replace: "").gsub(/[^a-zA-Z0-9_-]/, "-")
        ascii.gsub(UNDERSCORE_BOUNDARY, "_").downcase.delete_suffix("_tool")
      end

      # Sets what the model reads about the tool, or returns it.
      #
      # @param text [String, nil]
      # @return [String, nil]
      def description(text = nil)
        return @description unless text

        @description = text
      end

      # Puts the tool in a namespace, or returns its namespace. The model calls the tool
      # `<namespace>_<name>`. `description:` says what the namespace's tools are for.
      #
      # @param value [String, Symbol, nil]
      # @return [String, nil]
      def namespace(value = (get = true), description: nil)
        return @namespace if get

        @namespace = value&.to_s
        @namespace_description = description
        @namespace
      end

      # @return [String, nil] what the namespace's tools are for
      attr_reader :namespace_description

      # Declares an argument. `type:` is "string" by default, and `required:` is true by default.
      # The keywords of `execute` are arguments without a declaration, so declare only those that
      # need a type or a description. A keyword without a default stays required.
      #
      #   parameter :units, type: :string, description: "metric or imperial", required: false
      #   parameter :ids, type: :array, of: :integer
      #
      # `of:` gives the type of each item of an array, "string" by default.
      #
      # @param name [Symbol]
      # @return [Wardrik::Parameter]
      def parameter(name, **)
        declared_parameters[name] = Parameter.new(name, **)
      end

      # @api private
      def declared_parameters
        @declared_parameters ||= {}
      end

      # Sets the JSON Schema of the arguments: a Hash, an object or class that answers
      # `to_json_schema`, or a block in the DSL of the schematist gem, which this needs then.
      #
      #   parameters do
      #     string :start, description: "ISO 8601 start time"
      #     array :people, of: :string
      #   end
      #
      # @return [Class] the tool class
      # @raise [ArgumentError] without a schema or a block
      def parameters(schema = nil, &block)
        raise ArgumentError, "parameters takes a schema or a block. Declare one argument with parameter." if schema.nil? && block.nil?

        @parameters_schema_definition = [schema, block]
        self
      end

      # @api private
      attr_reader :parameters_schema_definition

      # Says that a call waits for a person's approval. That is the default: a call to a tool that
      # isn't ::read_only waits unless the agent's policy allows it.
      #
      # A block decides per call: given the arguments, it returns whether a person must confirm the
      # call. It runs as a ::before_execute hook that calls #confirm.
      #
      #   requires_approval { |amount:, **| amount > 500 }
      #
      # @return [true]
      def requires_approval(&resolver)
        before_execute { confirm "Run #{title || name}?" if approval_required?(resolver) } if resolver
        @approval_resolver = resolver
        @requires_approval = true
      end

      # @return [Boolean] whether ::requires_approval was declared
      def requires_approval? = @requires_approval || false

      # @api private
      attr_reader :approval_resolver

      # Runs the tool's calls one at a time in this process. Other tools still run side by side.
      #
      # @return [true]
      def exclusive
        @exclusive = true
      end

      # @return [Boolean]
      def exclusive? = @exclusive || false

      # Marks the tool to run in the background. It has no effect: a call is answered when `execute`
      # returns.
      #
      # @return [true]
      def background
        @background = true
      end

      # @return [Boolean]
      def background? = @background || false

      # Sets a run time, or returns it. It has no effect. Use ::timeout to limit a call.
      #
      # @param seconds [Numeric, nil]
      # @return [Numeric, nil]
      def max_run_time(seconds = nil)
        @max_run_time = seconds if seconds
        @max_run_time
      end

      # Sets options for a model provider, or returns them. They are kept, and the server doesn't
      # send them.
      #
      # @param options [Hash]
      # @return [Hash, Class]
      def provider_options(options = (get = true))
        return @provider_options ||= {} if get
        raise ArgumentError, "provider_options does not accept nil" if options.nil?

        @provider_options = options.to_h
        self
      end

      # Marks the tool to load later. It has no effect: the deployment decides which tools an agent
      # sees first.
      #
      # @return [true]
      def defer
        @deferred = true
      end

      # @return [Boolean]
      def deferred? = @deferred || false

      # Sets how many characters of a result the model reads, or returns it. A longer result keeps
      # its start and end. `false` sends results whole, up to the deployment's own limit.
      #
      # @param characters [Integer, false]
      # @return [Integer, false, nil]
      def inline_limit(characters = (get = true))
        return @inline_limit if get
        valid = characters == false || (characters.is_a?(Integer) && characters.positive?)
        raise ArgumentError, "inline_limit takes a positive number of characters or false" unless valid

        @inline_limit = characters
      end

      # Sets how many seconds the server waits for a call, or returns it. 60 seconds by default.
      # `false` waits up to the deployment's limit. A call that isn't answered in time is
      # cancelled.
      #
      #   timeout 10
      #   timeout 2.minutes
      #
      # @param seconds [Numeric, ActiveSupport::Duration, false]
      # @return [Numeric, false, nil]
      def timeout(seconds = (get = true))
        return @timeout if get
        raise ArgumentError, "timeout takes a positive number of seconds or false" unless seconds == false || Tool.seconds?(seconds)

        @timeout = seconds
      end

      # @api private
      def seconds?(seconds)
        seconds.respond_to?(:to_f) && seconds.to_f.finite? && seconds.to_f.positive?
      end

      # Sets the name people see for the tool, or returns it.
      #
      # @param text [String, nil]
      # @return [String, nil]
      def title(text = nil)
        return @title unless text

        @title = text
      end

      # Says that the tool changes nothing. Its calls run without an approval, and the server runs a
      # call again after a drop.
      #
      # @return [true]
      def read_only
        @read_only = true
      end

      # @return [Boolean]
      def read_only? = @read_only || false

      # Says that a call that runs again with the same ToolCall#id has no further effect, so the
      # server runs a call again after a drop.
      #
      # @return [true]
      def idempotent
        @idempotent = true
      end

      # @return [Boolean]
      def idempotent? = @idempotent || false

      # Says that every result holds content from strangers, such as web pages or email. After such
      # a result, the agent's gated calls need a person's approval, unless the policy lists them
      # under `allow_after`. A tool that returns such content only sometimes calls #label on those
      # results instead.
      #
      # @return [true]
      def open_world
        @open_world = true
      end

      # @return [Boolean]
      def open_world? = @open_world || false

      # Sets the most bytes of a result that the model reads, or returns it. 65,536 by default. A
      # longer result keeps its start and end.
      #
      #   max_result_bytes 16.kilobytes
      #
      # @param bytes [Integer]
      # @return [Integer, nil]
      def max_result_bytes(bytes = (get = true))
        return @max_result_bytes if get
        raise ArgumentError, "max_result_bytes takes a positive number of bytes" unless bytes.is_a?(Integer) && bytes.positive?

        @max_result_bytes = bytes
      end

      # Handles exceptions that a call raises. The handler's value is the call's result, so the
      # model reads it. Name a method with `with:`, or give a block; either runs on the tool.
      # Handlers are searched from the last declared, and a class's own before its parent's.
      #
      #   rescue_from ActiveRecord::RecordNotFound do |error|
      #     {error: "No such record: #{error.message}"}
      #   end
      #
      # @param exception_classes [Array<Class, String>]
      # @param with [Symbol, nil]
      def rescue_from(*exception_classes, with: nil, &block)
        raise ArgumentError, "rescue_from needs a handler: pass with: or a block" unless with || block
        raise ArgumentError, "rescue_from takes with: or a block, not both" if with && block

        exception_classes.flatten.each { |klass| rescue_handlers << [klass, with || block] }
      end

      # @api private
      def rescue_handlers
        @rescue_handlers ||= []
      end

      # @api private
      def rescue_handler_for(exception)
        rescue_handlers.reverse_each do |klass, handler|
          resolved = klass.is_a?(String) ? Object.const_get(klass, false) : klass
          return handler if exception.is_a?(resolved)
        rescue NameError
          next
        end
        superclass.rescue_handler_for(exception) if superclass.respond_to?(:rescue_handler_for)
      end

      # @api private
      def lock
        @lock ||= Mutex.new
      end

      # The tool classes that are loaded and can be offered: named, still the class that their name
      # names, and with an `execute` of their own or inherited from a tool that has one. A class
      # that a Rails app reloaded away keeps its name until it is garbage collected, so its name
      # names the new class instead. Wardrik::Policy and its subclasses are never offered as tools.
      #
      # @api private
      def offerable
        subclasses.flat_map(&:list_offerable)
          .select { |klass| current?(klass) && klass.instance_method(:execute).owner != Tool }
          .uniq
      end

      # Lists the class and its subclasses for ::offerable.
      #
      # @api private
      def list_offerable = [self, *subclasses.flat_map(&:list_offerable)]

      private

      def current?(klass)
        klass.name && Object.const_defined?(klass.name) && Object.const_get(klass.name).equal?(klass)
      end
    end

    # @return [String] the name the model calls the tool by. See ::tool_name.
    def name = self.class.tool_name

    # @return [String, nil] the tool's namespace. See ::namespace.
    def namespace = self.class.namespace

    # @return [String] the name with its namespace, which is the name the model sees
    def qualified_name = namespace ? "#{namespace}_#{name}" : name

    # @return [String, nil] the tool's description. See ::description.
    def description = self.class.description

    # @return [Boolean] whether the class declared ::requires_approval
    def requires_approval?(_tool_call = nil) = self.class.requires_approval?

    # @return [Boolean]
    def exclusive? = self.class.exclusive?

    # @return [Boolean]
    def background? = self.class.background?

    # @return [Integer, false, nil]
    def inline_limit = self.class.inline_limit

    # @return [Numeric, false, nil]
    def timeout = self.class.timeout

    # @return [Hash]
    def provider_options = self.class.provider_options

    # @return [Wardrik::Tool] the tool
    def defer
      @deferred = true
      self
    end

    # @return [Boolean]
    def deferred? = @deferred || self.class.deferred?

    # @return [String, nil]
    def title = self.class.title

    # @return [Boolean]
    def read_only? = self.class.read_only?

    # @return [Boolean]
    def idempotent? = self.class.idempotent?

    # @return [Boolean]
    def open_world? = self.class.open_world?

    # @return [Integer, nil]
    def max_result_bytes = self.class.max_result_bytes

    # The call that is running, inside `execute`: its ID, arguments, agent and run, and a way to
    # report its cost.
    #
    #   def execute(amount:)
    #     Refunds.issue!(amount, key: context.id)
    #   end
    #
    # @return [Wardrik::ToolCall, nil] nil outside a call
    def context = Fiber[CALL]

    # The arguments of the call that is running, in a frozen Hash with Symbol keys. Read them inside
    # `execute` and its hooks.
    #
    #   before_execute { deny "Too much." if arguments[:amount] > 5_000 }
    #
    # @return [Hash{Symbol => Object}] empty outside a call
    def arguments = Fiber[ARGUMENTS] || {}.freeze

    # Refuses the call. The model reads `reason` as the call's denial. It works from `execute` and
    # from any hook, and nothing after it runs.
    #
    #   deny "Refunds over $5,000 aren't allowed." if amount > 5_000
    #
    # @param reason [String]
    def deny(reason)
      throw HALT, Halt.new(Outcome.denied(reason.to_s))
    end

    # Has a person confirm the call before it carries on, showing them `message`, unless they
    # already did.
    #
    # The first time, nothing after it runs, and the call waits for the person. If they approve, the
    # deployment sends the call again with the same ToolCall#id, ToolCall#confirmed? is true, and
    # `confirm` returns. If they deny, the model reads their reason. Code before `confirm` runs on
    # both runs, so call it before the tool changes anything: from a ::before_execute hook, or at
    # the top of `execute`.
    #
    #   confirm "Refund $#{amount} on #{order_id}?" if amount > 500
    #
    # Pass `phrase:` for a call that can't be undone. The person must type the phrase to approve
    # the call, and every surface that approves calls asks for it.
    #
    #   confirm "Delete #{ids.size} contacts? This can't be undone.", phrase: "DELETE" if ids.size > 100
    #
    # @param message [String]
    # @param phrase [String, nil] what the person types to approve the call
    # @return [nil]
    def confirm(message, phrase: nil)
      throw HALT, Halt.new(Outcome.confirm(message.to_s, phrase: phrase&.to_s)) unless context&.confirmed?
    end

    # Labels the call's result, such as `"outside"` for content from strangers: an email body, a
    # web page or a file that someone uploaded. After a result labelled `"outside"`, the agent's
    # gated calls need a person's approval, unless the policy lists them under `allow_after`. Label
    # a result only when it holds such content. To label every result of the tool, use
    # ::open_world.
    #
    #   label "outside" if email.from_customer?
    #
    # @param name [String]
    # @return [nil]
    def label(name)
      context&.label(name)
      nil
    end

    # Returns the JSON Schema of the arguments, declared or read from `execute`'s keywords.
    #
    # @return [Hash]
    def parameters_schema
      @parameters_schema ||= read_parameters_schema
    end

    # Runs the tool with keyword arguments, after checking them against `execute`, with its hooks.
    # Returns `{error: "Invalid tool arguments: ..."}` when they don't fit, `{error: reason}` for a
    # denied call, and `{confirmation: message}` for a call that waits for a person, with `phrase:`
    # when the person must type a phrase. Exceptions
    # reach you. Pass `tool_call:` to set #context. To test a tool, see Wardrik::Testing.
    #
    #   LookupOrder.new.call(number: "R1042")
    #   LookupOrder.new.call(tool_call: Wardrik::ToolCall.new(agent: "agt_1"), number: "R1042")
    #
    # @return [Object] what `execute` returns
    def call(tool_call: nil, **arguments)
      outcome = perform(arguments, tool_call || ToolCall.new(name:, arguments:))
      return outcome.value if outcome.ok?
      return {confirmation: outcome.message, phrase: outcome.phrase}.compact if outcome.confirm?

      {error: outcome.reason || outcome.error}
    end

    # Runs the tool. Subclasses define it, with a keyword for each argument. A `tool_call:` keyword
    # gets the Wardrik::ToolCall, and isn't an argument the model gives.
    def execute(...)
      raise NotImplementedError, "Subclasses must implement #execute"
    end

    # Ends the call with `result`, from anywhere inside `execute`.
    #
    #   halt "Filed as #{category}"
    def halt(result = nil)
      throw HALT, Halt.new(Outcome.ok(result))
    end

    # Reports progress. It has no effect: the deployment doesn't show progress yet.
    #
    # @return [nil]
    def progress(_message = nil, value: nil, total: nil) = nil

    # A tool can't ask the person questions while it runs. Use the agent's policy to ask for an
    # approval instead.
    #
    # @raise [Wardrik::InputRequiredError]
    def ask(message, **)
      raise InputRequiredError, "The tool #{name} asked #{message.inspect}, but a tool can't ask questions while it runs."
    end

    # A call is answered when `execute` returns, so this is never called.
    #
    # @raise [NotImplementedError]
    def resume(_task, **)
      raise NotImplementedError, "A tool's call is answered when execute returns, so resume isn't called."
    end

    # @api private
    def describe
      limits = {"timeoutMs" => timeout ? (timeout.to_f * 1000).round : nil, "maxResultBytes" => max_result_bytes || inline_limit || nil}
      {
        "name" => qualified_name,
        "title" => title,
        "description" => description,
        "inputSchema" => parameters_schema,
        "annotations" => {"readOnlyHint" => read_only?, "idempotentHint" => idempotent?, "openWorldHint" => open_world?},
        "_meta" => limits.compact.then { |meta| meta.empty? ? nil : meta }
      }.compact
    end

    # Answers a call from the server, with MCP's `CallToolResult`. It runs inside the configured
    # Configuration#executor, and is instrumented as `execute.wardrik`. An exception that no
    # ::rescue_from handler catches fails the call, and goes to Configuration#on_error.
    #
    # @api private
    def answer(arguments, tool_call)
      outcome = Wardrik.config.wrap { instrument(tool_call) { perform_reporting(arguments, tool_call) } }
      outcome.to_result(tool_call)
    end

    # Runs a call with its hooks and handlers, and returns what it came to. Exceptions that no
    # ::rescue_from handler catches reach you.
    #
    # @api private
    # @return [Wardrik::Outcome]
    def perform(arguments, tool_call)
      given = arguments.transform_keys(&:to_sym)
      problem = check_keywords(given)
      return Outcome.failed("Invalid tool arguments: #{problem}") if problem

      outcome = within(tool_call, given) do
        exclusive? ? self.class.lock.synchronize { settle(given, tool_call) } : settle(given, tool_call)
      end
      outcome.label(tool_call.labels)
    end

    private

    def perform_reporting(arguments, tool_call)
      perform(arguments, tool_call)
    rescue => e
      Wardrik.config.on_error&.call(e, tool_call)
      Outcome.failed(e.message.empty? ? e.class.name : e.message, exception: e)
    end

    def instrument(tool_call)
      return yield unless defined?(ActiveSupport::Notifications)

      ActiveSupport::Notifications.instrument("execute.wardrik", tool: self, context: tool_call) do |payload|
        yield.tap { |outcome| describe_outcome(payload, outcome) }
      end
    end

    def describe_outcome(payload, outcome)
      payload[:outcome] = outcome.status
      return unless outcome.exception

      payload[:exception] = [outcome.exception.class.name, outcome.exception.message]
      payload[:exception_object] = outcome.exception
    end

    def settle(given, tool_call)
      given = given.merge(TOOL_CALL_KEYWORD => tool_call) if takes_tool_call?
      halt = catch(HALT) { return Outcome.ok(run_with_handlers(given)) }
      halt.outcome
    end

    def within(tool_call, given)
      previous = [Fiber[CALL], Fiber[ARGUMENTS]]
      Fiber[CALL] = tool_call
      Fiber[ARGUMENTS] = given.freeze
      yield
    ensure
      Fiber[CALL], Fiber[ARGUMENTS] = previous
    end

    def run_with_handlers(given)
      run_execute_hooks { execute(**given) }
    rescue => e
      handler = self.class.rescue_handler_for(e)
      raise unless handler

      handler.is_a?(Proc) ? instance_exec(e, &handler) : send(handler, e)
    end

    def approval_required?(resolver)
      takes_keywords = resolver.parameters.any? { |kind, _| %i[key keyreq keyrest].include?(kind) }
      takes_keywords ? instance_exec(**arguments, &resolver) : instance_exec(arguments, &resolver)
    end

    def takes_tool_call?
      method(:execute).parameters.any? { |kind, param| param == TOOL_CALL_KEYWORD && KEYWORD_PARAMETER_KINDS.include?(kind) }
    end

    def keyword_signature
      keywords = method(:execute).parameters.reject { |_, param| param == TOOL_CALL_KEYWORD }
      required = keywords.filter_map { |kind, param| param if kind == :keyreq }
      optional = keywords.filter_map { |kind, param| param if kind == :key }
      [required, optional, keywords.any? { |kind, _| kind == :keyrest }]
    end

    def check_keywords(given)
      required, optional, open = keyword_signature
      missing = (required - given.keys).first
      return "missing keyword: #{missing}" if missing
      return nil if open

      unknown = (given.keys - required - optional).first
      "unknown keyword: #{unknown}" if unknown
    end

    def read_parameters_schema
      schema, block = self.class.parameters_schema_definition
      return stringify(resolve_schema(schema, block)) if schema || block

      schema_from(merge_parameters)
    end

    def merge_parameters
      required, = keyword_signature
      inferred_parameters.merge(self.class.declared_parameters) do |name, _inferred, declared|
        required.include?(name) ? require_parameter(declared) : declared
      end
    end

    def require_parameter(param)
      Parameter.new(param.name, type: param.type, description: param.description, required: true, of: param.of)
    end

    def inferred_parameters
      required, optional, = keyword_signature
      (required + optional).to_h { |param| [param, Parameter.new(param, required: required.include?(param))] }
    end

    def schema_from(parameters)
      properties = parameters.to_h { |param_name, param| [param_name.to_s, param.to_schema] }
      required = parameters.select { |_, param| param.required }.keys.map(&:to_s)
      {"type" => "object", "properties" => properties, "required" => required, "additionalProperties" => false}
    end

    def resolve_schema(schema, block)
      return schema_from_block(block) if block
      return extract(schema.to_json_schema) if schema.respond_to?(:to_json_schema)
      return extract(schema.new.to_json_schema) if schema.is_a?(Class) && schema.method_defined?(:to_json_schema)

      schema
    end

    def schema_from_block(block)
      require "schematist"
      extract(Schematist::Schema.create(&block).new.to_json_schema)
    rescue LoadError
      raise Error, "The tool #{name} declares parameters with a block, which needs the schematist gem. Add it to your Gemfile."
    end

    def extract(schema) = schema[:schema] || schema["schema"] || schema

    def stringify(value)
      case value
      when Hash then value.to_h { |key, each| [key.to_s, stringify(each)] }
      when Array then value.map { |each| stringify(each) }
      when Symbol then value.to_s
      else value
      end
    end
  end
end
