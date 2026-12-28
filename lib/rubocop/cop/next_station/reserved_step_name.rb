# frozen_string_literal: true

require_relative '../../../next_station'
require_relative '../../../next_station/generators'

module RuboCop
  module Cop
    module NextStation
      # Flags steps named like a method of `NextStation::Operation` (`call`, `error!`, `publish_log`, `format`...):
      # the method of the step would replace it. The names are read from the gem, the same ones the generators
      # refuse.
      #
      # `step :validation` alone is the built-in step that runs the contract. It is flagged only when the class
      # defines `validation` without calling `super`, which replaces the built-in one.
      #
      # @example
      #   # bad
      #   process do
      #     step :call
      #   end
      #
      #   # bad
      #   process do
      #     step :validation
      #   end
      #
      #   def validation(state)
      #     state
      #   end
      #
      #   # good
      #   process do
      #     step :validation
      #     step :check_stock
      #   end
      class ReservedStepName < Base
        include OperationClass

        MSG = '`%<name>s` is a method of NextStation::Operation: pick another step name.'
        MSG_VALIDATION = '`validation` is the built-in step that runs the contract, and `def validation` replaces ' \
                         'it: pick another step name.'

        def on_class(node)
          return unless operation_class?(node)

          step_calls(node).each do |call|
            argument = call.first_argument
            next unless argument.type?(:sym, :str)

            name = argument.value.to_s
            message = offense_message(name, node)
            add_offense(argument, message: message) if message
          end
        end

        private

        def offense_message(name, class_node)
          if name == 'validation'
            MSG_VALIDATION if replaces_validation?(class_node)
          elsif ::NextStation::Generators.reserved?(name)
            format(MSG, name: name)
          end
        end

        def replaces_validation?(class_node)
          instance_methods_of(class_node).any? { |method| method.method?(:validation) && !calls_super?(method) }
        end
      end
    end
  end
end
