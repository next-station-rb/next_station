# frozen_string_literal: true

module RuboCop
  module Cop
    module NextStation
      # Flags the classes of `app/operations` and `slices/*/operations` that do not inherit from the base operation:
      # those under `Dry::Operation`, under another `Operation` class (`Bookshelf::Operation`,
      # `NextStation::Operation`, `BaseOperation`), and those with no parent that define `call` or steps. A subclass
      # of another operation, whose name does not end in `Operation`, is accepted.
      #
      # The autocorrection (unsafe: the steps of dry-operation are written differently) uses the base class found in
      # `slices/NAME/next_station_operation.rb`, else in `app/next_station_operation.rb` or
      # `app/operations/application_operation.rb`. With none, or with both of the last two, nothing is corrected.
      #
      # It is disabled by default. `hanami next_station install` enables it.
      #
      # @example
      #   # bad
      #   class CreateUser < Dry::Operation
      #   end
      #
      #   # good
      #   class CreateUser < Bookshelf::NextStationOperation
      #   end
      class OperationBaseClass < Base
        include OperationClass
        extend AutoCorrector

        MSG = '`%<name>s` must inherit from the base operation (%<allowed>s).'
        # Captures the root of the app and the slice, if any.
        DIRECTORIES = %r{\A(?<root>(?:.*/)?)(?:slices/(?<slice>[^/]+)|app)/operations/}

        def on_class(node)
          return if node.identifier.short_name == :Operation || allowed?(node.identifier.short_name.to_s)
          return unless wrong_parent?(node)

          parent = node.parent_class
          message = format(MSG, name: node.identifier.const_name, allowed: allowed_base_classes.join(' or '))
          add_offense(parent || node.identifier, message: message) do |corrector|
            base = parent && base_class_of_the_app
            corrector.replace(parent, base) if base
          end
        end

        private

        def wrong_parent?(node)
          parent = node.parent_class
          return looks_like_an_operation?(node) unless parent
          return false unless parent.const_type?

          name = parent.const_name.delete_prefix('::')
          name.end_with?('Operation') && !allowed?(name)
        end

        def looks_like_an_operation?(node)
          declares_steps?(node) || instance_methods_of(node).any? { |method| method.method?(:call) }
        end

        # A name without a namespace matches in any.
        def allowed?(name)
          allowed_base_classes.include?(name) || allowed_base_classes.include?(name.split('::').last)
        end

        def allowed_base_classes
          @allowed_base_classes ||= Array(cop_config['AllowedBaseClasses']).map { |name| name.delete_prefix('::') }
        end

        def base_class_of_the_app
          match = DIRECTORIES.match(processed_source.file_path)
          return unless match

          root = match[:root]
          slice_base = "#{root}slices/#{match[:slice]}/next_station_operation.rb" if match[:slice]
          return base_class_in(slice_base) if slice_base && File.file?(slice_base)

          found = %W[#{root}app/next_station_operation.rb #{root}app/operations/application_operation.rb]
                  .select { |path| File.file?(path) }
          base_class_in(found.first) if found.size == 1
        end

        # @return [String, nil] The full name of the base class a file defines.
        def base_class_in(path)
          ast = ProcessedSource.new(File.read(path), target_ruby_version, path).ast
          return unless ast

          definition = ast.each_node(:class).find { |node| allowed?(node.identifier.short_name.to_s) }
          return unless definition

          modules = definition.each_ancestor(:module, :class).map { |node| node.identifier.const_name }
          [*modules.reverse, definition.identifier.const_name].join('::')
        end
      end
    end
  end
end
