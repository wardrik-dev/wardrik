Rails.application.routes.draw do
  root "agents#index"

  resource :session, only: %i[new create destroy]

  resources :agents, only: %i[index create] do
    resources :conversations, only: %i[create show], shallow: true do
      resources :messages, only: %i[index create]
      resources :interrupts, only: [], shallow: false do
        post :approve, on: :member
        post :deny, on: :member
      end
      resource :live_reply, only: %i[new show]
    end
  end

  get "up", to: "rails/health#show", as: :rails_health_check
end
