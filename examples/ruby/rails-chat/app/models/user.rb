class User < ApplicationRecord
  has_many :agents, dependent: :destroy
  has_many :conversations, through: :agents
  has_many :messages, through: :conversations

  validates :name, presence: true

  def wardrik
    Wardrik::Client.new(url: Rails.configuration.x.wardrik_app_url).as("user-#{id}")
  end
end
