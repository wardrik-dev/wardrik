# frozen_string_literal: true

module Wardrik
  module Resources
    # The methods of `client.agents` that aren't one operation each.
    class Agents
      # Reads an agent's current status. The same as `client.agent(id).read`.
      #
      # @param id [String] the agent's ID or name
      # @param conversation [String, nil] one of the agent's conversations
      # @return [Wardrik::Record]
      def retrieve(id, conversation: nil)
        @runner.call("agent.read", {agent: id, conversation: conversation})
      end
    end
  end
end
