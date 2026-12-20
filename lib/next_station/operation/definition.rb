# frozen_string_literal: true

module NextStation
  class Operation
    # What a call reads from its operation class, derived once from the DSL (`process`, `depends`, `plugin`,
    # `errors`...) instead of walking the class and its parents on every call.
    #
    # Every DSL macro calls {.changed!} when it is done, which moves a global generation forward; a class builds
    # its definition again the next time it is called. So a step, plugin or dependency that a parent gains later is
    # still seen by its subclasses, as the public readers (`steps`, `dependencies`...) promise. Classes are defined
    # at boot, so in a running app every call finds its definition ready.
    #
    # The values are frozen: a definition is shared by every thread that calls the operation. Two threads may
    # build it at once; both get the same values, and the last one is kept.
    # @api private
    Definition = Data.define(
      :generation, :steps, :plugins, :dependencies, :error_definitions, :exception_mappings,
      :after_commit_callbacks, :validation_enforced, :validation_step_missing, :result_key, :result_class,
      :schema_enforced, :scopes
    ) do
      @generation = 0
      @lock = Mutex.new

      class << self
        # @return [Integer] Moves forward every time an operation class changes.
        attr_reader :generation

        # Marks every definition as stale. Call it after the change, never before: a definition built meanwhile
        # keeps the old generation and is built again.
        # @return [void]
        def changed!
          @lock.synchronize { @generation += 1 }
        end

        # @param operation_class [Class]
        # @param generation [Integer] Read before any value, see {.changed!}.
        # @return [Definition]
        def build(operation_class, generation) # rubocop:disable Metrics/AbcSize,Metrics/MethodLength
          steps = operation_class.steps
          enforced = operation_class.validation_enforced?
          new(
            generation: generation,
            steps: steps.freeze,
            plugins: operation_class.loaded_plugins.dup.freeze,
            dependencies: operation_class.dependencies.freeze,
            error_definitions: operation_class.error_definitions.freeze,
            exception_mappings: operation_class.exception_mappings.freeze,
            after_commit_callbacks: operation_class.after_commit_callbacks.freeze,
            validation_enforced: enforced,
            validation_step_missing: enforced && !operation_class.has_step?(:validation, steps),
            result_key: operation_class.result_key || :result,
            result_class: operation_class.result_class,
            schema_enforced: operation_class.schema_enforced?,
            scopes: permanent_scopes(operation_class)
          )
        end

        private

        # The I18n key segments, kept only when every class in the chain has a name: an anonymous class gets one
        # when it is assigned to a constant, without any DSL call that would build the definition again.
        def permanent_scopes(operation_class)
          klass = operation_class
          while klass.is_a?(Class) && klass <= NextStation::Operation
            return nil if klass.name.nil?

            klass = klass.superclass
          end
          Localization.scopes_for(operation_class).freeze
        end
      end
    end
  end
end
