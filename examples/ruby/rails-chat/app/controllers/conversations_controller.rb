class ConversationsController < ApplicationController
  SHOWN = %w[user run].freeze

  def create
    agent = current_user.agents.find(params[:agent_id])
    redirect_to agent.conversations.create!
  end

  def show
    @conversation = current_user.conversations.find(params[:id])
    deployment = @conversation.wardrik
    @items = deployment.timeline.items.select { |item| item.kind.in?(SHOWN) }
    @interrupts = deployment.read.interrupts
  end
end
