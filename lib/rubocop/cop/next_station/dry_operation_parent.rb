# frozen_string_literal: true

module RuboCop
  module Cop
    module NextStation
      # Flags operations of a Hanami app that inherit from dry-operation: `Dry::Operation`, or the base class
      # `hanami new` writes in `app/operation.rb` (`Bookshelf::Operation`). Both gems have operations and steps, so the
      # wrong parent is easy to pick, by hand or with `hanami generate operation`.
      #
      # It is disabled by default, since the name alone does not tell what an `Operation` class is outside Hanami.
      # `hanami next_station install` enables it. Turn it off in an app that uses both gems. The base classes
      # themselves (named `Operation`) are not flagged. There is no autocorrection: the steps are written differently.
      # In `app/operations` and `slices/*/operations`, OperationBaseClass reports these instead, when enabled.
      #
      # @example
      #   # bad
      #   class CreateUser < Bookshelf::Operation
      #     def call(attributes)
      #       step persist(attributes)
      #     end
      #   end
      #
      #   # good
      #   class CreateUser < Bookshelf::NextStationOperation
      #     process do
      #       step :persist
      #     end
      #   end
      class DryOperationParent < Base
        MSG = '`%<parent>s` belongs to dry-operation: inherit from `%<expected>s` and list the steps in `process`.'

        def on_class(node)
          parent = node.parent_class
          return unless parent&.const_type? && parent.short_name == :Operation
          return if node.identifier.short_name == :Operation

          name = parent.const_name.delete_prefix('::')
          return if name == 'NextStation::Operation' || reported_by_operation_base_class?

          add_offense(parent, message: format(MSG, parent: name, expected: expected(name)))
        end

        private

        # In the operation directories OperationBaseClass says the same, and can correct it.
        def reported_by_operation_base_class?
          config.cop_enabled?('NextStation/OperationBaseClass') &&
            OperationBaseClass::DIRECTORIES.match?(processed_source.file_path)
        end

        def expected(name)
          return 'NextStationOperation' if name == 'Dry::Operation'

          name.sub(/Operation\z/, 'NextStationOperation')
        end
      end
    end
  end
end
