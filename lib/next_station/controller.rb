# frozen_string_literal: true

require 'active_support/concern'
require 'active_support/core_ext/class/attribute'
require 'rack/utils'

module NextStation
  # Renders operation results from a Rails controller. Optional: include it where you want it.
  #
  # Each error type is mapped to an HTTP status once, at class level, instead of in every action. Types without a
  # mapping use the default status (422). The error body never includes `msg_keys`, because they usually carry the
  # params (passwords included).
  #
  # It also brings `Success` and `Failure` into the controller's constant lookup, for shorter `case/in` patterns.
  #
  # @example
  #   class UsersController < ApplicationController
  #     include NextStation::Controller
  #
  #     error_status email_taken: :conflict, not_found: :not_found
  #
  #     def create
  #       render_result Users::CreateUser.new.call(user_params), status: :created
  #     end
  #   end
  module Controller
    extend ActiveSupport::Concern

    Success = Result::Success
    Failure = Result::Failure

    # 422 as a number: Rack 3.1 renamed `:unprocessable_entity` and warns when the old name is used.
    DEFAULT_ERROR_STATUS = 422

    included do
      class_attribute :next_station_error_statuses, instance_accessor: false,
                                                    default: { validation: DEFAULT_ERROR_STATUS }.freeze
      class_attribute :next_station_default_error_status, instance_accessor: false, default: DEFAULT_ERROR_STATUS
    end

    class_methods do
      # Maps error types to HTTP statuses. Subclasses inherit the mapping and can extend it.
      # @example error_status email_taken: :conflict, not_found: 404
      # @param mapping [Hash{Symbol => Symbol, Integer}]
      # @raise [ArgumentError] On a type that is not a Symbol or a status Rack does not know.
      def error_status(mapping)
        statuses = mapping.to_h do |type, status|
          raise ArgumentError, "Error types are Symbols, got #{type.inspect}" unless type.is_a?(Symbol)

          [type, Rack::Utils.status_code(status)]
        end
        self.next_station_error_statuses = next_station_error_statuses.merge(statuses).freeze
      end

      # The status for error types without a mapping (422 unless changed).
      # @example default_error_status :bad_request
      # @param status [Symbol, Integer]
      def default_error_status(status)
        self.next_station_default_error_status = Rack::Utils.status_code(status)
      end
    end

    # Every helper is private: a public method in a controller would become a routable action.
    private

    # Renders a Success as JSON with `status` (or `head status` when its value is nil), and a Failure with the
    # status mapped to its error type.
    # @param result [NextStation::Result]
    # @param status [Symbol, Integer] The status of a Success.
    # @yieldparam value [Object] The Success value, to serialize it before rendering.
    # @example render_result result, status: :created
    # @example render_result(result) { |user| UserSerializer.new(user).as_json }
    def render_result(result, status: :ok)
      raise ArgumentError, "Expected a NextStation::Result, got #{result.class}" unless result.is_a?(Result)

      if result.success?
        value = block_given? ? yield(result.value) : result.value
        render_success(value, status)
      else
        render_failure(result.error)
      end
    end

    # @param error [NextStation::Result::Error]
    # @return [Integer]
    def error_status_for(error)
      self.class.next_station_error_statuses.fetch(error.type, self.class.next_station_default_error_status)
    end

    # Override it to change how a Success is rendered.
    def render_success(value, status)
      return head(status) if value.nil?

      render json: value, status: status
    end

    # Override it to change how a Failure is rendered.
    def render_failure(error)
      render json: { error: error_body(error) }, status: error_status_for(error)
    end

    # Override it to change the error body. Keep `msg_keys` out of it.
    # @param error [NextStation::Result::Error]
    # @return [Hash]
    def error_body(error)
      body = { type: error.type, message: error.message, details: error.details }
      body[:help_url] = error.help_url if error.help_url
      body
    end
  end
end
