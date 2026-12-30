Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  namespace :api do
    namespace :v1 do
      get "current-user", to: "users#current_user"
      patch "onboard", to: "users#onboard"
      patch "update-user", to: "users#update_user"
      resources :cars
      resources :chats, only: [ :index, :create, :destroy, :show ] do
        get :latest, on: :collection
        resources :messages, only: [ :create ]
      end

      resource :guest_chat, only: [ :show, :create ] do
        post :message
        post :claim
      end

      resources :accounts, only: [] do
        post "payment/subscribe", to: "payment#subscribe"
        post "payment/cancel", to: "payment#cancel"
        get  "payment/subscription", to: "payment#subscription_status"
      end
    end
  end
end
