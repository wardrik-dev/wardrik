# frozen_string_literal: true

module Wardrik
  # A JSON object from the API. Read a field as a method or with `[]`, by symbol or string:
  #
  #   agent = client.agents.retrieve("support")
  #   agent.status        # => "idle"
  #   agent[:status]      # => "idle"
  #   agent.to_h          # => {status: "idle", ...}
  #
  # A field whose name is also a method of every object, such as `hash` or `method`, can be read
  # only with `[]`.
  class Record
    # @api private
    def self.wrap(value)
      case value
      when Hash then new(value)
      when Array then value.map { |each| wrap(each) }
      else value
      end
    end

    # @param fields [Hash] the parsed JSON object
    def initialize(fields)
      @fields = fields.to_h { |key, value| [key.to_s, Record.wrap(value)] }
    end

    # @param key [String, Symbol]
    # @return [Object, nil] the field's value
    def [](key) = @fields[key.to_s]

    # @param key [String, Symbol]
    # @return [Boolean] whether the object has the field
    def key?(key) = @fields.key?(key.to_s)

    # @param keys [Array<String, Symbol>]
    # @return [Object, nil] the value at the path, or nil if a field on the way is missing
    def dig(*keys)
      keys.reduce(self) do |value, key|
        break nil unless value.respond_to?(:[])

        value[key]
      end
    end

    # @return [Array<Symbol>] the field names
    def keys = @fields.keys.map(&:to_sym)

    # @return [Hash{Symbol => Object}] the fields, with nested objects as hashes too
    def to_h
      @fields.to_h { |key, value| [key.to_sym, Record.unwrap(value)] }
    end
    alias_method :to_hash, :to_h

    # @return [String] the JSON object
    def to_json(*) = to_h.to_json(*)

    # Says whether another record has the same fields.
    #
    # @return [Boolean]
    def ==(other) = other.is_a?(Record) && other.to_h == to_h

    # @return [String] the record's class and fields
    def inspect = "#<#{self.class} #{to_h.inspect}>"

    def respond_to_missing?(name, include_private = false) = @fields.key?(name.to_s) || super

    def method_missing(name, *args)
      return super unless args.empty? && @fields.key?(name.to_s)

      @fields[name.to_s]
    end

    # @api private
    def self.unwrap(value)
      case value
      when Record then value.to_h
      when Array then value.map { |each| unwrap(each) }
      else value
      end
    end
  end
end
