# frozen_string_literal: true

require 'securerandom'

module NextStation
  class Operation
    # Internal steps of {Operation#call}: building results, closing the run, reporting bugs.
    #
    # They live here, and not as private methods of the operation, because a user's step is also an instance
    # method: a step called `finish` or `success_result` would silently replace a private helper.
    # @api private
    module Lifecycle
      # Fiber local key holding the calls in progress, the outermost first, to link nested calls in events.
      CALL_STACK_KEY = :next_station_call_stack
      # Unexpected exceptions already reported, so an outer operation does not report them again.
      REPORTED = ObjectSpace::WeakMap.new
      REPORTED_LOCK = Mutex.new
      private_constant :CALL_STACK_KEY, :REPORTED, :REPORTED_LOCK

      module_function

      # Opens a call: every event it publishes carries these keys, so a nested call can be linked to its parent.
      # @return [Hash{Symbol => Object}] `call_id`, `parent_call_id` (nil at the top), `root_call_id` and
      #   `depth` (0 at the top).
      def enter_call
        stack = (Thread.current[CALL_STACK_KEY] ||= [])
        parent = stack.last
        call_id = SecureRandom.hex(8)
        frame = {
          call_id: call_id,
          parent_call_id: parent&.fetch(:call_id),
          root_call_id: parent ? parent[:root_call_id] : call_id,
          depth: stack.size
        }.freeze
        stack.push(frame)
        frame
      end

      # @param frame [Hash, nil] The frame {enter_call} returned.
      def leave_call(frame)
        stack = Thread.current[CALL_STACK_KEY]
        return unless frame && stack

        stack.pop if stack.last.equal?(frame)
        Thread.current[CALL_STACK_KEY] = nil if stack.empty?
      end

      # @return [Hash{Symbol => Object}] The keys of the call in progress (see {enter_call}), or none.
      def current_call
        Thread.current[CALL_STACK_KEY]&.last || {}
      end

      # @param callable [Proc]
      # @param state [NextStation::State]
      def call_with_state(callable, state)
        callable.arity.zero? ? callable.call : callable.call(state)
      end

      # @param operation [Class, NextStation::Operation]
      # @param deps [Hash, nil]
      # @return [NextStation::Operation]
      def nested_operation(operation, deps)
        return operation.new(deps: deps || {}) if operation.is_a?(Class)
        return operation if deps.nil?

        raise ArgumentError, 'call_operation takes deps: only with an operation class; ' \
                             'an instance already has its dependencies'
      end

      # The error a parent fails with when a nested operation fails (see {Operation#call_operation}).
      # @return [NextStation::Result::Error]
      def nested_error(parent_class, child_class, error, locale)
        definition = parent_class.definition.error_definitions[error.type]
        return error if definition.nil? || definition.equal?(child_class.definition.error_definitions[error.type])
        # The gem's own generic `:validation` says less than whatever the child built.
        return error if definition.equal?(NextStation::Operation.definition.error_definitions[error.type])

        build_failure(parent_class, error.type, locale, msg_keys: error.msg_keys, details: error.details).error
      rescue NextStation::ErrorMessageError
        error # the parent's message needs keys the child never gave: its own error says more
      end

      # @return [NextStation::State]
      # @raise [StepReturnValueError] When the handler does not return the state.
      def handle_nested_failure(operation, handler, state, error)
        returned = handler.is_a?(Proc) ? handler.call(state, error) : operation.send(handler, state, error)
        return returned if returned.is_a?(NextStation::State)

        raise NextStation::StepReturnValueError,
              "The on_failure handler of call_operation in #{operation.class.name || 'AnonymousOperation'} must " \
              "return a NextStation::State object, but it returned #{returned.class} (#{returned.inspect})."
      end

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
        return unless operation_class.definition.validation_step_missing

        raise ValidationError, 'Validation is enforced but step :validation is missing from process block'
      end

      # @param operation_class [Class]
      # @param state [NextStation::State]
      # @return [NextStation::Result::Success]
      # @raise [MissingResultKeyError] When the step flow never set the result key.
      def success_result(operation_class, state)
        definition = operation_class.definition
        key = definition.result_key
        unless state.key?(key)
          raise NextStation::MissingResultKeyError,
                "Missing result key #{key.inspect} in state. Operations must set this key or use result_at to specify another one."
        end

        Result::Success.new(state[key],
                            schema: definition.result_class,
                            enforced: definition.schema_enforced)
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
        compiled = operation_class.definition
        definition = compiled.error_definitions[type]
        raise "Undeclared error type: #{type}" unless definition

        scopes = compiled.scopes || Localization.scopes_for(operation_class)
        backend = Localization.backend_for(operation_class)
        translator = ->(other) { definition.resolve_message(other, msg_keys, scopes: scopes, backend: backend) }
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
        payload = { operation: operation.class.name, duration: duration(start_time), result: result, state: state,
                    **current_call }
        payload[:exception] = rescued if rescued
        NextStation.config[:monitor].publish('operation.stop', **payload)
        result
      end

      # Reports an exception nobody declared (`on_operation_error` hooks, `operation.error` event) and raises
      # it again untouched, so it surfaces as the bug it is.
      #
      # Every operation it crosses runs its hooks and publishes `operation.error`; `already_reported` is true in
      # the outer ones (the exception came from a nested operation), so error trackers and logs can report it
      # once. The hooks run first, so {NextStation.already_reported?} tells them the same.
      def raise_unexpected(operation, error, state, start_time)
        notify_plugins(operation, :on_operation_error, error, state)
        monitor = NextStation.config[:monitor]
        monitor.register_event('operation.error') # no-op when already registered; custom monitors may lack it
        monitor.publish('operation.error',
                        operation: operation.class.name,
                        duration: duration(start_time),
                        error: error,
                        state: state,
                        already_reported: !first_report?(error),
                        **current_call)
        raise error
      end

      # @return [Boolean] Whether an operation already reported the exception (see {raise_unexpected}).
      def reported?(error)
        REPORTED_LOCK.synchronize { REPORTED.key?(error) }
      end

      # @return [Boolean] Whether this is the first time the exception is reported.
      def first_report?(error)
        REPORTED_LOCK.synchronize do
          next false if REPORTED.key?(error)

          REPORTED[error] = error
          true
        end
      end

      # Calls `hook` on every loaded plugin that implements it.
      def notify_plugins(operation, hook, *args)
        operation.class.definition.plugins.each do |mod|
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
