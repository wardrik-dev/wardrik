class ConversationsController < ApplicationController
  def create
    agent = current_user.agents.find(params[:agent_id])
    redirect_to agent.conversations.create!
  end

  def show
    @conversation = current_user.conversations.find(params[:id])
    @timeline = @conversation.timeline
    @interrupts = @conversation.wardrik.read.interrupts
  end
end
