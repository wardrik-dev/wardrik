Rails.application.routes.draw do
  root "messages#index"

  resource :session, only: %i[new create destroy]
  resources :messages, only: %i[index create] do
    resources :interrupts, only: [] do
      post :approve, on: :member
      post :deny, on: :member
    end
  end

  get "live", to: "live_replies#index", as: :live
  get "live/reply", to: "live_replies#show", as: :live_reply

  get "up", to: "rails/health#show", as: :rails_health_check
end
