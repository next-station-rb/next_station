# frozen_string_literal: true

require 'digest'

module RuboCop
  module Cop
    module NextStation
      # Flags dependencies used by name inside the methods of an operation: objects built with `.new`, services and
      # nested operations run with `.call`, and components read from a container (`Hanami.app["repos.user_repo"]`).
      # Declared with `depends`, or with `Deps` in Hanami, they are visible at the top of the class and a spec can
      # replace them with `deps:`.
      #
      # RuboCop sees names, not what a class is, so these are taken for values and accepted: Ruby's own classes,
      # errors, constants defined in the operation, anything under `Results`, `Structs` or `Types`, and the models in
      # `ModelDirectories`. Add your value objects to `AllowedClasses`.
      #
      # Other class methods are accepted too (`User.find` is how Rails reads a record). List in `ForbiddenReceivers`
      # the constants no method of which should be called in an operation, such as `Stripe`. A name in either list
      # also covers what it contains (`Stripe::Charge`) and the same name in a namespace (`Billing::Money`).
      #
      # `initialize` is not checked, since the defaults of a constructor are a way to inject. There is no
      # autocorrection: the name of the dependency is yours to choose.
      #
      # @example
      #   # bad
      #   class CreateUser < ApplicationOperation
      #     def welcome(state)
      #       Mailer.new.welcome(state[:user])
      #       state
      #     end
      #   end
      #
      #   # good
      #   class CreateUser < ApplicationOperation
      #     depends mailer: -> { Mailer.new }
      #
      #     def welcome(state)
      #       dependency(:mailer).welcome(state[:user])
      #       state
      #     end
      #   end
      class HardcodedDependency < Base
        include OperationClass

        MSG = 'Declare `%<name>s` with `depends`, or with `Deps` if it is a Hanami component, instead of using it by ' \
              'name in the operation, so that a spec can replace it.'
        MSG_CONTAINER = 'Take the component with `include Deps[%<key>s]` instead of reading it from `%<container>s`, ' \
                        'so that a spec can replace it.'
        BUILDERS = %i[new call].freeze
        CONTAINERS = %i[App Slice Container].freeze
        RUBY_CLASSES = %w[
          Array BasicObject BigDecimal Class ConditionVariable CSV Data Date DateTime Delegator Enumerator Hash Module
          Monitor Mutex Object OpenStruct Pathname Proc Queue Random Range Regexp Set SimpleDelegator SizedQueue String
          StringIO Struct Tempfile Thread Time URI
        ].freeze
        VALUE_NAMESPACES = %w[NextStation Results Structs Types].freeze

        class << self
          # The names of the files in the model directories, without the underscores: `api/user_token.rb` is
          # `api/usertoken`, which matches `API::UserToken` whatever the inflections of the app. They are read once
          # for each run.
          # @return [Array<String>]
          def model_names(directories)
            @model_names ||= {}
            @model_names[directories] ||= directories.flat_map do |directory|
              Dir.glob('**/*.rb', base: directory).map { |path| path.delete_suffix('.rb').delete('_').downcase }
            end.sort
          end
        end

        def on_send(node)
          receiver = node.receiver
          return unless receiver && in_operation_method?(node)

          if container_lookup?(node)
            message = format(MSG_CONTAINER, key: node.first_argument.source, container: receiver.source)
            add_offense(node, message: message)
          elsif receiver.const_type? && dependency?(node, receiver.const_name.delete_prefix('::'))
            add_offense(node, message: format(MSG, name: receiver.source))
          end
        end

        # Keeps RuboCop's cache from answering with the models of a previous run.
        def external_dependency_checksum
          Digest::SHA1.hexdigest(model_names.join("\n"))
        end

        private

        # @!method hanami_app?(node)
        def_node_matcher :hanami_app?, '(send (const {nil? cbase} :Hanami) :app)'

        def container_lookup?(node)
          return false unless node.method?(:[]) && node.first_argument&.type?(:str, :dstr)

          receiver = node.receiver
          hanami_app?(receiver) || (receiver.const_type? && CONTAINERS.include?(receiver.short_name))
        end

        def dependency?(node, name)
          return false if raised?(node)
          return true if listed?(forbidden_receivers, name)

          BUILDERS.include?(node.method_name) && !value?(name) && !defined_in_operation?(node, name)
        end

        def value?(name)
          RUBY_CLASSES.include?(name.split('::').first) || name.end_with?('Error', 'Exception') ||
            listed?(VALUE_NAMESPACES, name) || listed?(allowed_classes, name) || model?(name)
        end

        def raised?(node)
          parent = node.parent
          parent&.send_type? && parent.receiver.nil? && %i[raise fail].include?(parent.method_name)
        end

        def defined_in_operation?(node, name)
          operation = node.each_ancestor(:class).first
          operation.each_descendant(:casgn, :class, :module).any? do |definition|
            defined = definition.casgn_type? ? definition.name.to_s : definition.identifier.const_name
            defined == name
          end
        end

        # `Invoice` in the module Billing may be `Billing::Invoice`, so the end of the path is enough.
        def model?(name)
          path = name.gsub('::', '/').downcase
          model_names.any? { |model| model == path || model.end_with?("/#{path}") }
        end

        # In an instance method whose nearest class is an operation.
        def in_operation_method?(node)
          method = node.each_ancestor(:def, :defs).first
          return false unless method&.def_type? && !method.method?(:initialize)

          scope = method.each_ancestor(:class, :module, :sclass).first
          scope&.class_type? && operation_class?(scope)
        end

        def listed?(names, name)
          names.any? { |listed| "::#{name}::".include?("::#{listed}::") }
        end

        def model_names
          root = config.base_dir_for_path_parameters
          self.class.model_names(Array(cop_config['ModelDirectories']).map { |path| File.expand_path(path, root) })
        end

        def allowed_classes
          @allowed_classes ||= constant_names('AllowedClasses')
        end

        def forbidden_receivers
          @forbidden_receivers ||= constant_names('ForbiddenReceivers')
        end

        def constant_names(option)
          Array(cop_config[option]).map { |name| name.delete_prefix('::') }
        end
      end
    end
  end
end
