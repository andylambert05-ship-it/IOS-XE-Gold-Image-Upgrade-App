# config/routes.rb
Rails.application.routes.draw do
  root "dashboard#index"

  # Dashboard
  get  "dashboard", to: "dashboard#index", as: :dashboard

  # Devices
  resources :devices do
    member do
      post :poll
    end
    collection do
      post :poll_all
      get  :import_form
      post :import
    end
  end

  # Upgrade Jobs
  resources :upgrade_jobs do
    member do
      post :start
      post :cancel
    end
  end

  # Gold Images
  resources :gold_images, only: %i[index edit update] do
    collection do
      post :sync
      post :seed
    end
  end

  # Software / CCO Download Hub
  scope :software do
    get    "/",                    to: "software#index",           as: :software_index
    get    "/setup",               to: "software_setup#show",      as: :software_setup
    get    "/browse",              to: "software#browse",          as: :browse_software
    get    "/images",              to: "software#images",          as: :software_images
    post   "/download",            to: "software#download",        as: :download_software
    delete "/local",               to: "software#delete_local",    as: :delete_local_software
    get    "/download_status/:id", to: "software#download_status", as: :software_download_status
  end

  # Audit log viewer
  get "audit_logs", to: "audit_logs#index", as: :audit_logs

  # Live log streaming via SSE (Turbo Streams)
  get "upgrade_jobs/:id/log_stream", to: "upgrade_jobs#log_stream", as: :upgrade_log_stream

  # Sidekiq Web UI (protect in production with auth)
  require "sidekiq/web"
  mount Sidekiq::Web => "/sidekiq"
end
