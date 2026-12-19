# frozen_string_literal: true

require 'json'
require 'hanami/action'

module NextStation
  # Renders operation results from a Hanami action (hanami-action 3.0 or newer). Optional: include it where you want
  # it, usually in the app's base action.
  #
  # Each error type is mapped to an HTTP status once, at class level, instead of in every action. Types without a
  # mapping use the default status (422). The error body never includes `msg_keys`, because they usually carry the
  # params (passwords included).
  #
  # Hanami builds each action once and shares it between requests, so the helpers keep nothing in the action: they
  # take the `response` of `#handle` as their first argument.
  #
  # It also brings `Success` and `Failure` into the action's constant lookup, for shorter `case/in` patterns.
  #
  # @example
  #   module Bookshelf
  #     module Actions
  #       module Users
  #         class Create < Bookshelf::Action
  #           include NextStation::Action
  #           include Deps['operations.users.create_user']
  #
  #           config.formats.accept :json
  #
  #           error_status email_taken: :conflict, not_found: :not_found
  #
  #           def handle(request, response)
  #             render_result response, create_user.call(request.params[:user]), status: :created
  #           end
  #         end
  #       end
  #     end
  #   end
  module Action
    Success = Result::Success
    Failure = Result::Failure

    DEFAULT_ERROR_STATUS = 422
    DEFAULT_ERROR_STATUSES = { validation: DEFAULT_ERROR_STATUS }.freeze

    # @api private
    def self.included(base)
      super
      base.extend(ClassMethods)
    end

    # Class level macros. Each class keeps its own frozen values and reads its parent's until it sets them, so a
    # subclass can extend the mapping without changing its parent.
    module ClassMethods
      # Maps error types to HTTP statuses. Subclasses inherit the mapping and can extend it.
      # @example error_status email_taken: :conflict, not_found: 404
      # @param mapping [Hash{Symbol => Symbol, Integer}]
      # @raise [ArgumentError] On a type that is not a Symbol or a status Hanami does not know.
      def error_status(mapping)
        statuses = mapping.to_h do |type, status|
          raise ArgumentError, "Error types are Symbols, got #{type.inspect}" unless type.is_a?(Symbol)

          [type, Action.status_code(status)]
        end
        @next_station_error_statuses = next_station_error_statuses.merge(statuses).freeze
      end

      # The status for error types without a mapping (422 unless changed).
      # @example default_error_status :bad_request
      # @param status [Symbol, Integer]
      def default_error_status(status)
        @next_station_default_error_status = Action.status_code(status)
      end

      # @return [Hash{Symbol => Integer}]
      def next_station_error_statuses
        @next_station_error_statuses || inherited_next_station_value(:next_station_error_statuses,
                                                                     DEFAULT_ERROR_STATUSES)
      end

      # @return [Integer]
      def next_station_default_error_status
        @next_station_default_error_status || inherited_next_station_value(:next_station_default_error_status,
                                                                           DEFAULT_ERROR_STATUS)
      end

      private

      def inherited_next_station_value(reader, default)
        superclass.respond_to?(reader) ? superclass.public_send(reader) : default
      end
    end

    # Hanami's own lookup, so the action accepts the same symbols as `response.status=` (`:unprocessable_entity`
    # and `:unprocessable_content` both included).
    # @api private
    def self.status_code(status)
      ::Hanami::Http::Status.lookup(status)
    rescue ::Hanami::Action::UnknownHttpStatusError
      raise ArgumentError, "Unrecognized status code #{status.inspect}"
    end

    private

    # Renders a Success as JSON with `status` (or an empty body when its value is nil), and a Failure with the status
    # mapped to its error type.
    # @param response [Hanami::Action::Response]
    # @param result [NextStation::Result]
    # @param status [Symbol, Integer] The status of a Success.
    # @yieldparam value [Object] The Success value, to serialize it before rendering.
    # @example render_result response, result, status: :created
    # @example render_result(response, result) { |user| UserSerializer.new(user).to_h }
    def render_result(response, result, status: :ok)
      raise ArgumentError, "Expected a NextStation::Result, got #{result.class}" unless result.is_a?(Result)

      if result.success?
        value = block_given? ? yield(result.value) : result.value
        render_success(response, value, status)
      else
        render_failure(response, result.error)
      end
    end

    # @param error [NextStation::Result::Error]
    # @return [Integer]
    def error_status_for(error)
      self.class.next_station_error_statuses.fetch(error.type, self.class.next_station_default_error_status)
    end

    # Override it to change how a Success is rendered (a view, for example).
    def render_success(response, value, status)
      response.status = status
      render_json(response, value) unless value.nil?
    end

    # Override it to change how a Failure is rendered.
    def render_failure(response, error)
      response.status = error_status_for(error)
      render_json(response, { error: error_body(error) })
    end

    # Override it to change the error body. Keep `msg_keys` out of it.
    # @param error [NextStation::Result::Error]
    # @return [Hash]
    def error_body(error)
      body = { type: error.type, message: error.message, details: error.details }
      body[:help_url] = error.help_url if error.help_url
      body
    end

    # Values that convert to a Hash (a Dry::Struct result, for example) are rendered as that Hash.
    def render_json(response, value)
      response.format = :json
      response.body = JSON.generate(value.respond_to?(:to_hash) ? value.to_hash : value)
    end
  end
end
