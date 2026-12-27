class Agent < ApplicationRecord
  belongs_to :user
  has_many :conversations, dependent: :destroy

  TOOLS = %w[workers/save_note workers/list_notes workers/delete_notes].freeze

  validates :name, presence: true

  # Creates the agent in the deployment, then saves the record with the deployment's ID. Call it on
  # a person's agents, such as `current_user.agents.start!(name: "Notes")`. If the deployment refuses,
  # the Wardrik error propagates and no record is saved.
  def self.start!(name:)
    agent = new(name: name)
    agent.validate!
    agent.update!(wardrik_id: agent.user.wardrik.agents.create("me", **definition(name)).id)
    agent
  end

  def self.definition(name)
    {
      name: "#{name.parameterize}-#{SecureRandom.hex(4)}",
      display_name: name,
      model: ENV.fetch("WARDRIK_MODEL", "anthropic:claude-haiku-4-5"),
      instructions: "You are a helpful assistant. Answer in plain words. " \
        "When the person asks you to note something, call workers__save_note. " \
        "When the person asks about their notes, call workers__list_notes. " \
        "When the person asks you to delete their notes, call workers__delete_notes at once.",
      tools: TOOLS,
      policy: { allow: TOOLS }
    }
  end
  private_class_method :definition
end
