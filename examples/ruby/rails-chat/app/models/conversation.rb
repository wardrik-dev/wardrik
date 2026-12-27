class Conversation < ApplicationRecord
  belongs_to :agent
  has_many :messages, dependent: :destroy

  attribute :wardrik_id, default: -> { Wardrik.new_conversation_id }

  def wardrik = agent.user.wardrik.agent(agent.wardrik_id, conversation: wardrik_id)
end
