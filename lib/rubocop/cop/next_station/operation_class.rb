# frozen_string_literal: true

module RuboCop
  module Cop
    module NextStation
      # Finds the operation classes a cop checks, and the DSL calls at the top of their body.
      #
      # RuboCop reads one file at a time, so it cannot follow a class to `NextStation::Operation`. A class is an
      # operation when its parent is one of `BaseClasses`, or when it has a parent and declares steps itself, as a
      # subclass of another operation does. A subclass that only overrides methods goes unnoticed.
      module OperationClass
        private

        # @param node [RuboCop::AST::ClassNode]
        def operation_class?(node)
          superclass = node.parent_class
          return false unless superclass&.const_type?

          base_class?(superclass.const_name.delete_prefix('::')) || declares_steps?(node)
        end

        # A base class without a namespace matches in any: `NextStationOperation` is also
        # `Bookshelf::NextStationOperation` and `Admin::NextStationOperation`.
        def base_class?(name)
          base_classes.include?(name) || base_classes.include?(name.split('::').last)
        end

        def declares_steps?(class_node)
          macro_calls(class_node).any? do |name, node|
            name == :process ? process_block?(node) : class_level_step?(name, node, class_node)
          end
        end

        def process_block?(node)
          node.any_block_type? && node.each_descendant(:send).any? do |call|
            step_call?(call.method_name, call) || (call.method_name == :parent_steps && call.receiver.nil?)
          end
        end

        # Trailblazer declares its steps like this too, under a parent named Operation.
        def class_level_step?(name, node, class_node)
          return false if class_node.parent_class.short_name == :Operation

          name == :branch ? process_block?(node) : step_call?(name, node)
        end

        def step_call?(name, node)
          name == :step && node.send_type? && node.receiver.nil? && node.first_argument&.sym_type?
        end

        # The `def` instance methods of the class itself, not of the classes or modules inside it.
        def instance_methods_of(class_node)
          class_node.each_descendant(:def).select { |method| directly_in?(method, class_node) }
        end

        # Every `step` of the class, wherever it is declared: class level, `process`, `branch` or `transaction`.
        def step_calls(class_node)
          class_node.each_descendant(:send).select do |call|
            call.method?(:step) && call.receiver.nil? && call.first_argument && directly_in?(call, class_node)
          end
        end

        def directly_in?(node, class_node)
          node.each_ancestor(:def, :defs, :class, :module, :sclass).first.equal?(class_node)
        end

        def calls_super?(method_node)
          method_node.each_descendant(:super, :zsuper).any?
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
