# frozen_string_literal: true

require 'active_support'
require 'active_support/notifications'
require 'active_support/parameter_filter'

module NextStation
  # Re-publishes NextStation events through ActiveSupport::Notifications, so tools that listen there (Rails logs,
  # APMs, error trackers) see operations with no extra integration. Optional: the core never loads ActiveSupport.
  #
  # `operation.stop` becomes `operation_stop.next_station`, following the Rails `event.library` naming. The payload
  # is the NextStation one; `:duration` is already measured, in milliseconds.
  #
  # @example
  #   require 'next_station/active_support_notifications'
  #   NextStation::ActiveSupportNotifications.subscribe(filter: [:password])
  module ActiveSupportNotifications
    EVENTS = %w[operation.start operation.stop operation.error step.start step.stop step.retry log.custom].freeze

    # Subscribes once to every NextStation event of `monitor`. Call it once per monitor: each call adds subscribers.
    # @param monitor [Dry::Monitor::Notifications]
    # @param filter [Array<Symbol, String, Regexp>, nil] Keys masked in the `:params` of the payload, with the
    #   semantics of `ActiveSupport::ParameterFilter` (Rails passes `config.filter_parameters`).
    # @return [void]
    def self.subscribe(monitor = NextStation.config.monitor, filter: nil)
      params_filter = ActiveSupport::ParameterFilter.new(filter) if filter && !filter.empty?
      EVENTS.each do |event_id|
        monitor.register_event(event_id) # no-op when registered; custom monitors may lack some events
        name = "#{event_id.tr('.', '_')}.next_station"
        monitor.subscribe(event_id) do |event|
          ActiveSupport::Notifications.instrument(name, payload_for(event, params_filter))
        end
      end
    end

    # @return [Hash]
    def self.payload_for(event, params_filter)
      payload = event.to_h
      params = payload[:params]
      return payload unless params_filter && payload.key?(:params) && !params.nil? && params.respond_to?(:to_h)

      payload.merge(params: params_filter.filter(params.to_h))
    end
    private_class_method :payload_for
  end
end
