# frozen_string_literal: true

module NextStation
  module Testing
    # Collects the `publish_log` events published while a block runs, in the same thread or fiber.
    #
    # It listens once per monitor and never unsubscribes: the listener only writes to the lists of the captures
    # in progress in the current fiber, so it costs nothing outside them and captures in other threads never
    # see each other's logs. A monitor replaced in `NextStation.config` is listened to on the next capture.
    # @api private
    module LogCapture
      KEY = :next_station_log_captures
      LISTENED = ObjectSpace::WeakMap.new
      LOCK = Mutex.new
      private_constant :KEY, :LISTENED, :LOCK

      module_function

      # @yield The code that should log.
      # @return [Array<Hash{Symbol => Object}>] The payload of each `log.custom` event: `level`, `message`,
      #   `operation`, `step_name`, `payload` and the call ids.
      def capture
        listen(NextStation.config.monitor)
        logs = []
        captures = (Thread.current[KEY] ||= [])
        captures.push(logs)
        yield
        logs
      ensure
        captures&.delete_if { |list| list.equal?(logs) }
      end

      # @param monitor [Dry::Monitor::Notifications]
      def listen(monitor)
        LOCK.synchronize do
          next if LISTENED.key?(monitor)

          monitor.register_event('log.custom') # no-op when already registered; custom monitors may lack it
          monitor.subscribe('log.custom') do |event|
            Thread.current[KEY]&.each { |list| list << event.payload.dup.freeze }
          end
          LISTENED[monitor] = monitor
        end
      end
    end
  end
end
