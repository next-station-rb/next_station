# frozen_string_literal: true

require_relative 'next_station/config'

# NextStation is a lightweight, service-object like framework for Ruby
# that emphasizes structured operations, railway-oriented programming,
# and strong validation.
module NextStation

 # Base error class for all NextStation errors
  class Error < StandardError; end

  # Raised when a step method returns something other than a NextStation::State object.
  # This ensures that the Railway flow is maintained throughout the operation.
  class StepReturnValueError < Error; end

  # Raised when the operation finishes but the expected result key is missing from the state.
  class MissingResultKeyError < Error; end

  # Raised when the result does not match the defined schema.
  class ResultShapeError < Error; end

  # Raised when both a Dry::Struct class and a block are provided to result_schema.
  class DoubleResultSchemaError < Error; end

  # Raised when there is a configuration error related to validations.
  class ValidationError < Error; end

  # Raised when an error message template names a key that was not provided.
  class ErrorMessageError < Error; end

  # Raised when a `transaction` block cannot run (no adapter) or was rolled back without a Failure.
  class TransactionError < Error; end

  # Raised when a message has no translation to use: none in the locale of the call with
  # `missing_translation: :raise`, or none in any locale at all.
  class MissingTranslationError < Error; end

  autoload :Contract, File.expand_path('next_station/contract', __dir__)
  # Loads hanami-action, so only on first use (`include NextStation::Action`).
  autoload :Action, File.expand_path('next_station/action', __dir__)

  # Whether an operation already reported this unexpected exception: true in the outer operations it crosses on
  # its way up from a nested one, so an `on_operation_error` hook can send it to an error tracker once.
  # @param exception [Exception]
  # @return [Boolean]
  # @example
  #   def self.on_operation_error(operation, error, state)
  #     ErrorTracker.capture(error) unless NextStation.already_reported?(error)
  #   end
  def self.already_reported?(exception)
    Operation::Lifecycle.reported?(exception)
  end
end

require_relative 'next_station/version'
require_relative 'next_station/types'
require_relative 'next_station/errors'
require_relative 'next_station/plugins'
require_relative 'next_station/state'
require_relative 'next_station/result'
require_relative 'next_station/transactions'
require_relative 'next_station/operation'

require_relative 'next_station/railtie' if defined?(::Rails::Railtie)
require_relative 'next_station/hanami_extension' if defined?(::Hanami::App)
# The `hanami` CLI requires the gems of the :cli group: the generators are registered then (see HanamiCLI).
require_relative 'next_station/hanami_cli' if defined?(::Hanami::CLI)
