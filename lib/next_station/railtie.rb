# frozen_string_literal: true

require 'rails/railtie'
require_relative 'controller'

module NextStation
  # Rails integration, loaded only when Rails is present.
  #
  # - Logs through `Rails.logger`, keeping its formatter and tags (`config.next_station.rails_logger`).
  # - Takes the environment from `Rails.env`.
  # - Re-publishes events through ActiveSupport::Notifications, masking `config.filter_parameters` in the params
  #   (`config.next_station.active_support_notifications`).
  # - Uses Rails I18n: `I18n.locale` is the locale of a call that gives none, error messages can live under
  #   `next_station.errors` in `config/locales`, and so can validation messages (`config.next_station.i18n`).
  # - Offers the generators `next_station:install` and `next_station:operation` (lib/generators/next_station).
  # - Opens OpenTelemetry spans for operations and steps when `config.next_station.tracing` is true (off by
  #   default; see NextStation::Tracing).
  # - Makes NextStation::Controller available, to render results from controllers (include it yourself).
  # - Runs `transaction` blocks and `after_commit` callbacks with ActiveRecord, when the app uses it
  #   (`config.next_station.active_record_transactions`).
  #
  # These options are read when the app boots, so set them in `config/application.rb` or an environment file.
  # Anything set with `NextStation.configure` in `config/initializers` runs later and wins.
  class Railtie < ::Rails::Railtie
    config.next_station = ActiveSupport::OrderedOptions.new
    config.next_station.rails_logger = true
    config.next_station.active_support_notifications = true
    config.next_station.active_record_transactions = true
    config.next_station.i18n = true
    config.next_station.tracing = false

    initializer 'next_station.configure' do |app|
      NextStation.config.environment = ::Rails.env.to_s
      NextStation.config.logger = ::Rails.logger if app.config.next_station.rails_logger
      # Runs before Rails loads its I18n files, so the app's `config/locales` override the gem's messages.
      NextStation.config.i18n = true if app.config.next_station.i18n
      NextStation.config.tracing = true if app.config.next_station.tracing
    end

    initializer 'next_station.transactions' do |app|
      next unless app.config.next_station.active_record_transactions && defined?(::ActiveRecord::Railtie)

      require 'next_station/transactions/active_record_adapter'
      # The lambda keeps ActiveRecord::Base unloaded until the first transaction, as Rails expects.
      NextStation.config.transaction_adapter ||= Transactions::ActiveRecordAdapter.new(-> { ::ActiveRecord::Base })
    end

    config.after_initialize do |app|
      next unless app.config.next_station.active_support_notifications

      require 'next_station/active_support_notifications'
      NextStation::ActiveSupportNotifications.subscribe(filter: app.config.filter_parameters)
    end
  end
end
