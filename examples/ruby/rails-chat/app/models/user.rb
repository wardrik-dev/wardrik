class User < ApplicationRecord
  has_many :messages, dependent: :destroy

  validates :name, presence: true

  def wardrik
    Wardrik::Client.new(url: Rails.configuration.x.wardrik_app_url).as("user-#{id}")
  end

  def agent
    wardrik.agent(agent_id || create_agent)
  end

  private

  def create_agent
    found = wardrik.agents.find("me", name: agent_name).first
    id = found ? found.id : wardrik.agents.create("me", **agent_definition).id
    update!(agent_id: id)
    id
  end

  def agent_name = "assistant-#{id}"

  def agent_definition
    {
      name: agent_name,
      display_name: "Assistant",
      model: ENV.fetch("WARDRIK_MODEL", "anthropic:claude-haiku-4-5"),
      instructions: "You are a helpful assistant. Answer in plain words. " \
        "When the person asks you to save a note, call write_file at once without asking first. " \
        "When the person asks what they asked before, call workers__past_questions.",
      tools: [ "files", "workers/past_questions" ],
      policy: { ask: [ "write_file" ] }
    }
  end
end
