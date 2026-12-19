# frozen_string_literal: true

require 'spec_helper'
require 'dry/auto_inject'

RSpec.describe 'deps: with constructor injection' do
  # A container that records what it resolves, so a spec can tell an overridden component was never built.
  let(:resolved) { [] }
  let(:container) do
    log = resolved
    Class.new do
      define_method(:[]) do |key|
        log << key
        :"real_#{key}"
      end
      define_method(:key?) { |_key| true }
    end.new
  end
  let(:import) { Dry::AutoInject(container) }

  let(:operation_class) do
    inject = import
    Class.new(NextStation::Operation) do
      include inject['notifier']

      depends clock: -> { :real_clock }

      process { step :work }

      def work(state)
        state[:result] = { notifier: notifier, clock: dependency(:clock) }
        state
      end
    end
  end

  it 'resolves both kinds of dependency by default' do
    expect(operation_class.new.call.value).to eq(notifier: :real_notifier, clock: :real_clock)
  end

  it 'overrides an injected component through deps:, without resolving it from the container' do
    operation = operation_class.new(deps: { notifier: :fake_notifier, clock: :fake_clock })

    expect(operation.call.value).to eq(notifier: :fake_notifier, clock: :fake_clock)
    expect(resolved).to be_empty
  end

  it 'still takes the component as a keyword of the constructor' do
    expect(operation_class.new(notifier: :fake_notifier).call.value[:notifier]).to eq(:fake_notifier)
  end

  it 'routes deps: in the class-level call' do
    result = operation_class.call({}, {}, deps: { notifier: :fake_notifier })

    expect(result.value).to eq(notifier: :fake_notifier, clock: :real_clock)
  end

  it 'routes deps: in call_operation' do
    child = operation_class
    parent = Class.new(NextStation::Operation) do
      process { step :run }

      define_method(:run) do |state|
        call_operation(state, child, deps: { notifier: :fake_notifier }, store_result_in_key: :result)
      end
    end

    expect(parent.call.value).to eq(notifier: :fake_notifier, clock: :real_clock)
  end

  it 'routes deps: in subclasses, which inherit both kinds of dependency' do
    child = Class.new(operation_class)

    expect(child.new(deps: { notifier: :fake_notifier }).call.value)
      .to eq(notifier: :fake_notifier, clock: :real_clock)
  end

  it 'works with an initialize written by hand' do
    op_class = Class.new(NextStation::Operation) do
      attr_reader :mailer

      def initialize(mailer: :real_mailer, **rest)
        @mailer = mailer
        super(**rest)
      end
    end

    expect(op_class.new(deps: { mailer: :fake_mailer }).mailer).to eq(:fake_mailer)
    expect(op_class.new.mailer).to eq(:real_mailer)
  end

  it 'refuses a name that nothing takes, such as a typo' do
    expect { operation_class.new(deps: { notifer: :fake }) }
      .to raise_error(ArgumentError, /has no dependency named :notifer/)
  end

  it 'refuses an undeclared name without constructor injection too' do
    op_class = Class.new(NextStation::Operation) { depends mailer: -> { :real } }

    expect { op_class.new(deps: { mailr: :fake }) }.to raise_error(ArgumentError, /no dependency named :mailr/)
  end

  it 'refuses a component given both in deps: and as a keyword' do
    expect { operation_class.new(notifier: :a, deps: { notifier: :b }) }
      .to raise_error(ArgumentError, /:notifier both in deps: and as a keyword/)
  end

  it 'keeps a name declared with depends in deps:, even when the constructor also takes it' do
    inject = import
    op_class = Class.new(NextStation::Operation) do
      include inject['clock']
      depends clock: -> { :depends_clock }
    end
    operation = op_class.new(deps: { clock: :fake_clock })

    expect(operation.dependency(:clock)).to eq(:fake_clock)
    expect(operation.clock).to eq(:real_clock)
  end
end
