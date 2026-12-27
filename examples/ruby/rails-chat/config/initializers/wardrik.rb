Wardrik.configure do |config|
  config.shutdown_timeout = 25.seconds
end

Rails.application.config.x.wardrik_app_url = ENV.fetch("WARDRIK_APP_URL") { Rails.application.credentials.dig(:wardrik, :app_url) }
