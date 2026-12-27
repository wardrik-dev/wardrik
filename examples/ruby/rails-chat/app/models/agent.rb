class Agent < ApplicationRecord
  belongs_to :user
  has_many :conversations, dependent: :destroy

  validates :name, presence: true

  # Creates the agent in the deployment, then saves the record with the deployment's ID. Call it on
  # a person's agents, as in `current_user.agents.start!(name: "Notes")`. If the deployment refuses,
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
        "When the person asks you to save a note, call write_file at once without asking first. " \
        "When the person asks what they asked before, call workers__past_questions. " \
        "When the person asks you to forget their questions, call workers__clear_questions at once.",
      tools: [ "files", "workers/past_questions", "workers/clear_questions" ],
      policy: { ask: [ "write_file" ], allow: [ "workers/clear_questions" ] }
    }
  end
  private_class_method :definition
end
