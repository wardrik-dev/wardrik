class Agent < ApplicationRecord
  belongs_to :user
  has_many :conversations, dependent: :destroy

  validates :name, presence: true

  before_validation :create_in_deployment, on: :create

  private

  def create_in_deployment
    return if wardrik_id.present? || name.blank?

    self.wardrik_id = user.wardrik.agents.create("me", **definition).id
  end

  def definition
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
end
