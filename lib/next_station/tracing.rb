# frozen_string_literal: true

module NextStation
  # OpenTelemetry support. NextStation never requires OpenTelemetry: everything here looks for it when it runs,
  # so the order in which the gems load does not matter.
  #
  # - Log lines carry the `trace_id` and `span_id` of the current span, whenever OpenTelemetry is loaded.
  # - With `config.tracing = true`, every operation opens a span (named after the operation) and every attempt
  #   of a step a child span (`Operation/step`). A nested operation's span is a child of the step that called
  #   it, under whatever span the app opened (a request, a job).
  #
  # A `Failure` sets the span status to error, with its type as description and in `next_station.error.type`.
  # An unexpected exception is recorded on the span (`record_exception`) before it propagates, as is one that a
  # `rescue_from` turned into a Failure.
  # @api private
  module Tracing
    # Name of the instrumentation scope (the tracer) NextStation's spans belong to.
    TRACER_NAME = 'next_station'

    module_function

    # @return [Boolean] Whether the OpenTelemetry API is loaded.
    def available?
      defined?(::OpenTelemetry::Trace) ? true : false
    end

    # @return [Boolean] Whether operations and steps open spans.
    def enabled?
      NextStation.config[:tracing] && available?
    end

    # @return [Hash{Symbol => String}] `trace_id` and `span_id` of the current span, or none outside a span.
    def current_ids
      return {} unless available?

      context = ::OpenTelemetry::Trace.current_span.context
      return {} unless context.valid?

      { trace_id: context.hex_trace_id, span_id: context.hex_span_id }
    end

    # Runs the block in the span of an operation, when tracing is enabled.
    # @param operation_class [Class]
    # @param call [Hash] The call's keys (see {Operation::Lifecycle.enter_call}).
    # @yieldparam span [OpenTelemetry::Trace::Span, nil]
    def in_operation(operation_class, call, &block)
      return yield(nil) unless enabled?

      attributes = {
        'next_station.operation' => operation_name(operation_class),
        'next_station.call_id' => call[:call_id],
        'next_station.depth' => call[:depth]
      }
      in_span(operation_name(operation_class), attributes, &block)
    end

    # Runs the block in the span of one attempt of a step, when tracing is enabled.
    # @param operation_class [Class]
    # @param step_name [Symbol]
    # @param attempt [Integer]
    # @yieldparam span [OpenTelemetry::Trace::Span, nil]
    def in_step(operation_class, step_name, attempt, &block)
      return yield(nil) unless enabled?

      name = operation_name(operation_class)
      attributes = {
        'next_station.operation' => name,
        'next_station.step' => step_name.to_s,
        'next_station.step.attempt' => attempt
      }
      in_span("#{name}/#{step_name}", attributes, &block)
    end

    # Marks the operation span with the outcome of its result.
    # @param span [OpenTelemetry::Trace::Span, nil]
    # @param result [NextStation::Result]
    # @param rescued [Exception, nil] The exception a `rescue_from` turned into the failure.
    def record_result(span, result, rescued)
      return unless span

      span.record_exception(rescued) if rescued
      mark_failure(span, result.error.type) if result.failure?
    end

    # Marks an attempt that is retried, with its exception when it raised one: the span ends without an error.
    # @param error [Exception, nil]
    def record_retry(span, error)
      return unless span

      span.add_event('next_station.retry')
      span.record_exception(error) if error && !error.is_a?(Operation::Halt)
    end

    def in_span(name, attributes)
      span = tracer.start_span(name, attributes: attributes, kind: :internal)
      begin
        ::OpenTelemetry::Trace.with_span(span) { yield span }
      rescue Operation::Halt => e
        mark_failure(span, e.error ? e.error.type : e.type)
        raise
      rescue Exception => e # rubocop:disable Lint/RescueException -- recorded, then raised again untouched
        span.record_exception(e)
        span.status = ::OpenTelemetry::Trace::Status.error(e.class.name)
        raise
      ensure
        span.finish
      end
    end

    def mark_failure(span, type)
      span.set_attribute('next_station.error.type', type.to_s)
      span.status = ::OpenTelemetry::Trace::Status.error(type.to_s)
    end

    def tracer
      ::OpenTelemetry.tracer_provider.tracer(TRACER_NAME, NextStation::VERSION)
    end

    def operation_name(operation_class)
      operation_class.name || 'AnonymousOperation'
    end
    private_class_method :in_span, :mark_failure, :tracer, :operation_name
  end
end
