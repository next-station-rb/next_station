# frozen_string_literal: true

require_relative '../../../next_station'
require_relative '../../../next_station/generators'

module RuboCop
  module Cop
    module NextStation
      # Flags a `step` without its method, and a private method that looks like a step (it takes `state` and
      # returns it) that nothing in the class runs.
      #
      # RuboCop reads one file at a time, so it only checks the direct subclasses of `BaseClasses` that get no
      # methods from elsewhere: a class that uses `plugin`, includes a module (other than `Deps`) or builds methods
      # or step names dynamically is skipped. List in `AllowedSteps` the steps your base class defines.
      #
      # @example
      #   # bad
      #   class CreateUser < ApplicationOperation
      #     process do
      #       step :persist
      #     end
      #
      #     private
      #
      #     def notify(state)
      #       state
      #     end
      #   end
      #
      #   # good
      #   class CreateUser < ApplicationOperation
      #     process do
      #       step :persist
      #       step :notify
      #     end
      #
      #     private
      #
      #     def persist(state)
      #       state
      #     end
      #
      #     def notify(state)
      #       state
      #     end
      #   end
      class UndefinedStep < Base
        include OperationClass

        MSG_UNDEFINED = '`step :%<name>s` has no `def %<name>s` in this class.'
        MSG_UNUSED = '`%<name>s` looks like a step, but no `step :%<name>s` runs it.'
        ATTRIBUTES = %i[attr attr_reader attr_accessor].freeze
        DEFINERS = %i[define_method alias_method def_delegator def_delegators delegate].freeze
        DYNAMIC_SENDS = %i[send __send__ public_send method].freeze

        def on_class(node)
          return unless direct_operation?(node) && readable?(node)

          steps = step_calls(node)
          check_undefined(node, steps)
          check_unused(node) if steps.any?
        end

        private

        def direct_operation?(node)
          parent = node.parent_class
          parent&.const_type? && base_class?(parent.const_name.delete_prefix('::'))
        end

        # Whether every method of the class, and every step name, can be read in its body.
        def readable?(node)
          macro_calls(node).none? { |name, call| name == :plugin || mixin?(name, call) } &&
            instance_methods_of(node).none? { |method| method.method?(:method_missing) } &&
            step_calls(node).all? { |call| call.first_argument.type?(:sym, :str) } &&
            node.each_descendant(:send).none? { |call| dynamic?(call) }
        end

        def mixin?(name, call)
          return false unless %i[include extend prepend].include?(name)

          !(call.send_type? && call.arguments.all? { |argument| deps?(argument) })
        end

        def deps?(node)
          node.send_type? && node.method?(:[]) && node.receiver&.const_type? && node.receiver.short_name == :Deps
        end

        def dynamic?(call)
          return false unless call.method?(:define_method) || DYNAMIC_SENDS.include?(call.method_name)

          argument = call.first_argument
          !argument.nil? && !argument.type?(:sym, :str)
        end

        def check_undefined(class_node, steps)
          defined = defined_names(class_node)
          steps.each do |call|
            name = call.first_argument.value.to_s
            next if defined.include?(name) || allowed_steps.include?(name) || ::NextStation::Generators.reserved?(name)

            add_offense(call.first_argument, message: format(MSG_UNDEFINED, name: name))
          end
        end

        def defined_names(class_node)
          names = instance_methods_of(class_node).map { |method| method.method_name.to_s }
          class_node.each_descendant(:alias) { |node| names << node.new_identifier.value.to_s }
          class_node.each_descendant(:send) do |call|
            next unless call.receiver.nil? && (ATTRIBUTES + DEFINERS).include?(call.method_name)

            names.concat(call.arguments.select { |arg| arg.type?(:sym, :str) }.map { |arg| arg.value.to_s })
          end
          names
        end

        def check_unused(class_node)
          referenced = referenced_names(class_node)
          private_methods_of(class_node).each do |method|
            next unless step_like?(method) && !referenced.include?(method.method_name)

            add_offense(method.loc.name, message: format(MSG_UNUSED, name: method.method_name))
          end
        end

        # Symbols (`step`, `after_commit`, `on_failure:`, `send`...) and calls by name. The names given to
        # `private` do not count.
        def referenced_names(class_node)
          symbols = class_node.each_descendant(:sym).reject { |sym| visibility_argument?(sym) }.map(&:value)
          calls = class_node.each_descendant(:send).select { |call| call.receiver.nil? || call.receiver.self_type? }
          (symbols + calls.map(&:method_name)).to_set
        end

        def visibility_argument?(node)
          parent = node.parent
          parent&.send_type? && parent.receiver.nil? && %i[private public protected].include?(parent.method_name)
        end

        def private_methods_of(class_node)
          hidden = false
          by_name = []
          methods = body_statements(class_node).filter_map do |statement|
            if statement.def_type?
              statement if hidden
            elsif statement.send_type? && statement.receiver.nil?
              case statement.method_name
              when :private
                hidden = true if statement.arguments.empty?
                by_name.concat(statement.arguments.select(&:sym_type?).map(&:value))
                statement.first_argument if statement.first_argument&.def_type?
              when :public, :protected
                hidden = false if statement.arguments.empty?
                nil
              end
            end
          end
          (methods + instance_methods_of(class_node).select { |method| by_name.include?(method.method_name) }).uniq
        end

        def step_like?(method)
          arguments = method.arguments
          return false unless arguments.size == 1 && arguments.first.arg_type? && arguments.first.name == :state

          last = method.body&.begin_type? ? method.body.children.last : method.body
          !last.nil? && last.lvar_type? && last.children.first == :state
        end

        def allowed_steps
          @allowed_steps ||= Array(cop_config['AllowedSteps']).map(&:to_s)
        end
      end
    end
  end
end
