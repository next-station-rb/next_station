# frozen_string_literal: true

module RuboCop
  module Cop
    module NextStation
      # Flags output and logger calls in the steps of an operation: `puts`, `p`, `$stdout.puts`, `Rails.logger.info`,
      # `logger.warn` and the like. `publish_log` goes through the configured logger and monitor instead, tagged
      # with the operation, the step and the call id, and respects `logging_enabled` and `logging_level`.
      #
      # Only instance methods of operations are checked: subclasses of `BaseClasses`, and classes that declare steps.
      # The flagged calls are configured with `OutputMethods`, `OutputStreams` and `Loggers`.
      #
      # The autocorrection (unsafe) rewrites a logger call with one message, in a method that receives the state
      # as its first argument. It is unsafe because that argument may not be the state (a helper method), and
      # the lines move from the logger the call named to the one NextStation is configured with.
      #
      # @example
      #   # bad
      #   class CreateUser < ApplicationOperation
      #     def persist(state)
      #       Rails.logger.info("User #{state[:user].id} persisted")
      #       puts state.params.inspect
      #       state
      #     end
      #   end
      #
      #   # good
      #   class CreateUser < ApplicationOperation
      #     def persist(state)
      #       publish_log(state, :info, 'User persisted', user_id: state[:user].id)
      #       state
      #     end
      #   end
      class PublishLog < Base
        extend AutoCorrector
        include OperationClass

        MSG_OUTPUT = 'Use `publish_log(state, level, message)` instead of `%<call>s`: it reaches the configured ' \
                     'logger, tagged with the operation and the step.'
        MSG_LOGGER = 'Use `publish_log(state, :%<level>s, message)` instead of `%<call>s`: it is tagged with the ' \
                     'operation and the step, and follows the NextStation logging settings.'
        LEVELS = %i[debug info warn error fatal].freeze
        STREAM_METHODS = %i[puts print write printf putc <<].freeze

        def on_send(node)
          return unless in_operation_step?(node)

          if output_call?(node)
            add_offense(node, message: format(MSG_OUTPUT, call: call_name(node)))
          elsif logger_call?(node)
            check_logger_call(node)
          end
        end
        alias on_csend on_send

        private

        def output_call?(node)
          receiver = node.receiver
          return output_methods.include?(node.method_name) if receiver.nil?

          STREAM_METHODS.include?(node.method_name) && output_streams.include?(receiver_name(receiver))
        end

        def logger_call?(node)
          receiver = node.receiver
          receiver && LEVELS.include?(node.method_name) && loggers.include?(receiver_name(receiver))
        end

        def check_logger_call(node)
          message = format(MSG_LOGGER, level: node.method_name, call: call_name(node))
          add_offense(node, message: message) do |corrector|
            state = state_argument(node)
            next unless state && node.arguments.size == 1 && !node.block_literal? && !block_pass?(node)

            corrector.replace(node, "publish_log(#{state}, :#{node.method_name}, #{node.first_argument.source})")
          end
        end

        def block_pass?(node)
          node.arguments.any?(&:block_pass_type?)
        end

        # Inside an instance method (`def`, not `def self.`) whose nearest class is an operation.
        def in_operation_step?(node)
          method = node.each_ancestor(:def, :defs).first
          return false unless method&.def_type?

          scope = method.each_ancestor(:class, :module, :sclass).first
          scope&.class_type? && operation_class?(scope)
        end

        # The name of the method's first argument, when it takes one (the state, in a step).
        def state_argument(node)
          argument = node.each_ancestor(:def).first.arguments.first
          argument.name if argument&.arg_type?
        end

        def receiver_name(receiver)
          receiver.source.delete_prefix('::')
        end

        def call_name(node)
          node.receiver ? "#{receiver_name(node.receiver)}.#{node.method_name}" : node.method_name.to_s
        end

        def output_methods
          @output_methods ||= Array(cop_config['OutputMethods']).map(&:to_sym)
        end

        def output_streams
          @output_streams ||= Array(cop_config['OutputStreams']).map { |name| name.delete_prefix('::') }
        end

        def loggers
          @loggers ||= Array(cop_config['Loggers']).map { |name| name.delete_prefix('::') }
        end
      end
    end
  end
end
