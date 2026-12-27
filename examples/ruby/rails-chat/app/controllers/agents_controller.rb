class AgentsController < ApplicationController
  def index
    @agents = current_user.agents.includes(:conversations).order(:id)
  end

  def create
    current_user.agents.create!(name: params.require(:name))
    redirect_to agents_path
  end
end
