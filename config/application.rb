require_relative "boot"

# Only the frameworks this API uses. Active Storage, Action Mailbox, Action Text
# and Action Cable would each add public routes or parsers nothing here needs.
require "rails"
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "action_controller/railtie"
require "action_mailer/railtie"
require "mail" # used by the pay gem before Action Mailer loads it
require "action_view/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module MechanicaiBackend
  class Application < Rails::Application
    config.load_defaults 8.1
    config.autoload_lib(ignore: %w[assets tasks])
    config.api_only = true
    config.autoload_paths << Rails.root.join("app/services")
    config.middleware.use Rack::Attack
  end
end
