class SessionsController < ApplicationController
  skip_before_action :require_user

  def new
  end

  def create
    user = User.find_or_create_by!(name: params.require(:name).strip)
    session[:user_id] = user.id
    redirect_to agents_path
  end

  def destroy
    reset_session
    redirect_to new_session_path
  end
end
