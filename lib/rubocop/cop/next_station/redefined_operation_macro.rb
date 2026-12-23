# frozen_string_literal: true

module RuboCop
  module Cop
    module NextStation
      # Flags operation macros whose second call replaces the first one without a warning, such as a second
      # `process` block that throws away the steps of the first. It also flags `step` and `branch` called at
      # class level next to a `process` block: a `process` declared after them raises `ArgumentError` when the
      # class loads, and steps declared after it are easy to miss outside the block.
      #
      # The macros checked are configured with `Macros`. Subclasses of `BaseClasses`, and classes that declare steps,
      # are checked.
      #
      # @example
      #   # bad
      #   class Users::SignUp < ApplicationOperation
      #     process do
      #       step :create_user
      #     end
      #
      #     process do
      #       step :send_welcome_email
      #     end
      #   end
      #
      #   # bad
      #   class Users::SignUp < ApplicationOperation
      #     step :normalize_email
      #
      #     process do
      #       step :create_user
      #     end
      #   end
      #
      #   # good
      #   class Users::SignUp < ApplicationOperation
      #     process do
      #       step :normalize_email
      #       step :create_user
      #       step :send_welcome_email
      #     end
      #   end
      class RedefinedOperationMacro < Base
        include OperationClass

        MSG = '`%<name>s` is already declared on line %<line>d; this call replaces it.'
        MSG_LOOSE_STEP = 'Declare `%<name>s` inside the `process` block; ' \
                         'a class level `%<name>s` next to `process` is easy to lose.'
        LOOSE_STEP_MACROS = %i[step branch].freeze

        def on_class(node)
          return unless operation_class?(node)

          calls = macro_calls(node)
          check_redefinitions(calls)
          check_loose_steps(calls)
        end

        private

        def check_redefinitions(calls)
          first_seen = {}
          calls.each do |name, node|
            next unless macros.include?(name)

            if (first = first_seen[name])
              add_offense(selector(node), message: format(MSG, name: name, line: first.first_line))
            else
              first_seen[name] = node
            end
          end
        end

        def check_loose_steps(calls)
          return unless calls.any? { |name, _node| name == :process }

          calls.each do |name, node|
            next unless LOOSE_STEP_MACROS.include?(name)

            add_offense(selector(node), message: format(MSG_LOOSE_STEP, name: name))
          end
        end

        def macros
          @macros ||= Array(cop_config['Macros']).map(&:to_sym)
        end
      end
    end
  end
end
