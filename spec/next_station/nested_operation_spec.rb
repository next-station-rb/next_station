# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Nested Operations' do
  let(:child_op_class) do
    Class.new(NextStation::Operation) do
      errors do
        error_type :child_error do
          message en: 'Child error with key: %<key>s'
        end
      end

      process do
        step :process_child
      end

      def process_child(state)
        if state.params[:fail]
          error!(type: :child_error, msg_keys: { key: state.params[:key] }, details: { some: 'detail' })
        end
        state[:result] = "Child success: #{state.context[:current_user]}"
        state
      end
    end
  end

  let(:parent_op_class) do
    child_klass = child_op_class
    Class.new(NextStation::Operation) do
      result_at :child_output

      errors do
        error_type :child_error do
          message en: 'Parent intercepted: %<key>s'
        end
      end

      process do
        step :call_child
      end

      define_method :call_child do |state|
        call_operation(
          state,
          child_klass,
          with_params: ->(s) { { fail: s.params[:fail_child], key: s.params[:key] } },
          store_result_in_key: :child_output
        )
      end
    end
  end

  describe '#call_operation' do
    it 'shares context with the child operation' do
      result = parent_op_class.new.call({ fail_child: false }, { current_user: 'Alice' })
      expect(result).to be_success
      expect(result.value).to eq('Child success: Alice')
    end

    it 'stores result in specified key' do
      result = parent_op_class.new.call({ fail_child: false }, { current_user: 'Alice' })
      expect(result.value).to eq('Child success: Alice')
    end

    it 'intercepts error when parent defines the same error type' do
      result = parent_op_class.new.call({ fail_child: true, key: 'secret' })
      expect(result).to be_failure
      expect(result.error.type).to eq(:child_error)
      expect(result.error.message).to eq('Parent intercepted: secret')
      expect(result.error.msg_keys).to eq({ key: 'secret' })
      expect(result.error.details).to eq({ some: 'detail' })
    end

    it 'propagates error transparently when parent does NOT define the error type' do
      klass = child_op_class
      parent_no_intercept = Class.new(NextStation::Operation) do
        result_at :child_output
        process { step :call_child }
        define_method :call_child do |state|
          call_operation(state, klass, with_params: { fail: true, key: 'raw' }, store_result_in_key: :child_output)
        end
      end

      result = parent_no_intercept.new.call
      expect(result.error&.type).to eq(:child_error),
                                    "Expected :child_error but got #{result.error&.type}: #{result.error&.message}"
      expect(result.error.message).to eq('Child error with key: raw')
      expect(result.error.msg_keys).to eq({ key: 'raw' })
    end

    it 'does not pass the parent injected dependencies to the child' do
      child_with_di = Class.new(NextStation::Operation) do
        depends repo: -> { 'order_repo' }
        process { step :check_di }
        def check_di(state)
          state[:result] = dependency(:repo)
          state
        end
      end

      parent_op = Class.new(NextStation::Operation) do
        depends repo: -> { 'user_repo' }
        result_at :di_res
        process { step :call_child }
        define_method :call_child do |state|
          call_operation(state, child_with_di, store_result_in_key: :di_res)
        end
      end

      expect(parent_op.new.call.value).to eq('order_repo')
      expect(parent_op.new(deps: { repo: 'fake_user_repo' }).call.value).to eq('order_repo')
    end

    it 'passes the dependencies given with deps: to the child' do
      child_with_di = Class.new(NextStation::Operation) do
        depends repo: -> { 'order_repo' }
        process { step :check_di }
        def check_di(state)
          state[:result] = dependency(:repo)
          state
        end
      end

      parent_op = Class.new(NextStation::Operation) do
        depends order_repo: -> { 'order_repo' }
        result_at :di_res
        process { step :call_child }
        define_method :call_child do |state|
          call_operation(state, child_with_di, deps: { repo: dependency(:order_repo) }, store_result_in_key: :di_res)
        end
      end

      expect(parent_op.new(deps: { order_repo: 'fake_order_repo' }).call.value).to eq('fake_order_repo')
    end

    it 'refuses deps: with an operation instance' do
      child_instance = child_op_class.new
      parent_op = Class.new(NextStation::Operation) do
        process { step :call_child }
        define_method :call_child do |state|
          call_operation(state, child_instance, deps: { repo: 1 })
        end
      end

      expect { parent_op.call }.to raise_error(ArgumentError, /only with an operation class/)
    end

    it 'works with already instantiated operations' do
      child_instance = child_op_class.new
      parent_op = Class.new(NextStation::Operation) do
        result_at :res
        process { step :call_child }
        define_method :call_child do |state|
          call_operation(state, child_instance, with_params: { fail: false }, store_result_in_key: :res)
        end
      end

      result = parent_op.new.call({}, { current_user: 'Bob' })
      expect(result.value).to eq('Child success: Bob')
    end

    it 'triggers Halt mechanism so parent retry_if can catch it' do
      child_failing = Class.new(NextStation::Operation) do
        errors { error_type(:fail) { message en: 'Fail' } }
        process { step :always_fail }
        def always_fail(_state)
          error!(type: :fail)
        end
      end

      calls = 0 # counted in a closure: operations hold no per-call state
      parent_op = Class.new(NextStation::Operation) do
        process do
          step :call_child, attempts: 3, retry_if: ->(_state, _error) { true }
        end

        define_method :call_child do |state|
          calls += 1
          call_operation(state, child_failing, with_params: {})
        end
      end

      op = parent_op.new
      result = op.call
      expect(result).to be_failure
      expect(calls).to eq(3)
    end

    it 'accepts with_params as a lambda without arguments, or leaves it out' do
      captured = []
      child = Class.new(NextStation::Operation) do
        process { step :capture }
        define_method :capture do |state|
          captured << state.params
          state[:result] = true
          state
        end
      end
      parent_op = Class.new(NextStation::Operation) do
        process { step :call_children }
        define_method :call_children do |state|
          call_operation(state, child, with_params: -> { { id: 1 } })
          call_operation(state, child)
          state[:result] = true
          state
        end
      end

      parent_op.call
      expect(captured).to eq([{ id: 1 }, {}])
    end
  end

  describe 'failures of the child' do
    let(:failing_child) do
      Class.new(NextStation::Operation) do
        errors { error_type(:not_found) { message en: 'Nothing for %{id}' } }
        process { step :find }
        def find(state)
          error!(type: :not_found, msg_keys: { id: state.params[:id] }, details: { id: state.params[:id] })
        end
      end
    end

    it 'is not swallowed by a step that rescues StandardError' do
      child = failing_child
      parent_op = Class.new(NextStation::Operation) do
        process { step :call_child }
        define_method :call_child do |state|
          call_operation(state, child, with_params: { id: 7 })
          state[:result] = :went_on
          state
        rescue StandardError
          state[:result] = :swallowed
          state
        end
      end

      result = parent_op.call
      expect(result).to be_failure
      expect(result.error.type).to eq(:not_found)
    end

    it "keeps the child's error when the parent template needs keys the child did not give" do
      child = failing_child
      parent_op = Class.new(NextStation::Operation) do
        errors { error_type(:not_found) { message en: 'No account for %{email}' } }
        process { step :call_child }
        define_method :call_child do |state|
          call_operation(state, child, with_params: { id: 7 })
        end
      end

      expect(parent_op.call.error.message).to eq('Nothing for 7')
    end

    it "keeps the child's validation error, with its own message" do
      child = Class.new(NextStation::Operation) do
        errors do
          error_type(:validation) { message en: 'Child: %{errors}' }
        end
        validate_with { params { required(:email).filled(:string) } }
        process { step :validation }
      end
      bare_child = Class.new(NextStation::Operation) do
        validate_with { params { required(:email).filled(:string) } }
        process { step :validation }
      end
      parent_for = lambda do |nested|
        Class.new(NextStation::Operation) do
          process { step :call_child }
          define_method(:call_child) { |state| call_operation(state, nested) }
        end
      end

      expect(parent_for.call(child).call.error.message).to eq('Child: email is missing')
      expect(parent_for.call(bare_child).call.error).to have_attributes(type: :validation,
                                                                         details: { email: ['is missing'] })
    end

    it 'lets on_failure handle the failure with a method, and go on' do
      child = failing_child
      parent_op = Class.new(NextStation::Operation) do
        process { step :call_child }
        define_method :call_child do |state|
          call_operation(state, child, with_params: { id: 7 }, on_failure: :fallback)
        end

        def fallback(state, error)
          state[:result] = "fallback after #{error.type}"
          state
        end
      end

      expect(parent_op.call.value).to eq('fallback after not_found')
    end

    it 'lets on_failure fail with another error' do
      child = failing_child
      parent_op = Class.new(NextStation::Operation) do
        errors { error_type(:sync_failed) { message en: 'Sync failed' } }
        process { step :call_child }
        define_method :call_child do |state|
          call_operation(state, child, on_failure: ->(_state, _error) { error!(type: :sync_failed) })
        end
      end

      expect(parent_op.call.error.type).to eq(:sync_failed)
    end

    it 'raises when on_failure does not return the state' do
      child = failing_child
      parent_op = Class.new(NextStation::Operation) do
        process { step :call_child }
        define_method :call_child do |state|
          call_operation(state, child, on_failure: ->(_state, _error) { nil })
        end
      end

      expect { parent_op.call }.to raise_error(NextStation::StepReturnValueError, /on_failure handler/)
    end
  end

  describe 'events' do
    let(:events) { [] }
    let(:child) do
      Class.new(NextStation::Operation) do
        process { step :work }
        def work(state)
          raise 'boom' if state.params[:explode]

          state[:result] = true
          state
        end
      end
    end
    let(:parent_op) do
      nested = child
      Class.new(NextStation::Operation) do
        process { step :call_child }
        define_method :call_child do |state|
          call_operation(state, nested, with_params: state.params)
          state[:result] = true
          state
        end
      end
    end

    around do |example|
      original_monitor = NextStation.config.monitor
      monitor = Dry::Monitor::Notifications.new(:nested_events_probe)
      %w[operation.start operation.stop operation.error step.start step.stop step.retry log.custom]
        .each { |name| monitor.register_event(name) }
      %w[operation.start operation.error].each do |name|
        monitor.subscribe(name) { |event| events << [name, event.to_h] }
      end
      NextStation.config.monitor = monitor
      example.run
    ensure
      NextStation.config.monitor = original_monitor
    end

    it 'links a nested call to its parent' do
      parent_op.call
      parent_event, child_event = events.map(&:last)

      expect(parent_event).to include(parent_call_id: nil, depth: 0)
      expect(parent_event[:root_call_id]).to eq(parent_event[:call_id])
      expect(child_event).to include(parent_call_id: parent_event[:call_id],
                                     root_call_id: parent_event[:call_id], depth: 1)
    end

    it 'marks an unexpected exception from the child as already reported in the parent' do
      expect { parent_op.call(explode: true) }.to raise_error(RuntimeError, 'boom')

      errors = events.select { |name, _| name == 'operation.error' }.map(&:last)
      expect(errors.map { |event| event[:already_reported] }).to eq([false, true])
    end

    it 'tells on_operation_error hooks whether a nested operation already reported the exception' do
      seen = []
      reporter = Module.new
      reporter.define_singleton_method(:on_operation_error) do |_operation, error, _state|
        seen << NextStation.already_reported?(error)
      end
      NextStation::Plugins.register(:nested_reporter_spec, reporter)
      child.plugin :nested_reporter_spec

      expect { parent_op.call(explode: true) }.to raise_error(RuntimeError)
      parent_op.plugin :nested_reporter_spec
      expect { parent_op.call(explode: true) }.to raise_error(RuntimeError)
      expect(seen).to eq([false, false, true])
    end
  end
end
