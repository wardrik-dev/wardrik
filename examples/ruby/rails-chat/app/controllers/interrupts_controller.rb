class InterruptsController < ApplicationController
  before_action :find_message

  def approve
    @message.conversation.wardrik.approve(params[:id])
    @message.answer(params[:id])
    head :no_content
  end

  def deny
    @message.conversation.wardrik.deny(params[:id], reason: "The person denied it.")
    @message.answer(params[:id])
    head :no_content
  end

  private

  def find_message
    @message = current_user.messages.find(params[:message_id])
  end
end
