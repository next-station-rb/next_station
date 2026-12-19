# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Result pattern matching' do
  let(:operation_class) do
    Class.new(NextStation::Operation) do
      errors do
        error_type(:email_taken) { message en: 'The email %{email} is taken' }
      end

      process { step :create }

      def create(state)
        error!(type: :email_taken, msg_keys: { email: state.params[:email] }, details: { field: :email }) if
          state.params[:email] == 'taken@x.io'
        state[:result] = { id: 1, email: state.params[:email] }
        state
      end
    end
  end

  def outcome(result)
    case result
    in NextStation::Result::Success(value: { id: })
      [:created, id]
    in NextStation::Result::Failure(type: :email_taken, message:, details: { field: })
      [:taken, message, field]
    in NextStation::Result::Failure(error:)
      [:other, error.type]
    end
  end

  it 'matches a Success by its value' do
    expect(outcome(operation_class.new.call(email: 'new@x.io'))).to eq([:created, 1])
  end

  it 'matches a Failure by the fields of its error' do
    expect(outcome(operation_class.new.call(email: 'taken@x.io')))
      .to eq([:taken, 'The email taken@x.io is taken', :email])
  end

  it 'matches a Failure through its error object' do
    result = operation_class.new.call(email: 'taken@x.io')

    case result
    in NextStation::Result::Failure(error: { type: :email_taken, msg_keys: { email: } })
      expect(email).to eq('taken@x.io')
    end
  end

  it 'supports positional patterns' do
    error = NextStation::Result::Error.new(type: :oops)

    expect((NextStation::Result::Success.new(5) in NextStation::Result::Success(5))).to be(true)
    expect((NextStation::Result::Failure.new(error) in NextStation::Result::Failure(^error))).to be(true)
  end

  it 'does not match the other kind of result' do
    expect((NextStation::Result::Success.new(1) in NextStation::Result::Failure)).to be(false)
    expect((NextStation::Result::Success.new(1) in NextStation::Result::Failure(type: :oops))).to be(false)
  end

  describe 'with an enforced result schema' do
    let(:schema) { Class.new { def self.new(_raw) = raise(ArgumentError, 'bad shape') } }

    subject(:result) { NextStation::Result::Success.new({ id: 1 }, schema: schema, enforced: true) }

    it 'does not build the value when the pattern does not ask for it' do
      expect((result in NextStation::Result::Success)).to be(true)
    end

    it 'raises the shape error when the pattern asks for the value' do
      expect { result in NextStation::Result::Success(value:) }.to raise_error(NextStation::ResultShapeError)
    end
  end

  it 'exposes the error as a Hash' do
    error = NextStation::Result::Error.new(type: :oops, message: 'Oops', details: { a: 1 })

    expect(error.to_h).to eq(type: :oops, message: 'Oops', help_url: nil, details: { a: 1 }, msg_keys: {},
                                 locale: nil)
  end
end
