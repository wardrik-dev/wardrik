# frozen_string_literal: true

module Wardrik
  # A list that the API answers a page at a time. Iterating it fetches the next page when it needs
  # one, so `first(10)` makes as few requests as it can:
  #
  #   client.agents.list.each { |agent| puts agent.name }
  #   client.agents.list(limit: 50).first(10)
  class Page
    include Enumerable

    # @return [Array<Wardrik::Record>] this page's items
    attr_reader :data

    # @return [String, nil] the cursor of the next page, or nil after the last page
    attr_reader :next_cursor

    # @api private
    def initialize(runner, id, input, answer)
      @runner = runner
      @id = id
      @input = input
      @data = Record.wrap(answer.fetch(OPERATIONS.fetch(id)[:page]))
      @next_cursor = answer["next"]
    end

    # @return [Boolean] whether another page follows
    def next_page? = !@next_cursor.nil?

    # @return [Wardrik::Page, nil] the next page, or nil after the last page
    def next_page
      return nil unless next_page?

      @runner.call(@id, @input.merge(after: @next_cursor))
    end

    # Yields each item of this page and of every page after it.
    # @yieldparam item [Wardrik::Record]
    def each(&block)
      return enum_for(:each) unless block

      page = self
      while page
        page.data.each(&block)
        page = page.next_page
      end
    end
    alias_method :auto_paging_each, :each
  end
end
