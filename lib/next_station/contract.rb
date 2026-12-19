# frozen_string_literal: true

require 'dry-validation'

module NextStation
  # Base class for validation contracts that use NextStation's translated messages, as `validate_with do ... end`
  # does. Inherit from it when you pass a contract class:
  #
  # @example
  #   class SignUpContract < NextStation::Contract
  #     params do
  #       required(:email).filled(:string)
  #     end
  #   end
  #
  #   class SignUp < NextStation::Operation
  #     validate_with SignUpContract
  #   end
  #
  # A contract that inherits straight from Dry::Validation::Contract keeps its own messages; NextStation still
  # picks the locale for it.
  class Contract < Dry::Validation::Contract
    # @api private
    def self.inherited(subclass)
      super
      # Set on each direct subclass, when it is defined, so `config.i18n` is read after the app configured it.
      # Deeper subclasses inherit that setup, along with anything their parent changed.
      Localization.configure_validation_messages(subclass.config.messages) if equal?(NextStation::Contract)
    end
  end
end
