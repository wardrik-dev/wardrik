# frozen_string_literal: true

module Wardrik
  # Hooks around a tool's `execute`, with the semantics of Active Job's `before_perform`,
  # `around_perform` and `after_perform`, without needing Active Support.
  #
  #   class RefundTool < ApplicationTool
  #     before_execute :check_limits
  #     around_execute :in_account, if: -> { context.metadata[:account_id] }
  #     after_execute { logger.info("Refunded #{arguments[:order_id]}") }
  #   end
  #
  # - Each hook takes method names or a block, and `if:` or `unless:` with a method name or a proc.
  # - Hooks run in the order they're declared, and a subclass inherits its parent's.
  # - An around hook yields to run what follows it. One that doesn't yield halts the call.
  # - After hooks run only when `execute` returns, in the reverse of the order they're declared.
  # - Tool#deny, Tool#confirm and Tool#halt end the call from any hook. So does `throw :abort` in a
  #   before or around hook, which denies the call.
  #
  # A module can declare hooks for every tool that includes it, with ActiveSupport::Concern's
  # `included` block, or with Ruby's own `self.included`:
  #
  #   module Audited
  #     def self.included(tool)
  #       tool.after_execute { AuditLog.create!(tool: name, call: context.id) }
  #     end
  #   end
  module Callbacks
    KINDS = %i[before around after].freeze
    private_constant :KINDS

    # @api private
    Hook = Data.define(:kind, :name, :block, :if, :unless) do
      def applies?(tool) = Array(self.if).all? { |condition| tool.send(:test_condition, condition) } &&
        Array(self.unless).none? { |condition| tool.send(:test_condition, condition) }
    end

    # Class methods of Wardrik::Tool.
    module ClassMethods
      # Runs before `execute`. Call Tool#deny or Tool#confirm here to keep a tool's rules apart from
      # what it does.
      #
      #   before_execute :check_limits
      #   before_execute { deny "Closed on Sundays." if Date.current.sunday? }
      #
      # @param names [Array<Symbol>] methods to call
      # @param if [Symbol, Proc, Array, nil] runs the hook only when this is true
      # @param unless [Symbol, Proc, Array, nil] runs the hook only when this is false
      # @return [void]
      def before_execute(*names, **conditions, &block) = add_hooks(:before, names, block, **conditions)

      # Runs around `execute`, which runs when the hook yields. A block takes the tool and a proc
      # to call.
      #
      #   around_execute :in_account
      #   around_execute { |_tool, call| Current.set(account: account) { call.call } }
      #
      # @param names [Array<Symbol>] methods to call
      # @return [void]
      def around_execute(*names, **conditions, &block) = add_hooks(:around, names, block, **conditions)

      # Runs after `execute` returns. It doesn't run for a call that was denied, that waits for a
      # confirmation, or that raised.
      #
      # @param names [Array<Symbol>] methods to call
      # @return [void]
      def after_execute(*names, **conditions, &block) = add_hooks(:after, names, block, **conditions)

      # Removes a before hook that a parent class or a module declared, by its method name.
      #
      #   skip_before_execute :check_limits
      #
      # @param names [Array<Symbol>]
      # @param raise [Boolean] whether to raise when no hook has one of the names
      # @return [void]
      # @raise [ArgumentError] when no before hook has one of the names
      def skip_before_execute(*names, raise: true) = skip_hooks(:before, names, raise)

      # Removes an around hook by its method name. See ::skip_before_execute.
      #
      # @return [void]
      def skip_around_execute(*names, raise: true) = skip_hooks(:around, names, raise)

      # Removes an after hook by its method name. See ::skip_before_execute.
      #
      # @return [void]
      def skip_after_execute(*names, raise: true) = skip_hooks(:after, names, raise)

      # @api private
      def execute_hooks
        @execute_hooks ||= []
      end

      private

      def add_hooks(kind, names, block, **conditions)
        unknown = conditions.keys - %i[if unless]
        raise ArgumentError, "A hook takes if: and unless:, not #{unknown.join(", ")}." if unknown.any?

        hooks = names.map { |name| Hook.new(kind:, name:, block: nil, if: conditions[:if], unless: conditions[:unless]) }
        hooks << Hook.new(kind:, name: nil, block:, if: conditions[:if], unless: conditions[:unless]) if block
        execute_hooks.concat(hooks)
      end

      def skip_hooks(kind, names, raise_missing)
        names.each do |name|
          found = execute_hooks.any? { |hook| hook.kind == kind && hook.name == name }
          raise ArgumentError, "#{self.name} has no #{kind}_execute hook named #{name}." if raise_missing && !found

          execute_hooks.reject! { |hook| hook.kind == kind && hook.name == name }
        end
      end
    end

    # @api private
    def self.included(tool)
      tool.extend(ClassMethods)
    end

    private

    def run_execute_hooks(hooks = self.class.execute_hooks, &final)
      hook, *rest = hooks
      return final.call unless hook
      return run_execute_hooks(rest, &final) unless hook.applies?(self)

      case hook.kind
      when :before then run_before(hook) { run_execute_hooks(rest, &final) }
      when :around then run_around(hook) { run_execute_hooks(rest, &final) }
      when :after then run_after(hook) { run_execute_hooks(rest, &final) }
      end
    end

    def run_before(hook)
      aborted = true
      catch(:abort) do
        call_hook(hook)
        aborted = false
      end
      aborted ? abort_call : yield
    end

    def run_around(hook)
      result = nil
      yielded = false
      inner = proc do
        yielded = true
        result = yield
      end
      catch(:abort) { call_hook(hook, inner) }
      yielded ? result : abort_call
    end

    def run_after(hook)
      result = yield
      call_hook(hook)
      result
    end

    def call_hook(hook, inner = nil)
      return send(hook.name, &inner) if hook.name
      return instance_exec(self, inner, &hook.block) if inner

      hook.block.arity.zero? ? instance_exec(&hook.block) : instance_exec(self, &hook.block)
    end

    def test_condition(condition)
      case condition
      when Symbol, String then send(condition)
      when Proc then condition.arity.zero? ? instance_exec(&condition) : instance_exec(self, &condition)
      else condition
      end
    end

    def abort_call
      deny "The #{name} tool refused the call."
    end
  end
end
