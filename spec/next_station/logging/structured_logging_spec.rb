# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'config.structured_logging' do
  # Records what a structured logger (dry-logger, Hanami's logger) receives.
  let(:logger_class) do
    Class.new do
      attr_reader :lines

      def initialize = @lines = []

      %i[debug info warn error fatal].each do |level|
        define_method(level) { |message = nil, **fields| @lines << [level, message, fields] }
      end
    end
  end
  let(:logger) { logger_class.new }

  let(:operation) do
    Class.new(NextStation::Operation) do
      def self.name = 'Users::CreateUser'

      errors { error_type(:taken) { message en: 'Taken' } }
      process do
        step :create
      end

      def create(state)
        publish_log(state, :info, 'Creating user', email_domain: 'x.io')
        error!(type: :taken) if state.params[:taken]
        state.tap { state[:result] = :ok }
      end
    end
  end

  around do |example|
    previous = [NextStation.config.logger, NextStation.config.structured_logging]
    NextStation.config.logger = logger
    NextStation.config.structured_logging = true
    example.run
  ensure
    NextStation.config.logger, NextStation.config.structured_logging = previous
  end

  it 'passes the message as text and the fields as keywords' do
    operation.new.call(password: 'secret')

    level, message, fields = logger.lines.find { |_, _, f| f[:event] == 'operation.stop' }
    expect([level, message]).to eq([:info, 'completed operation: Users::CreateUser with success'])
    expect(fields).to include(operation: 'Users::CreateUser', event: 'operation.stop',
                              payload: hash_including(result: 'success'))
    expect(fields[:call_id]).to be_a(String)
  end

  it 'never passes the params' do
    operation.new.call(password: 'secret')

    expect(logger.lines.to_s).not_to include('secret')
  end

  it 'passes step and custom log fields' do
    operation.new.call

    _, message, fields = logger.lines.find { |_, _, f| f[:event] == 'log.custom' }
    expect(message).to eq('Creating user')
    expect(fields).to include(step_name: :create, payload: { email_domain: 'x.io' })
  end

  it 'leaves out an empty payload' do
    operation.new.call

    _, _, fields = logger.lines.find { |_, _, f| f[:event] == 'operation.start' }
    expect(fields).not_to have_key(:payload)
  end

  it 'passes the error type of a Failure' do
    operation.new.call(taken: true)

    expect(logger.lines.find { |_, _, f| f[:event] == 'operation.stop' }[2][:payload]).to include(error_type: 'taken')
  end
end
