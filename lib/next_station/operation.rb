# frozen_string_literal: true

require_relative 'operation/errors'
require_relative 'operation/node'
require_relative 'operation/lifecycle'
require_relative 'operation/class_methods'

module NextStation
  # The core class for defining operations.
  #
  # Operations are composed of steps and branches, and they return a NextStation::Result.
  class Operation
    extend ClassMethods
    singleton_class.prepend(DependencyRouting)

    errors do
      error_type :validation do
        message en: 'One or more parameters are invalid. See validation details.',
                es: 'Uno o más parámetros son inválidos. Ver detalles de validación.'
      end
    end

    # @example Example usage, simple initialization:
    #   CreateUser.new
    # Use ` .new(deps: ...) ` to inject dependencies (e.g. test doubles).
    # @example Example usage, `.new` with override of dependencies:
    #   # Assuming Mailer is a class that sends emails:
    #   # class CreateUser < NextStation::Operation
    #   #   depends mailer: -> { Mailer.new }
    #   #   # rest of the class definition
    #   # end
    #   #
    #   # You can then inject the mock mailer in tests:
    #   mock_mailer = mock('mailer')
    #   CreateUser.new(deps: { mailer: mock_mailer })
    #
    # `deps:` also overrides the dependencies the constructor takes as keywords, such as Hanami's `Deps`:
    #   Welcome.new(deps: { notifier: FakeNotifier.new, clock: FakeClock })
    # @param deps [Hash] Allows to override the default dependencies.
    # @raise [ArgumentError] When `deps:` names a dependency the operation does not have.
    def initialize(deps: {}, **unknown)
      # `deps:` holds only `depends` names here (see ClassMethods::DependencyRouting): what reaches `unknown` was
      # taken by no one, usually a typo.
      unless unknown.empty?
        raise ArgumentError, "#{self.class.name || 'The operation'} has no dependency named " \
                             "#{unknown.keys.map(&:inspect).join(', ')}: declare it with depends, or inject it " \
                             'through the constructor (Deps)'
      end

      @resolved_deps = resolve_dependencies(deps).freeze
      freeze # Operations are stateless: any `@ivar = ...` during `call` raises FrozenError.
    end

    # Resolves a dependency declared with `depends`.
    # @param name [Symbol]
    # @return [Object] The resolved dependency.
    # @raise [KeyError] When the operation does not declare it.
    def dependency(name)
      @resolved_deps.fetch(name)
    end

    # Executes the operation.
    #
    # Expected failures (`error!`, validation, exceptions mapped with `rescue_from`) come back as a
    # {NextStation::Result::Failure}. Any other exception is a bug: it is published as `operation.error`
    # and raised again, so it is never mistaken for a business failure.
    # @param params [Hash, #to_h] Input parameters. Anything else that responds to `to_h` (permitted
    #   `ActionController::Parameters`, a Struct) is converted first.
    # @param context [Hash] Execution context, shared with nested operations. `:locale` picks the language of
    #   the messages (see {NextStation::State#locale}).
    # @example operation.call(name: 'john', age: 25)
    # @example operation.call({ name: 'john', age: 25 }, { locale: :es })
    # @return [NextStation::Result]
    # @raise [StandardError] Whatever a step raises that was not declared with `rescue_from`.
    def call(params = {}, context = {})
      frame = Lifecycle.enter_call
      # The span (with `config.tracing`) covers the whole call, so every line it logs carries its ids.
      Tracing.in_operation(self.class, frame) do |span|
        params = Lifecycle.input_params(params)
        NextStation.config.monitor.publish('operation.start',
                                           operation: self.class.name, params: params, context: context, **frame)
        start_time = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        Lifecycle.enforce_validation_step!(self.class)

        state = State.new(params, context, self.class.loaded_plugins,
                          i18n_backend: Localization.backend_for(self.class))
        Lifecycle.notify_plugins(self, :on_operation_start, state)

        rescued = nil
        # Only the steps, and the result built from them, run inside the `begin`: a failing plugin hook or
        # monitor is never mistaken for a step error. The outer rescue reports whatever escapes, including a
        # failure that could not be built (for instance a message template naming a missing key).
        result = begin
          built = begin
            state = execute_nodes(self.class.steps, state)
            Lifecycle.success_result(self.class, state)
          rescue Halt => e
            Lifecycle.failure_from_halt(self.class, e, state.locale)
          rescue StandardError => e
            error_type = self.class.error_type_for_exception(e)
            raise unless error_type

            rescued = e
            Lifecycle.failure_from_exception(self.class, error_type, state)
          end
          Transactions.after_commit(self, state) if built.success?
          built
        rescue StandardError => e
          Lifecycle.raise_unexpected(self, e, state, start_time)
        end

        Tracing.record_result(span, result, rescued)
        Lifecycle.finish(self, result, state, start_time, rescued: rescued)
      end
    ensure
      Lifecycle.leave_call(frame)
    end

    # Built-in step for performing validation.
    # @param state [NextStation::State]
    # @return [NextStation::State]
    def validation(state)
      contract_class = self.class.validation_contract_class
      raise ValidationError, 'Step :validation called but no contract defined via validate_with' unless contract_class

      return state unless self.class.validation_enforced?

      contract = self.class.validation_contract_instance
      result = contract.call(state.params)

      if result.success?
        state[:params] = result.to_h
        state
      else
        errors = Localization.validation_errors(result, state.locale)
        # `%{errors}` gets one readable line; the params are left out, so a message can never echo them back.
        error!(type: :validation, msg_keys: { errors: Localization.validation_sentence(errors) }, details: errors.to_h)
      end
    end

    # Halts the operation and returns a failure result.
    # @param type [Symbol]
    # @param msg_keys [Hash]
    # @param details [Hash]
    def error!(type:, msg_keys: {}, details: {})
      raise Halt.new(type: type, msg_keys: msg_keys, details: details)
    end

    # Publishes a log event to the default monitor.
    #
    # NextStation provides a built-in event system powered by dry-monitor to track user-defined logs.
    # Inside your operation steps, you can use publish_log to broadcast custom events.
    # These are automatically routed to the configured logger by default.
    #
    # By default, NextStation logs to STDOUT using the standard Ruby Logger.
    # @param state [NextStation::State] The state received by the current step (it knows the step name).
    # @param [Symbol] level The log level.
    # @option level [Symbol] :info Informational message
    # @option level [Symbol] :warn  Warning condition
    # @option level [Symbol] :error Error condition
    # @option level [Symbol] :fatal Fatal error
    # @option level [Symbol] :debug Debugging message
    # @param message [String] The log message.
    # @param payload [Hash] Additional metadata for the log.
    # @example publish_log state, :info, 'simple log message'
    # @example publish_log state, :info, 'log with custom payload', user_id: 5, hello: 'world'
    def publish_log(state, level, message, payload = {})
      NextStation.config.monitor.publish(
        'log.custom',
        level: level,
        message: message,
        operation: self.class.name,
        step_name: state.current_step,
        payload: payload,
        **Lifecycle.current_call
      )
    end

    # Calls another operation inside a step, with the same context and locale.
    #
    # When it fails, the parent fails with its error, unless `on_failure:` handles it. If the parent declares
    # its own definition of that error type, the error is built again with the parent's message, the child's
    # `msg_keys` and `details`. The child's error comes back as it is when the parent's message needs keys the
    # child did not give, when both share the same definition (from a {NextStation::Errors} class), and when the
    # parent only has the gem's generic `:validation`.
    #
    # The parent's injected dependencies are not passed on: two operations may give the same name to different
    # things. Pass the child's with `deps:`, or inject the child itself as a dependency of the parent.
    # @param state [NextStation::State]
    # @param operation [Class, NextStation::Operation] The operation to call: a class, or an instance.
    # @param with_params [Hash, Proc] Params for the child operation; a Proc receives the state (or nothing,
    #   when it takes no argument).
    # @param store_result_in_key [Symbol, nil] Where to store the child's result value.
    # @param deps [Hash, nil] Dependencies for the child, when `operation` is a class: its `depends` and those its
    #   constructor takes (see {ClassMethods::DependencyRouting}).
    # @param on_failure [Symbol, Proc, nil] Handles a failure of the child instead of halting: a method name or a
    #   Proc, called with the state and the child's {NextStation::Result::Error}. It must return the state, and
    #   may call `error!` to fail with another error.
    # @return [NextStation::State]
    # @raise [ArgumentError] When `deps:` is given with an instance.
    # @example Recovering from a failure
    #   def fetch_avatar(state)
    #     call_operation(state, FetchAvatar, with_params: ->(s) { { email: s.params[:email] } },
    #                                         store_result_in_key: :avatar,
    #                                         on_failure: :use_default_avatar)
    #   end
    #
    #   def use_default_avatar(state, _error)
    #     state[:avatar] = DEFAULT_AVATAR
    #     state
    #   end
    def call_operation(state, operation, with_params: {}, store_result_in_key: nil, deps: nil, on_failure: nil) # rubocop:disable Metrics/ParameterLists -- public API, all keywords
      params = with_params.is_a?(Proc) ? Lifecycle.call_with_state(with_params, state) : with_params
      child = Lifecycle.nested_operation(operation, deps)
      result = child.call(params, state.context.merge(locale: state.locale))

      if result.success?
        state[store_result_in_key] = result.value if store_result_in_key
        return state
      end

      return Lifecycle.handle_nested_failure(self, on_failure, state, result.error) if on_failure

      raise Halt.new(error: Lifecycle.nested_error(self.class, child.class, result.error, state.locale))
    end

    private

    # Resolves every declared dependency once, when the operation is built: the injected value wins over the default.
    # @param injected [Hash]
    # @return [Hash{Symbol => Object}]
    def resolve_dependencies(injected)
      self.class.dependencies.to_h do |name, default|
        [name, injected.fetch(name) { default.is_a?(Proc) ? default.call : default }]
      end
    end

    def duration(start_time)
      ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - start_time) * 1000).round(2)
    end

    def execute_nodes(nodes, state)
      nodes.reduce(state) do |current_state, node|
        execute_node(node, current_state)
      end
    end

    def execute_node(node, state)
      case node.type
      when :step
        execute_step(node, state)
      when :branch
        execute_branch(node, state)
      when :transaction
        Transactions.wrap(self.class) { execute_nodes(node.children, state) }
      when :wrapper
        handler = node.options[:handler]
        send(handler, node, state)
      else
        state
      end
    end

    def execute_step(node, state)
      skip_condition = node.options[:skip_if]
      return state if skip_condition&.call(state)

      state.set_current_step(node.name)

      retry_if = node.options[:retry_if]
      max_attempts = node.options[:attempts] || 1
      delay = node.options[:delay] || 0
      attempts = 0
      monitor = NextStation.config.monitor

      loop do
        attempts += 1
        state.set_step_attempt(attempts)

        # One span per attempt. `return` ends the step; `next` ends the block, and the attempt with it, to retry.
        Tracing.in_step(self.class, node.name, attempts) do |span|
          monitor.publish('step.start', operation: self.class.name, step: node.name, state: state, attempt: attempts)
          start_time = Process.clock_gettime(Process::CLOCK_MONOTONIC)

          begin
            result = wrap_in_hooks(node, state) do |current_state|
              send(node.name, current_state)
            end

            unless result.is_a?(NextStation::State)
              class_name = self.class.name || 'AnonymousOperation'
              raise NextStation::StepReturnValueError,
                    "Step '#{node.name}' in #{class_name} must return a NextStation::State object, but it returned #{result.class} (#{result.inspect})."
            end

            if retry_if && attempts < max_attempts && retry_if.call(result, nil)
              monitor.publish('step.retry',
                              operation: self.class.name,
                              step: node.name,
                              state: result,
                              attempt: attempts,
                              duration: duration(start_time))
              Tracing.record_retry(span, nil)
              next
            end

            self.class.loaded_plugins.each do |mod|
              mod.on_step_success(self, node, result) if mod.respond_to?(:on_step_success)
            end

            monitor.publish('step.stop',
                            operation: self.class.name,
                            step: node.name,
                            state: result,
                            attempt: attempts,
                            duration: duration(start_time))
            return result
          rescue StandardError, Halt => e # a Failure (`error!`, a nested operation) can be retried too
            if retry_if && attempts < max_attempts && retry_if.call(state, e)
              monitor.publish('step.retry',
                              operation: self.class.name,
                              step: node.name,
                              state: state,
                              attempt: attempts,
                              error: e,
                              duration: duration(start_time))
              Tracing.record_retry(span, e)
              next
            end

            self.class.loaded_plugins.each do |mod|
              mod.on_step_failure(self, node, state, e) if mod.respond_to?(:on_step_failure)
            end

            monitor.publish('step.stop',
                            operation: self.class.name,
                            step: node.name,
                            state: state,
                            attempt: attempts,
                            error: e,
                            duration: duration(start_time))
            raise e
          end
        end
        # Only a retry gets here: the attempt's span has ended, so the delay is not counted in it.
        sleep(delay) if delay.positive?
      end
    end

    def execute_branch(node, state)
      condition = node.options[:condition]
      if condition.call(state)
        execute_nodes(node.children, state)
      else
        state
      end
    end

    def wrap_in_hooks(node, state, &block)
      around_hooks = self.class.loaded_plugins.select { |p| p.respond_to?(:around_step) }
      run_around_hooks(around_hooks, node, state, &block)
    end

    def run_around_hooks(hooks, node, state, &block)
      if hooks.empty?
        yield state
      else
        hook = hooks.first
        remaining = hooks[1..]
        hook.around_step(self, node, state) do
          run_around_hooks(remaining, node, state, &block)
        end
      end
    end
  end
end
