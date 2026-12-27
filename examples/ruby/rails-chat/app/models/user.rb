class User < ApplicationRecord
  has_many :agents, dependent: :destroy
  has_many :conversations, through: :agents
  has_many :notes, dependent: :destroy

  validates :name, presence: true

  def wardrik
    Wardrik.client.as("user-#{id}")
  end
end
