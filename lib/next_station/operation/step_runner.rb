# frozen_string_literal: true

module NextStation
  class Operation
    # Runs one step of an operation: its retries, its span, its events and its plugin hooks.
    #
    # It lives here, and not in private methods of the operation, for the same reason as {Lifecycle}: a user's step
    # is also an instance method, and a step named like a private helper would silently replace it.
    #
    # The retry loop is a plain `while`, and an attempt to retry returns {RETRY} instead of leaving its block with
    # `next` or `return`: a jump out of a block costs much more than a return value, above all on JRuby.
    # @api private
    module StepRunner
      # What an attempt returns when it must be tried again.
      RETRY = Object.new.freeze
      private_constant :RETRY

      module_function

      # @param operation [NextStation::Operation]
      # @param node [NextStation::Operation::Node] A `:step` node.
      # @param state [NextStation::State]
      # @param plugins [Array<Module>] The operation's loaded plugins.
      # @return [NextStation::State] What the step returned.
      def run(operation, node, state, plugins) # rubocop:disable Metrics/MethodLength
        options = node.options
        skip_condition = options[:skip_if]
        return state if skip_condition&.call(state)

        state.set_current_step(node.name)
        delay = options[:delay] || 0
        attempts = 0

        while true # rubocop:disable Style/InfiniteLoop -- a block would cost a jump on every return
          attempts += 1
          state.set_step_attempt(attempts)
          # One span per attempt: it ends with the attempt, so the delay before a retry is not counted in it.
          outcome = Tracing.in_step(operation.class, node.name, attempts) do |span|
            attempt(operation, node, state, attempts, span, plugins)
          end
          return outcome unless outcome.equal?(RETRY)

          sleep(delay) if delay.positive?
        end
      end

      # @return [NextStation::State, RETRY]
      def attempt(operation, node, state, attempts, span, plugins) # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/MethodLength,Metrics/ParameterLists
        monitor = NextStation.config[:monitor]
        operation_name = operation.class.name
        monitor.publish('step.start', operation: operation_name, step: node.name, state: state, attempt: attempts)
        start_time = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        begin
          result = call_step(operation, node, state, plugins)
          return RETRY if retry?(node, attempts, result, nil, span, start_time, operation_name, monitor)

          plugins.each { |mod| mod.on_step_success(operation, node, result) if mod.respond_to?(:on_step_success) }
          monitor.publish('step.stop', operation: operation_name, step: node.name, state: result,
                                       attempt: attempts, duration: duration(start_time))
          result
        rescue StandardError, Halt => e # a Failure (`error!`, a nested operation) can be retried too
          return RETRY if retry?(node, attempts, state, e, span, start_time, operation_name, monitor)

          plugins.each { |mod| mod.on_step_failure(operation, node, state, e) if mod.respond_to?(:on_step_failure) }
          monitor.publish('step.stop', operation: operation_name, step: node.name, state: state,
                                       attempt: attempts, error: e, duration: duration(start_time))
          raise e
        end
      end

      # Calls the step method, inside the `around_step` hooks of the plugins that have one.
      # @raise [StepReturnValueError] When the step does not return the state.
      def call_step(operation, node, state, plugins)
        result = if plugins.empty?
                   operation.send(node.name, state)
                 else
                   hooks = plugins.select { |mod| mod.respond_to?(:around_step) }
                   around(hooks, 0, operation, node, state)
                 end
        return result if result.is_a?(NextStation::State)

        raise NextStation::StepReturnValueError,
              "Step '#{node.name}' in #{operation.class.name || 'AnonymousOperation'} must return a " \
              "NextStation::State object, but it returned #{result.class} (#{result.inspect})."
      end

      def around(hooks, index, operation, node, state)
        return operation.send(node.name, state) if index == hooks.size

        hooks[index].around_step(operation, node, state) { around(hooks, index + 1, operation, node, state) }
      end

      # Whether the attempt is retried: when it is, publishes `step.retry` and marks the span.
      # @param subject [NextStation::State] What `retry_if` receives: the returned state, or the state the step got.
      # @param error [Exception, nil]
      def retry?(node, attempts, subject, error, span, start_time, operation_name, monitor) # rubocop:disable Metrics/ParameterLists
        options = node.options
        retry_if = options[:retry_if]
        return false unless retry_if && attempts < (options[:attempts] || 1) && retry_if.call(subject, error)

        payload = { operation: operation_name, step: node.name, state: subject, attempt: attempts }
        payload[:error] = error if error
        payload[:duration] = duration(start_time)
        monitor.publish('step.retry', **payload)
        Tracing.record_retry(span, error)
        true
      end

      # @return [Float] Milliseconds since `start_time`.
      def duration(start_time)
        ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - start_time) * 1000).round(2)
      end
    end
  end
end
