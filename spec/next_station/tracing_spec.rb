# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
# Loaded after next_station on purpose (spec_helper requires it first): the order must not matter.
require 'opentelemetry/sdk'

OpenTelemetry.logger = Logger.new(nil)
TRACING_SPEC_EXPORTER = OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new
OpenTelemetry::SDK.configure do |config|
  config.add_span_processor(OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(TRACING_SPEC_EXPORTER))
end

RSpec.describe 'OpenTelemetry tracing' do
  let(:exporter) { TRACING_SPEC_EXPORTER }
  let(:app_tracer) { OpenTelemetry.tracer_provider.tracer('app') }
  let(:output) { StringIO.new }
  let(:spans) { exporter.finished_spans }
  let(:logs) { output.string.lines.map { |line| JSON.parse(line) } }

  let(:child_class) do
    Class.new(NextStation::Operation) do
      errors { error_type(:not_found) { message en: 'Not found' } }
      process { step :work }

      def work(state)
        publish_log(state, :info, 'working')
        raise ArgumentError, 'bug' if state.params[:explode]

        error!(type: :not_found) if state.params[:missing]

        state[:result] = :child
        state
      end
    end
  end

  let(:parent_class) do
    Class.new(NextStation::Operation) do
      process { step :call_child }

      def call_child(state)
        call_operation(state, Child, with_params: state.params)
        state[:result] = :parent
        state
      end
    end
  end

  around do |example|
    original = NextStation.config.to_h.slice(:logger, :log_formatter, :tracing)
    NextStation.config.logger = NextStation::Logging.build_logger(output)
    NextStation.config.log_formatter = NextStation::Logging::Formatter::Json.new
    exporter.reset
    example.run
  ensure
    original.each { |key, value| NextStation.config.public_send("#{key}=", value) }
  end

  before do
    stub_const('Child', child_class)
    stub_const('Parent', parent_class)
  end

  def span_named(name)
    spans.find { |span| span.name == name } || raise("no span #{name}, got #{spans.map(&:name)}")
  end

  describe 'log lines' do
    it 'carry the ids of the current span, although next_station loaded before OpenTelemetry' do
      loaded = $LOADED_FEATURES
      expect(loaded.index { |f| f.end_with?('/next_station.rb') })
        .to be < loaded.index { |f| f.end_with?('/opentelemetry/sdk.rb') }

      app_span = nil
      app_tracer.in_span('request') do |span|
        app_span = span
        Parent.call
      end

      expect(logs.map { |log| log['trace_id'] }.uniq).to eq([app_span.context.hex_trace_id])
      expect(logs.map { |log| log['span_id'] }.uniq).to eq([app_span.context.hex_span_id])
    end

    it 'carry no ids outside a span' do
      Parent.call

      expect(logs).to all(satisfy { |log| !log.key?('trace_id') && !log.key?('span_id') })
    end

    it 'show short ids in the console format' do
      NextStation.config.log_formatter = NextStation::Logging::Formatter::Console.new
      app_tracer.in_span('request') { Parent.call }

      expect(output.string.lines).to all(match(/trace=\h{8} span=\h{8}/))
    end
  end

  describe 'with config.tracing off' do
    it 'opens no span' do
      app_tracer.in_span('request') { Parent.call }

      expect(spans.map(&:name)).to eq(['request'])
    end
  end

  describe 'with config.tracing on' do
    before { NextStation.config.tracing = true }

    it 'opens a span per operation and per step, nested under the caller' do
      app_tracer.in_span('request') { Parent.call }

      request = span_named('request')
      parent = span_named('Parent')
      parent_step = span_named('Parent/call_child')
      child = span_named('Child')
      child_step = span_named('Child/work')

      expect(parent.parent_span_id).to eq(request.span_id)
      expect(parent_step.parent_span_id).to eq(parent.span_id)
      expect(child.parent_span_id).to eq(parent_step.span_id)
      expect(child_step.parent_span_id).to eq(child.span_id)
      expect(spans.map(&:trace_id).uniq).to eq([request.trace_id])
      expect(child_step.attributes).to include('next_station.operation' => 'Child', 'next_station.step' => 'work',
                                               'next_station.step.attempt' => 1)
      expect(child.attributes).to include('next_station.operation' => 'Child', 'next_station.depth' => 1)
      expect(spans).to all(satisfy { |span| span.status.code != OpenTelemetry::Trace::Status::ERROR })
    end

    it 'tags a log line with the span of its step' do
      Parent.call

      working = logs.find { |log| log['message'] == 'working' }
      expect(working['span_id']).to eq(span_named('Child/work').span_id.unpack1('H*'))
    end

    it 'marks a Failure as an error with its type, without recording an exception' do
      Parent.call(missing: true)

      %w[Child/work Child Parent/call_child Parent].each do |name|
        span = span_named(name)
        expect(span.status.code).to eq(OpenTelemetry::Trace::Status::ERROR)
        expect(span.status.description).to eq('not_found')
        expect(span.attributes['next_station.error.type']).to eq('not_found')
        expect(Array(span.events).map(&:name)).not_to include('exception')
      end
    end

    it 'records an unexpected exception on every span it crosses' do
      expect { Parent.call(explode: true) }.to raise_error(ArgumentError, 'bug')

      %w[Child/work Child Parent/call_child Parent].each do |name|
        span = span_named(name)
        expect(span.status.code).to eq(OpenTelemetry::Trace::Status::ERROR)
        expect(span.events.map(&:name)).to include('exception')
      end
    end

    it 'records the exception a rescue_from turned into a Failure' do
      operation = Class.new(NextStation::Operation) do
        errors { error_type(:timeout) { message en: 'Timeout' } }
        rescue_from IOError, as: :timeout
        process { step :fetch }
        def fetch(_state) = raise(IOError, 'slow')
      end
      stub_const('Fetch', operation)

      expect(Fetch.call.error.type).to eq(:timeout)
      span = span_named('Fetch')
      expect(span.status.description).to eq('timeout')
      expect(span.events.map { |event| event.attributes['exception.type'] }).to include('IOError')
    end

    it 'opens a span per attempt of a retried step' do
      attempts = 0
      operation = Class.new(NextStation::Operation) do
        process { step :flaky, attempts: 2, retry_if: ->(_state, error) { error.is_a?(IOError) } }
        define_method(:flaky) do |state|
          attempts += 1
          raise IOError, 'flaky' if attempts == 1

          state[:result] = :ok
          state
        end
      end
      stub_const('Flaky', operation)

      expect(Flaky.call.value).to eq(:ok)
      steps = spans.select { |span| span.name == 'Flaky/flaky' }
      expect(steps.map { |span| span.attributes['next_station.step.attempt'] }).to eq([1, 2])
      expect(steps.first.events.map(&:name)).to include('next_station.retry', 'exception')
      expect(steps.map { |span| span.status.code }).not_to include(OpenTelemetry::Trace::Status::ERROR)
    end

    it 'does nothing while OpenTelemetry is not loaded' do
      allow(NextStation::Tracing).to receive(:available?).and_return(false)

      expect(Parent.call.value).to eq(:parent)
      expect(spans).to be_empty
      expect(NextStation::Tracing.current_ids).to eq({})
    end
  end
end
