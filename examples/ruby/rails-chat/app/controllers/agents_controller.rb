class AgentsController < ApplicationController
  rescue_from Wardrik::APIError, with: :show_deployment_error

  def index
    @agents = current_user.agents.includes(:conversations).order(:id)
  end

  def create
    current_user.agents.start!(name: params.require(:name))
    redirect_to agents_path
  end

  private

  def show_deployment_error(error)
    redirect_to agents_path, alert: "The deployment couldn't create the agent: #{error.message}"
  end
end
