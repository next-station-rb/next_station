# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Stateless operations' do
  let(:echo_class) do
    Class.new(NextStation::Operation) do
      process do
        step :remember_id
        step :echo_id
      end

      def remember_id(state)
        state[:remembered] = state.params[:id]
        state
      end

      def echo_id(state)
        sleep(rand * 0.002) # lets other threads run between the two steps
        state[:result] = state[:remembered]
        state
      end
    end
  end

  it 'freezes the instance after .new' do
    expect(echo_class.new).to be_frozen
  end

  # Today `call` rescues StandardError, so the FrozenError surfaces as a Failure(:exception).
  it 'rejects a step that stores per-call data in an instance variable' do
    op_class = Class.new(NextStation::Operation) do
      process { step :leaky }

      def leaky(state)
        @current_user = state.params[:user]
        state[:result] = :ok
        state
      end
    end

    result = op_class.new.call(user: 'bob')

    expect(result).to be_failure
    expect(result.error.message).to match(/frozen/i)
  end

  it 'keeps each concurrent call isolated when sharing one instance' do
    operation = echo_class.new
    mismatches = Queue.new

    threads = Array.new(20) do |thread_index|
      Thread.new do
        20.times do |call_index|
          id = (thread_index * 100) + call_index
          result = operation.call(id: id)
          mismatches << id unless result.success? && result.value == id
        end
      end
    end
    threads.each(&:join)

    expect(mismatches.size).to eq(0)
  end

  it 'reports the step name of its own call in publish_log, even when calls overlap' do
    seen = Queue.new
    NextStation.config.monitor.subscribe('log.custom') { |event| seen << event[:step_name] }

    op_class = Class.new(NextStation::Operation) do
      process do
        step :first
        step :second
      end

      def first(state)
        sleep(rand * 0.002)
        publish_log(state, :info, 'in first')
        state
      end

      def second(state)
        state[:result] = :done
        state
      end
    end

    operation = op_class.new
    Array.new(10) { Thread.new { 10.times { operation.call } } }.each(&:join)

    names = Array.new(seen.size) { seen.pop }
    expect(names.uniq).to eq([:first])
  end

  it 'does not freeze or mutate the deps hash given by the caller' do
    deps = { mailer: :fake }
    op_class = Class.new(NextStation::Operation) { depends mailer: -> { :real } }

    expect(op_class.new(deps: deps).dependency(:mailer)).to eq(:fake)
    expect(deps).not_to be_frozen
  end

  it 'resolves lambda defaults once, at build time, and not on every call' do
    built = 0
    op_class = Class.new(NextStation::Operation) do
      depends counter: -> { built += 1 }
      process { step :use_it }

      def use_it(state)
        state[:result] = dependency(:counter)
        state
      end
    end

    operation = op_class.new
    results = Array.new(3) { operation.call.value }

    expect(built).to eq(1)
    expect(results).to eq([1, 1, 1])
  end

  it 'passes the state to on_operation_stop hooks' do
    received = nil
    probe = Module.new do
      define_singleton_method(:on_operation_stop) { |_operation, _result, state| received = state }
    end
    NextStation::Plugins.register(:stop_state_probe, probe)

    op_class = Class.new(NextStation::Operation) do
      plugin :stop_state_probe
      process { step :work }

      def work(state)
        state[:result] = :ok
        state
      end
    end
    op_class.new.call(x: 1)

    expect(received).to be_a(NextStation::State)
    expect(received.params).to eq(x: 1)
  end
end
