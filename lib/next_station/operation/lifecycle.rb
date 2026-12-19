# frozen_string_literal: true

module NextStation
  class Operation
    # Internal steps of {Operation#call}: building results, closing the run, reporting bugs.
    #
    # They live here, and not as private methods of the operation, because a user's step is also an instance
    # method: a step called `finish` or `success_result` would silently replace a private helper.
    # @api private
    module Lifecycle
      module_function

      # Turns hash-like input (such as permitted `ActionController::Parameters`) into a Hash, because contracts
      # only accept a Hash. It calls `to_h`, never anything that skips the caller's own filtering: unpermitted
      # Rails params raise `ActionController::UnfilteredParameters` here, before the operation starts.
      # @param params [Object]
      # @return [Object]
      def input_params(params)
        if params.is_a?(Hash)
          return params unless params.size == 1 && params.key?(:params)

          { params: input_params(params[:params]) }
        elsif params.respond_to?(:to_h)
          params.to_h
        else
          params
        end
      end

      # @param operation_class [Class]
      # @raise [ValidationError] When validation is enforced but the process has no `step :validation`.
      def enforce_validation_step!(operation_class)
        return unless operation_class.validation_enforced? && !operation_class.has_step?(:validation)

        raise ValidationError, 'Validation is enforced but step :validation is missing from process block'
      end

      # @param operation_class [Class]
      # @param state [NextStation::State]
      # @return [NextStation::Result::Success]
      # @raise [MissingResultKeyError] When the step flow never set the result key.
      def success_result(operation_class, state)
        key = operation_class.result_key || :result
        unless state.key?(key)
          raise NextStation::MissingResultKeyError,
                "Missing result key #{key.inspect} in state. Operations must set this key or use result_at to specify another one."
        end

        Result::Success.new(state[key],
                            schema: operation_class.result_class,
                            enforced: operation_class.schema_enforced?)
      end

      # A `Halt` carries either a declared error type (`error!`) or a ready-made error (from a child operation).
      # @return [NextStation::Result::Failure]
      def failure_from_halt(operation_class, halt, locale)
        return Result::Failure.new(halt.error) if halt.error

        build_failure(operation_class, halt.type, locale, msg_keys: halt.msg_keys, details: halt.details)
      end

      # The error template is filled with the operation's params, never with the exception: its message often
      # holds internals (SQL, hostnames) that must not reach a client. The exception is reported to the logs
      # through `operation.stop` instead (see {#finish}).
      # @return [NextStation::Result::Failure]
      def failure_from_exception(operation_class, error_type, state)
        build_failure(operation_class, error_type, state.locale, msg_keys: template_keys(state.params), details: {})
      end

      # @return [Hash{Symbol => Object}]
      def template_keys(params)
        return {} unless params.respond_to?(:to_h)

        params.to_h.transform_keys { |key| key.respond_to?(:to_sym) ? key.to_sym : key }
      end

      # @raise [RuntimeError] When the error type was never declared with `errors`.
      def build_failure(operation_class, type, locale, msg_keys:, details:)
        definition = operation_class.error_definitions[type]
        raise "Undeclared error type: #{type}" unless definition

        scope = Localization.scope_for(operation_class)
        translator = ->(other) { definition.resolve_message(other, msg_keys, scope: scope) }
        Result::Failure.new(
          Result::Error.new(
            type: type,
            message: translator.call(locale),
            help_url: definition.help_url,
            details: details,
            msg_keys: msg_keys,
            locale: locale,
            translator: translator
          )
        )
      end

      # Runs the `on_operation_stop` hooks and publishes `operation.stop`.
      # @param rescued [Exception, nil] The exception a `rescue_from` turned into this failure, if any.
      # @return [NextStation::Result] The same result, for chaining.
      def finish(operation, result, state, start_time, rescued: nil)
        notify_plugins(operation, :on_operation_stop, result, state)
        payload = { operation: operation.class.name, duration: duration(start_time), result: result, state: state }
        payload[:exception] = rescued if rescued
        NextStation.config.monitor.publish('operation.stop', **payload)
        result
      end

      # Reports an exception nobody declared (`on_operation_error` hooks, `operation.error` event) and raises
      # it again untouched, so it surfaces as the bug it is.
      def raise_unexpected(operation, error, state, start_time)
        notify_plugins(operation, :on_operation_error, error, state)
        monitor = NextStation.config.monitor
        monitor.register_event('operation.error') # no-op when already registered; custom monitors may lack it
        monitor.publish('operation.error',
                        operation: operation.class.name,
                        duration: duration(start_time),
                        error: error,
                        state: state)
        raise error
      end

      # Calls `hook` on every loaded plugin that implements it.
      def notify_plugins(operation, hook, *args)
        operation.class.loaded_plugins.each do |mod|
          mod.public_send(hook, operation, *args) if mod.respond_to?(hook)
        end
      end

      # @return [Float] Milliseconds since `start_time`.
      def duration(start_time)
        ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - start_time) * 1000).round(2)
      end
    end
  end
end
