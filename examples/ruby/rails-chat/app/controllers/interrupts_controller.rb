class InterruptsController < ApplicationController
  before_action :find_conversation

  def approve
    @conversation.approve(params[:id], phrase: params[:phrase])
    head :no_content
  rescue Wardrik::InvalidRequestError => e
    render plain: e.message, status: :unprocessable_entity
  end

  def deny
    @conversation.deny(params[:id])
    head :no_content
  end

  private

  def find_conversation
    @conversation = current_user.conversations.find(params[:conversation_id])
  end
end
