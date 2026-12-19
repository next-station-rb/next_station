# frozen_string_literal: true

module NextStation
  class Operation
    # Represents a node in the operation's execution graph (step or branch).
    #
    # The `DSL` methods of an operation's plugins are only available while that operation builds its nodes
    # (see {.with_dsl}): a plugin enabled in one operation adds nothing to the `process` blocks of the others.
    class Node
      # Fiber local key holding the plugin DSL modules of the operation whose nodes are being built.
      DSL_KEY = :next_station_node_dsl
      private_constant :DSL_KEY

      # Makes plugin DSL modules available to the nodes built inside the block, nested ones included.
      # @param modules [Array<Module>]
      # @return [Object] The block's value.
      def self.with_dsl(modules)
        previous = Thread.current[DSL_KEY]
        Thread.current[DSL_KEY] = modules
        yield
      ensure
        Thread.current[DSL_KEY] = previous
      end

      # @return [Symbol] The node type (:step, :branch, :transaction, :wrapper, :parent_steps or :root).
      attr_reader :type
      # @return [Symbol, nil] The name of the step.
      attr_reader :name
      # @return [Hash] Execution options.
      attr_reader :options
      # @return [Array<Node>] Child nodes (for branches or root).
      attr_reader :children

      # @param type [Symbol] :step, :branch, or :root.
      # @param name [Symbol, nil] The name of the step.
      # @param options [Hash] Execution options.
      # @yield The block for branch nodes.
      def initialize(type, name = nil, options = {}, &block)
        @type = type
        @name = name
        @options = options
        @children = []
        @dsl = Thread.current[DSL_KEY] || []
        instance_eval(&block) if block_given?
      end

      # Adds a child node.
      # @param node [Node]
      def add_child(node)
        @children << node
      end

      # Adds a step to the node.
      # @param name [Symbol] The method name to execute.
      # @param options [Hash] Execution options like :skip_if, :retry_if, :attempts, :delay.
      def step(name, options = {})
        @children << Node.new(:step, name, options)
      end

      # Adds a branch to the node.
      # @param condition [Proc] A proc that receives the state and returns a boolean.
      # @yield The block defining steps inside the branch.
      def branch(condition, &block)
        @children << Node.new(:branch, nil, { condition: condition }, &block)
      end

      # Runs the steps inside the block in one database transaction (see NextStation::Transactions).
      # A Failure or an exception inside rolls everything back; the steps after the block run once it committed.
      # @yield The block defining steps inside the transaction.
      def transaction(&block)
        raise ArgumentError, 'transaction needs a block with steps' unless block

        @children << Node.new(:transaction, nil, {}, &block)
      end

      # Runs the parent operation's steps at this point of a subclass's `process` block.
      # @raise [ArgumentError] Outside the top level of `process`.
      def parent_steps
        raise ArgumentError, 'parent_steps can only be used at the top level of process' unless @type == :root

        @children << Node.new(:parent_steps)
      end

      # A core method (`step`, `branch`, `transaction`) wins over a plugin method with the same name.
      def method_missing(name, *args, **kwargs, &block)
        mod = dsl_module_for(name)
        unless mod
          raise NoMethodError.new("undefined method `#{name}' in a process block. If it comes from a plugin, " \
                                  'enable it with `plugin` in this operation (or a parent), before `process`.', name)
        end

        mod.instance_method(name).bind_call(self, *args, **kwargs, &block)
      end

      def respond_to_missing?(name, include_private = false)
        !dsl_module_for(name).nil? || super
      end

      private

      def dsl_module_for(name)
        @dsl.find { |mod| mod.method_defined?(name) || mod.private_method_defined?(name) }
      end
    end
  end
end
