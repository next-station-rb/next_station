# frozen_string_literal: true

require_relative 'base'

module NextStation
  module Logging
    module Subscribers
      # Subscriber for operation lifecycle events.
      # @api private
      class Operation < Base
        # Lines of backtrace kept in the log entry of an unexpected exception.
        BACKTRACE_LINES = 15

        # @param monitor [Dry::Monitor::Notifications]
        def subscribe(monitor)
          monitor.subscribe('operation.start') { |event| on_start(event) }
          monitor.subscribe('operation.stop') { |event| on_stop(event) }
          # Custom monitors may not know this event yet; registering twice is harmless.
          monitor.register_event('operation.error')
          monitor.subscribe('operation.error') { |event| on_error(event) }
        end

        # @param event [Dry::Monitor::Event]
        def on_start(event)
          return unless loggable?(:info)

          log_event(event, extra_data: {
            message: "Started operation: #{event[:operation]}",
            event_kind: 'operation.start'
          })
        end

        # Logs an unexpected exception (one that was not declared with `rescue_from`) right before it is raised again.
        # The backtrace is cut to its first lines: the full one travels in the exception itself. An exception a nested
        # operation already reported is logged once: the outer operations only note that they stopped, at INFO.
        # @param event [Dry::Monitor::Event]
        def on_error(event)
          error = event[:error]
          return log_propagated(event, error) if event.to_h[:already_reported]

          payload = {
            duration: event[:duration],
            exception: error.class.name,
            exception_message: error.message,
            backtrace: Array(error.backtrace).first(BACKTRACE_LINES)
          }

          log_event(event, level: :error, extra_data: {
            message: "failed operation: #{event[:operation]} with #{error.class}: #{error.message}",
            event_kind: 'operation.error',
            payload: payload
          })
        end

        # @param event [Dry::Monitor::Event]
        def on_stop(event)
          result_status = event[:result].success? ? 'success' : 'failure'
          result_error_type = event[:result].error&.type if event[:result].failure?

          payload = {}
          payload[:duration] = event[:duration]
          payload[:result] = result_status
          payload[:error_type] = result_error_type.to_s if result_error_type
          rescued = event.to_h[:exception]
          return log_rescued(event, payload, rescued) if rescued

          log_event(event, extra_data: {
            message: "completed operation: #{event[:operation]} with #{result_status}",
            event_kind: 'operation.stop',
            payload: payload
          })
        end

        private

        def log_propagated(event, error)
          log_event(event, level: :info, extra_data: {
            message: "failed operation: #{event[:operation]} with #{error.class} from a nested operation " \
                     '(logged above)',
            event_kind: 'operation.error',
            payload: { duration: event[:duration], exception: error.class.name }
          })
        end

        # A failure that came from an exception declared with `rescue_from`: the client gets the clean error,
        # operators get the exception, at WARN.
        def log_rescued(event, payload, exception)
          # No backtrace: the exception was expected, so where it came from is not news.
          payload.merge!(exception: exception.class.name, exception_message: exception.message)
          log_event(event, level: :warn, extra_data: {
            message: "completed operation: #{event[:operation]} with failure " \
                     "(rescued #{exception.class}: #{exception.message})",
            event_kind: 'operation.stop',
            payload: payload
          })
        end
      end
    end
  end
end
