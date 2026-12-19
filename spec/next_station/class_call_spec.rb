# frozen_string_literal: true

require 'spec_helper'

RSpec.describe NextStation::Operation, '.call' do
  let(:operation_class) do
    Class.new(described_class) do
      depends greeter: -> { ->(name) { "Hello #{name}" } } # the outer lambda builds the dependency

      errors { error_type(:missing) { message en: 'Name is missing', es: 'Falta el nombre' } }

      process { step :greet }

      def greet(state)
        error!(type: :missing) unless state.params[:name]
        state[:result] = dependency(:greeter).call(state.params[:name])
        state
      end
    end
  end

  it 'accepts params without braces, as the instance call does' do
    expect(operation_class.call(name: 'Ann').value).to eq('Hello Ann')
  end

  it 'accepts params, context and deps' do
    result = operation_class.call({ name: 'Ann' }, {}, deps: { greeter: ->(name) { "Hi #{name}" } })

    expect(result.value).to eq('Hi Ann')
    expect(operation_class.call({}, { locale: :es }).error.message).to eq('Falta el nombre')
  end

  it 'takes keywords after a params Hash as the context' do
    expect(operation_class.call({}, locale: :es).error.message).to eq('Falta el nombre')
  end

  it 'refuses a context given both as a Hash and as keywords' do
    expect { operation_class.call({}, { locale: :es }, locale: :en) }
      .to raise_error(ArgumentError, /context Hash and context keywords/)
  end

  it 'calls with empty params when given none' do
    expect(operation_class.call.error.type).to eq(:missing)
  end
end
