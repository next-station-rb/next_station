# frozen_string_literal: true

module RuboCop
  module Cop
    module NextStation
      # Finds the operation classes a cop checks, and the DSL calls at the top of their body.
      module OperationClass
        private

        # @param node [RuboCop::AST::ClassNode]
        def operation_class?(node)
          superclass = node.parent_class
          return false unless superclass&.const_type?

          base_classes.include?(superclass.const_name.delete_prefix('::'))
        end

        def base_classes
          @base_classes ||= Array(cop_config['BaseClasses']).map { |name| name.delete_prefix('::') }
        end

        # The calls without a receiver made directly in the class body, with or without a block.
        # @return [Array<Array(Symbol, RuboCop::AST::Node)>] the macro name and the node to move or report.
        def macro_calls(class_node)
          body_statements(class_node).filter_map do |statement|
            send_node = statement.any_block_type? ? statement.send_node : statement
            next unless send_node.send_type? && send_node.receiver.nil?

            [send_node.method_name, statement]
          end
        end

        # The name of the macro, where an offense is reported.
        def selector(node)
          (node.send_type? ? node : node.send_node).loc.selector
        end

        def body_statements(class_node)
          body = class_node.body
          return [] unless body

          body.begin_type? ? body.children : [body]
        end
      end
    end
  end
end
