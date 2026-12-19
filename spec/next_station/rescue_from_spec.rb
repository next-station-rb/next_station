# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Unexpected exceptions and rescue_from' do
  class UpstreamTimeout < StandardError; end
  class SlowUpstreamTimeout < UpstreamTimeout; end

  def operation_raising(error, &config)
    Class.new(NextStation::Operation) do
      errors do
        error_type :upstream_timeout do
          message en: 'The provider %{provider} did not answer', es: 'El proveedor %{provider} no respondió'
        end
        error_type :other do
          message en: 'Other'
        end
      end

      process { step :boom }
      define_method(:boom) { |_state| raise error }
      class_eval(&config) if config
    end
  end

  describe 'with no rescue_from' do
    it 'propagates the very same exception object' do
      error = RuntimeError.new('bug')

      expect { operation_raising(error).new.call }.to raise_error { |raised| expect(raised).to equal(error) }
    end

    it 'does not convert the gem\'s own misuse errors, even when rescue_from StandardError exists' do
      op_class = Class.new(NextStation::Operation) do
        errors { error_type(:any) { message en: 'Any' } }
        rescue_from StandardError, as: :any
        process { step :returns_nothing }
        def returns_nothing(_state); end
      end

      expect { op_class.new.call }.to raise_error(NextStation::StepReturnValueError)
    end
  end

  describe '.rescue_from' do
    it 'turns the declared exception into the declared Failure, filling the template with the params' do
      op = operation_raising(UpstreamTimeout.new('read timed out')) { rescue_from UpstreamTimeout, as: :upstream_timeout }
      result = op.new.call({ provider: 'acme' })

      expect(result).to be_failure
      expect(result.error.type).to eq(:upstream_timeout)
      expect(result.error.message).to eq('The provider acme did not answer')
    end

    it 'accepts params with string keys' do
      op = operation_raising(UpstreamTimeout.new('x')) { rescue_from UpstreamTimeout, as: :upstream_timeout }

      expect(op.new.call({ 'provider' => 'acme' }).error.message).to eq('The provider acme did not answer')
    end

    it 'localizes the message like any other error' do
      op = operation_raising(UpstreamTimeout.new('x')) { rescue_from UpstreamTimeout, as: :upstream_timeout }

      expect(op.new.call({ provider: 'acme' }, { locale: :es }).error.message).to eq('El proveedor acme no respondió')
    end

    it 'keeps the exception (class, message, backtrace) out of the result, since it may hold internals' do
      leaky = UpstreamTimeout.new('UNIQUE constraint failed: users.email')
      op = operation_raising(leaky) { rescue_from UpstreamTimeout, as: :upstream_timeout }
      error = op.new.call({ provider: 'acme' }).error

      expect(error.details).to eq({})
      expect(error.msg_keys).to eq(provider: 'acme')
      expect([error.message, error.msg_keys.inspect]).to all(satisfy { |text| !text.include?('UNIQUE') })
    end

    it 'raises a clear error, caused by the original exception, when the template names a missing key' do
      original = UpstreamTimeout.new('x')
      op = operation_raising(original) { rescue_from UpstreamTimeout, as: :upstream_timeout }

      expect { op.new.call({ other: 1 }) }.to raise_error(NextStation::ErrorMessageError) { |error|
        expect(error.message).to include(':upstream_timeout', '%{provider}', '[:other]')
        expect(error.cause).to equal(original)
      }
    end

    it 'matches subclasses and accepts several classes' do
      op = operation_raising(SlowUpstreamTimeout.new('slow')) do
        rescue_from IOError, UpstreamTimeout, as: :upstream_timeout
      end

      expect(op.new.call({ provider: 'a' }).error.type).to eq(:upstream_timeout)
    end

    it 'still propagates what was not declared, even if another exception is mapped' do
      op = operation_raising(ArgumentError.new('bug')) { rescue_from UpstreamTimeout, as: :upstream_timeout }

      expect { op.new.call }.to raise_error(ArgumentError, 'bug')
    end

    it 'lets the last declaration win within a class' do
      op = operation_raising(UpstreamTimeout.new('x')) do
        rescue_from UpstreamTimeout, as: :other
        rescue_from UpstreamTimeout, as: :upstream_timeout
      end

      expect(op.new.call({ provider: 'a' }).error.type).to eq(:upstream_timeout)
    end

    it 'inherits mappings, and a subclass declaration wins over its parent' do
      parent = Class.new(NextStation::Operation) do
        errors do
          error_type(:upstream_timeout) { message en: 'timeout' }
          error_type(:other) { message en: 'other' }
        end
        rescue_from UpstreamTimeout, as: :upstream_timeout
        process { step :boom }
        def boom(_state) = raise(UpstreamTimeout, 'x')
      end
      child = Class.new(parent)
      overriding = Class.new(parent) { rescue_from UpstreamTimeout, as: :other }

      expect(child.new.call.error.type).to eq(:upstream_timeout)
      expect(overriding.new.call.error.type).to eq(:other)
      expect(parent.new.call.error.type).to eq(:upstream_timeout)
    end

    it 'retries first and converts only the exception that survives the last attempt' do
      calls = 0
      op = Class.new(NextStation::Operation) do
        errors { error_type(:upstream_timeout) { message en: 'gave up' } }
        rescue_from UpstreamTimeout, as: :upstream_timeout
        process { step :flaky, attempts: 3, delay: 0, retry_if: ->(_state, error) { error.is_a?(UpstreamTimeout) } }
        define_method(:flaky) { |_state| (calls += 1) && raise(UpstreamTimeout, "try #{calls}") }
      end

      expect(op.new.call.error.message).to eq('gave up')
      expect(calls).to eq(3)
    end

    it 'raises when the declared error type does not exist' do
      op = operation_raising(UpstreamTimeout.new('x')) { rescue_from UpstreamTimeout, as: :missing }

      expect { op.new.call }.to raise_error(RuntimeError, /Undeclared error type: missing/)
    end

    it 'validates its arguments when declared' do
      expect { Class.new(NextStation::Operation) { rescue_from as: :x } }.to raise_error(ArgumentError, /at least one/)
      expect { Class.new(NextStation::Operation) { rescue_from 'nope', as: :x } }.to raise_error(ArgumentError, /Exception classes/)
      expect { Class.new(NextStation::Operation) { rescue_from String, as: :x } }.to raise_error(ArgumentError, /Exception classes/)
    end

    it 'converts exceptions raised by a nested operation the parent declared' do
      child = operation_raising(UpstreamTimeout.new('deep'))
      parent = Class.new(NextStation::Operation) do
        errors { error_type(:upstream_timeout) { message en: 'parent: %{provider}' } }
        rescue_from UpstreamTimeout, as: :upstream_timeout
        process { step :go }
        define_method(:go) { |state| call_operation(state, child, with_params: {}) }
      end

      expect(parent.new.call({ provider: 'acme' }).error.message).to eq('parent: acme')
    end
  end

  describe 'visibility of unexpected exceptions' do
    let(:events) { [] }
    let(:monitor) do
      monitor = Dry::Monitor::Notifications.new(:probe)
      %w[operation.start operation.stop operation.error step.start step.stop step.retry log.custom].each do |name|
        monitor.register_event(name)
      end
      monitor.subscribe('operation.error') { |event| events << [:error, event] }
      monitor.subscribe('operation.stop') { |event| events << [:stop, event] }
      monitor
    end

    around do |example|
      original = NextStation.config.monitor
      NextStation.config.monitor = monitor
      example.run
    ensure
      NextStation.config.monitor = original
    end

    it 'publishes operation.error with the exception, and no operation.stop' do
      error = RuntimeError.new('bug')
      expect { operation_raising(error).new.call }.to raise_error(RuntimeError)

      kinds = events.map(&:first)
      expect(kinds).to eq([:error])
      expect(events.first.last[:error]).to equal(error)
      expect(events.first.last[:operation]).to be_a(String).or be_nil
    end

    it 'publishes operation.stop, and no operation.error, for a mapped exception' do
      error = UpstreamTimeout.new('x')
      op = operation_raising(error) { rescue_from UpstreamTimeout, as: :upstream_timeout }
      op.new.call({ provider: 'a' })

      expect(events.map(&:first)).to eq([:stop])
      expect(events.first.last.to_h[:exception]).to equal(error)
    end

    it 'publishes operation.error, and no operation.stop, when the failure cannot be built' do
      op = operation_raising(UpstreamTimeout.new('x')) { rescue_from UpstreamTimeout, as: :upstream_timeout }

      expect { op.new.call }.to raise_error(NextStation::ErrorMessageError)
      expect(events.map(&:first)).to eq([:error])
    end

    it 'publishes operation.error when an error! template names a missing key' do
      op = Class.new(NextStation::Operation) do
        errors { error_type(:taken) { message en: '%{email} is taken' } }
        process { step :check }
        def check(_state) = error!(type: :taken)
      end

      expect { op.new.call }.to raise_error(NextStation::ErrorMessageError, /%\{email\}/)
      expect(events.map(&:first)).to eq([:error])
    end

    it 'still raises the original exception when the monitor does not know operation.error' do
      bare = Dry::Monitor::Notifications.new(:bare)
      %w[operation.start operation.stop step.start step.stop step.retry log.custom].each { |name| bare.register_event(name) }
      NextStation.config.monitor = bare

      expect { operation_raising(RuntimeError.new('bug')).new.call }.to raise_error(RuntimeError, 'bug')
    end

    it 'calls on_operation_error hooks of plugins, and not on_operation_stop' do
      seen = []
      probe = Module.new do
        define_singleton_method(:on_operation_error) { |_op, error, state| seen << [:error, error.message, state.class] }
        define_singleton_method(:on_operation_stop) { |_op, _result, _state| seen << [:stop] }
      end
      NextStation::Plugins.register(:error_hook_probe, probe)
      op = operation_raising(RuntimeError.new('bug')) { plugin :error_hook_probe }

      expect { op.new.call }.to raise_error(RuntimeError)
      expect(seen).to eq([[:error, 'bug', NextStation::State]])
    end
  end

  describe 'logging' do
    let(:output) { StringIO.new }
    let!(:original_monitor) { NextStation.config.monitor }

    # The monitor has no operation.error registered on purpose: the logging setup must cope with that.
    before do
      allow(NextStation.config.environment).to receive(:development?).and_return(false)
      monitor = Dry::Monitor::Notifications.new(:logging_probe)
      %w[operation.start operation.stop step.start step.stop step.retry log.custom].each { |name| monitor.register_event(name) }
      NextStation.config.logger = NextStation::Logging.build_logger(output)
      NextStation.config.monitor = monitor
      NextStation::Logging.setup!(monitor)
    end

    after do
      NextStation.config.logger = Logger.new($stdout)
      NextStation.config.monitor = original_monitor
    end

    it 'logs an unexpected exception at ERROR with its class, message and backtrace' do
      expect { operation_raising(ArgumentError.new('bad input')).new.call }.to raise_error(ArgumentError)

      entry = output.string.lines.map { |line| JSON.parse(line) }.find { |log| log.dig('origin', 'event') == 'operation.error' }
      expect(entry['level']).to eq('ERROR')
      expect(entry['message']).to include('ArgumentError', 'bad input')
      expect(entry.dig('payload', 'exception')).to eq('ArgumentError')
      expect(entry.dig('payload', 'backtrace')).not_to be_empty
    end

    it 'logs a rescued exception at WARN, with its class and message, while the result stays clean' do
      op = operation_raising(UpstreamTimeout.new('read timed out')) { rescue_from UpstreamTimeout, as: :upstream_timeout }
      op.new.call({ provider: 'acme' })

      entry = output.string.lines.map { |line| JSON.parse(line) }.find { |log| log.dig('origin', 'event') == 'operation.stop' }
      expect(entry['level']).to eq('WARN')
      expect(entry['message']).to include('UpstreamTimeout', 'read timed out')
      expect(entry['payload']).to include('error_type' => 'upstream_timeout', 'exception' => 'UpstreamTimeout')
    end
  end

  describe 'step names' do
    it 'are not shadowed by the gem internals (a step called `finish` works)' do
      op = Class.new(NextStation::Operation) do
        process do
          step :finish
          step :success_result
        end

        def finish(state) = state
        def success_result(state) = state.tap { state[:result] = :ok }
      end

      expect(op.new.call.value).to eq(:ok)
    end
  end
end
