# frozen_string_literal: true

require 'rails/railtie'

module NextStation
  # Rails integration, loaded only when Rails is present.
  #
  # - Logs through `Rails.logger`, keeping its formatter and tags (`config.next_station.rails_logger`).
  # - Takes the environment from `Rails.env`.
  # - Re-publishes events through ActiveSupport::Notifications, masking `config.filter_parameters` in the params
  #   (`config.next_station.active_support_notifications`).
  #
  # Both options are read when the app boots, so set them in `config/application.rb` or an environment file.
  # Anything set with `NextStation.configure` in `config/initializers` runs later and wins.
  class Railtie < ::Rails::Railtie
    config.next_station = ActiveSupport::OrderedOptions.new
    config.next_station.rails_logger = true
    config.next_station.active_support_notifications = true

    initializer 'next_station.configure' do |app|
      NextStation.config.environment = ::Rails.env.to_s
      NextStation.config.logger = ::Rails.logger if app.config.next_station.rails_logger
    end

    config.after_initialize do |app|
      next unless app.config.next_station.active_support_notifications

      require 'next_station/active_support_notifications'
      NextStation::ActiveSupportNotifications.subscribe(filter: app.config.filter_parameters)
    end
  end
end
