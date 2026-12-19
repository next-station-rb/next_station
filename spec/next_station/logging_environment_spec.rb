# frozen_string_literal: true

require 'spec_helper'
require 'stringio'

RSpec.describe 'Log formatting' do
  let(:environment) { NextStation::Environment.new }
  let(:output) { StringIO.new }
  let(:operation) do
    Class.new(NextStation::Operation) do
      def self.name = 'Users::CreateUser'
      process { step :go }
      def go(state) = state.tap { state[:result] = :ok }
    end
  end

  let!(:original_config) { NextStation.config.values.slice(:logger, :environment, :log_formatter, :monitor, :logging_level) }

  before do
    NextStation.config.logging_level = :info
    NextStation.config.environment = environment
    %w[RAILS_ENV RACK_ENV APP_ENV RUBY_ENV].each { |var| ENV.delete(var) }
    monitor = NextStation.config.monitor.class.new(:formatting_probe)
    %w[operation.start operation.stop operation.error step.start step.stop step.retry log.custom].each do |name|
      monitor.register_event(name)
    end
    NextStation.config.monitor = monitor
    NextStation::Logging.setup!(monitor)
  end

  after do
    original_config.each { |key, value| NextStation.config.public_send(:"#{key}=", value) }
  end

  describe 'NextStation::Logging.formatter' do
    it 'is Console in development' do
      ENV['RAILS_ENV'] = 'development'
      expect(NextStation::Logging.formatter).to be_an_instance_of(NextStation::Logging::Formatter::Console)
    end

    it 'is Json in production and in any other environment' do
      %w[production staging].each do |env|
        ENV['RAILS_ENV'] = env
        expect(NextStation::Logging.formatter).to be_an_instance_of(NextStation::Logging::Formatter::Json)
      end
    end

    it 'follows an environment set as a string' do
      NextStation.configure { |config| config.environment = 'dev' }
      expect(NextStation::Logging.formatter).to be_an_instance_of(NextStation::Logging::Formatter::Console)
    end

    it 'is config.log_formatter when set' do
      custom = proc { |_severity, _time, _progname, entry| "custom #{entry[:message]}\n" }
      NextStation.config.log_formatter = custom
      expect(NextStation::Logging.formatter).to equal(custom)
    end
  end

  context 'when writing to the configured logger' do
    before { ENV['RAILS_ENV'] = 'production' }

    it 'writes one bare JSON object per line with build_logger' do
      NextStation.config.logger = NextStation::Logging.build_logger(output)
      operation.new.call

      lines = output.string.lines.map { |line| JSON.parse(line) }
      expect(lines.map { |line| line.dig('origin', 'event') }).to eq(%w[operation.start operation.stop])
    end

    it 'hands a host logger a rendered String and keeps its own formatter (as with Rails.logger)' do
      host_formatter = proc { |severity, _time, _progname, message| "[host #{severity}] #{message.class}: #{message}\n" }
      host = Logger.new(output).tap { |logger| logger.formatter = host_formatter }
      NextStation.config.logger = host
      operation.new.call

      expect(host.formatter).to equal(host_formatter)
      first = output.string.lines.first
      expect(first).to start_with('[host INFO] String: {')
      expect(JSON.parse(first.split('String: ', 2).last).dig('origin', 'operation')).to eq('Users::CreateUser')
    end

    it 'does not dump the state, the result or the params into a host logger' do
      NextStation.config.logger = Logger.new(output)
      operation.new.call({ password: 's3cret' })

      expect(output.string).not_to include('s3cret', 'NextStation::State', 'Result::Success')
    end

    it 'still accepts a logger that carries a NextStation formatter (0.x style), without rendering twice' do
      NextStation.config.logger = Logger.new(output).tap do |logger|
        logger.formatter = NextStation::Logging::Formatter::Json.new
      end
      operation.new.call

      expect(JSON.parse(output.string.lines.first)['message']).to eq('Started operation: Users::CreateUser')
    end
  end
end
