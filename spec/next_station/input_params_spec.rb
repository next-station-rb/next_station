# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Operation input params' do
  let(:operation_class) do
    Class.new(NextStation::Operation) do
      validate_with do
        params { required(:email).filled(:string) }
      end

      process do
        step :validation
        step :echo
      end

      def echo(state)
        state[:result] = state.params
        state
      end
    end
  end

  let(:hash_like) do
    Struct.new(:data) do
      def to_h = data
    end
  end

  it 'converts input that responds to to_h before validating it' do
    result = operation_class.new.call(hash_like.new({ 'email' => 'a@b.c', 'admin' => true }))

    expect(result.value).to eq(email: 'a@b.c')
  end

  it 'converts the input given with the params: keyword form' do
    result = operation_class.new.call(params: hash_like.new({ email: 'a@b.c' }))

    expect(result.value).to eq(email: 'a@b.c')
  end

  it 'publishes the converted params in operation.start' do
    payloads = []
    NextStation.config.monitor.subscribe('operation.start') { |event| payloads << event[:params] }

    operation_class.new.call(hash_like.new({ email: 'a@b.c' }))

    expect(payloads.last).to eq(email: 'a@b.c')
  end
end
