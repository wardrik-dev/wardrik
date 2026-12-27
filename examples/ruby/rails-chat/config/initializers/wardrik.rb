# The tool worker's URL and token come from WARDRIK_URL and WARDRIK_TOKEN, or from
# `wardrik: { url:, token: }` in bin/rails credentials:edit.
Wardrik.configure do |config|
  config.shutdown_timeout = 25.seconds
end

# The app token acts for the people who sign in, by their ID in this app.
Rails.application.config.x.wardrik_app_url = ENV.fetch("WARDRIK_APP_URL") { Rails.application.credentials.dig(:wardrik, :app_url) }
