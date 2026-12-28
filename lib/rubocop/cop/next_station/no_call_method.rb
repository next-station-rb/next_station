# frozen_string_literal: true

module RuboCop
  module Cop
    module NextStation
      # Flags operations that define `call`: it replaces the one of NextStation, so there are no steps, no result
      # and no events. A `call` that wraps the original with `super` is accepted.
      #
      # @example
      #   # bad
      #   class CreateUser < ApplicationOperation
      #     def call(params, context = {})
      #       save(params)
      #     end
      #   end
      #
      #   # good
      #   class CreateUser < ApplicationOperation
      #     process do
      #       step :save
      #     end
      #   end
      class NoCallMethod < Base
        include OperationClass

        MSG = 'Do not define `call` in an operation: declare the steps in `process do ... end`.'

        def on_class(node)
          return unless operation_class?(node)

          instance_methods_of(node).each do |method|
            add_offense(method.loc.name) if method.method?(:call) && !calls_super?(method)
          end
        end
      end
    end
  end
end
