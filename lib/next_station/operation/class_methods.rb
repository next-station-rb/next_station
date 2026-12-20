# frozen_string_literal: true

module NextStation
  class Operation

    # The `ClassMethods` module provides a set of class-level methods for
    # defining the structure, validation, dependencies, and processing logic
    # of an operation. It introduces a DSL for custom error handling, step
    # management, schema enforcement, and parameter validation.
    #
    # === Error Handling
    # - Allows defining custom error types for the operation using a DSL.
    #
    # === Result Management
    # - Supports setting and retrieving the key where the operation result
    #   is stored.
    # - Enables schema enforcement for result values using a Dry::Struct schema.
    #
    # === Steps and Branches
    # - Facilitates defining execution steps and branches within an operation.
    # - Allows querying the presence of specific steps within the operation.
    #
    # === Validation
    # - Provides integration with Dry::Validation for validating operation parameters.
    # - Enables enforcing or skipping validation on demand.
    #
    # === Dependencies
    # - Supports defining and managing dependencies for the operation.
    #
    # === Methods
    # - {#errors}: Defines custom error types using an error DSL.
    # - {#error_definitions}: Returns all defined error mappings.
    # - {#result_at}: Defines the key in the state for the operation result.
    # - {#result_key}: Retrieves the key where the operation result is stored.
    # - {#result_schema}: Defines a schema for the result using Dry::Struct.
    # - {#result_class}: Retrieves the Dry::Struct class for the result schema.
    # - {#enforce_result_schema}: Enables schema enforcement for the result.
    # - {#disable_result_schema}: Disables schema enforcement for the result.
    # - {#schema_enforced?}: Checks if schema enforcement is enabled.
    # - {#process}: Defines the root execution block for the operation.
    # - {#step}: Adds a single execution step to the operation.
    # - {#branch}: Adds a conditional branch to the operation's execution path.
    # - {#steps}: Returns the defined execution steps for the operation.
    # - {#validate_with}: Defines validation rules using Dry::Validation.
    # - {#validation_contract_class}: Retrieves the validation contract class.
    # - {#validation_contract_instance}: Returns an instance of the
    #   validation contract.
    # - {#force_validation!}: Forces validation to be applied, even if not part
    #   of the operation steps.
    # - {#skip_validation!}: Skips validation for the operation.
    # - {#validation_enforced?}: Checks if validation is enforced.
    # - {#has_step?}: Checks the presence of a specific step in the operation.
    # - {#depends}: Defines dependencies required by the operation.
    # - {#dependencies}: Retrieves the defined dependencies.
    # Lets `deps:` override every dependency of an operation, wherever it is declared. Names declared with
    # `depends` stay in `deps:`; any other name is passed to the constructor as a keyword, where an injection
    # mechanism that takes keywords picks it up: Hanami's `Deps`, dry-auto_inject, or an `initialize` of your own.
    #
    # It is prepended on every operation class, so it runs before the `new` that dry-auto_inject's kwargs strategy
    # adds: a component overridden in `deps:` is then never resolved from the container.
    #
    # @example
    #   class Welcome < NextStation::Operation
    #     include Deps["services.notifier"]
    #     depends clock: -> { Time }
    #   end
    #
    #   Welcome.new(deps: { notifier: FakeNotifier.new, clock: FakeClock })
    # @api private
    module DependencyRouting
      # @raise [ArgumentError] When a name is given both in `deps:` and as a keyword, or when no one takes it.
      def new(*args, deps: {}, **keywords, &block)
        return super(*args, **keywords, deps: deps, &block) if deps.empty?

        declared = definition.dependencies
        own, others = deps.partition { |name, _| declared.key?(name) }.map(&:to_h)
        twice = others.keys & keywords.keys
        unless twice.empty?
          raise ArgumentError, "#{name || 'The operation'} got #{twice.map(&:inspect).join(', ')} both in deps: " \
                               'and as a keyword; give it once'
        end

        super(*args, **keywords, **others, deps: own, &block)
      end
    end

    # Moves {Definition.generation} forward after every DSL macro, so each class builds its definition again.
    # @api private
    module DefinitionTracking
      # The macros that change what a call reads from its class.
      MACROS = %i[errors rescue_from after_commit result_at result_schema enforce_result_schema
                  disable_result_schema process step branch validate_with force_validation! skip_validation!
                  depends plugin].freeze

      MACROS.each do |macro|
        define_method(macro) do |*args, **keywords, &block|
          super(*args, **keywords, &block)
        ensure
          Definition.changed!
        end
      end
    end

    module ClassMethods
      include Localization::Configurable

      # Runs this operation's `transaction` blocks and `after_commit` callbacks instead of
      # `NextStation.config.transaction_adapter` (an operation on a second database, for instance). Subclasses
      # inherit it. The Hanami integration sets the `db.gateway` of the operation's slice.
      # @param adapter [#transaction, #after_commit, nil] See NextStation::Transactions.
      attr_writer :transaction_adapter

      # @return [#transaction, #after_commit, nil] This class's adapter, its parent's, else the configured one.
      def transaction_adapter
        return @transaction_adapter if defined?(@transaction_adapter)

        return superclass.transaction_adapter if superclass.respond_to?(:transaction_adapter)

        NextStation.config[:transaction_adapter]
      end

      # Defines error types for the operation.
      # @param external_source [Class, Hash, nil] An external error collection class or a hash of definitions.
      # @yield The block defining errors via ErrorsDSL.
      def errors(external_source = nil, &block)
        @error_definitions ||= {}

        # 1. Handle external source (e.g., SharedErrors < NextStation::Errors)
        if external_source.respond_to?(:definitions)
          @error_definitions.merge!(external_source.definitions)
        elsif external_source.is_a?(Hash)
          external_source.each do |type, config|
            definition = ErrorDefinition.new(type)
            definition.message(config[:message]) if config[:message]
            definition.help_url(config[:help_url]) if config[:help_url]
            definition.validate!(deferred: deferred_message_check?)
            @error_definitions[type] = definition
          end
        end

        # 2. Handle inline block
        if block_given?
          dsl = ErrorsDSL.new(deferred: deferred_message_check?)
          dsl.instance_eval(&block)
          @error_definitions.merge!(dsl.definitions)
        end
      end

      # @return [Hash] The registered error definitions.
      def error_definitions
        parent_defs = if superclass.respond_to?(:error_definitions)
                        superclass.error_definitions
                      else
                        {}
                      end
        parent_defs.merge(@error_definitions || {})
      end

      # Turns an exception your operation can expect into one of its declared errors (a `Failure`).
      # Anything not declared here is a bug: it is not converted, it propagates (see {Operation#call}).
      # The error template is filled with the operation's params, never with the exception, whose message may hold
      # internals; the exception goes to the logs through `operation.stop`.
      #
      # When several declarations match, a subclass wins over its parent, and the last one declared wins
      # within the same class.
      # @param exception_classes [Array<Class>] One or more exception classes (subclasses match too).
      # @param as [Symbol] A declared error type, see {#errors}.
      # @raise [ArgumentError] If no class is given, or one is not an Exception class.
      # @example
      #   errors do
      #     error_type(:upstream_timeout) { message en: 'The provider did not answer in time' }
      #   end
      #   rescue_from Net::ReadTimeout, Net::OpenTimeout, as: :upstream_timeout
      def rescue_from(*exception_classes, as:)
        invalid = exception_classes.reject { |klass| klass.is_a?(Class) && klass <= Exception }
        raise ArgumentError, 'rescue_from needs at least one exception class' if exception_classes.empty?
        raise ArgumentError, "rescue_from expects Exception classes, got: #{invalid.inspect}" unless invalid.empty?

        exception_classes.each { |klass| own_exception_mappings << [klass, as] }
      end

      # @return [Array<Array(Class, Symbol)>] Declared mappings, highest priority first (own, then inherited).
      def exception_mappings
        inherited = superclass.respond_to?(:exception_mappings) ? superclass.exception_mappings : []
        own_exception_mappings.reverse + inherited
      end

      # @param exception [Exception]
      # @return [Symbol, nil] The error type declared for it, or nil when it is a bug that must propagate.
      def error_type_for_exception(exception)
        return nil if exception.is_a?(NextStation::Error) # the gem's own misuse errors are never converted

        definition.exception_mappings.find { |klass, _type| exception.is_a?(klass) }&.last
      end

      # Declares methods to call once the operation succeeded and its writes are committed: when the outermost
      # transaction commits (also when this operation runs nested inside another one, or inside a transaction its
      # caller opened), at once when there is none, and never after a Failure or a rollback.
      #
      # They are not steps: the result is already returned when they run, so they cannot turn it into a Failure.
      # Use them for effects that cannot be undone (enqueue a job, send an email); keep them small, since an
      # exception they raise reaches whoever committed. Each one receives the final state.
      # @param method_names [Array<Symbol>] Instance methods, called in order (inherited ones first).
      # @example
      #   after_commit :enqueue_welcome_email
      #
      #   def enqueue_welcome_email(state)
      #     WelcomeEmailJob.perform_later(state[:user].id)
      #   end
      def after_commit(*method_names)
        raise ArgumentError, 'after_commit needs at least one method name' if method_names.empty?

        invalid = method_names.reject { |name| name.is_a?(Symbol) }
        raise ArgumentError, "after_commit expects method names (Symbols), got: #{invalid.inspect}" unless invalid.empty?

        own_after_commit_callbacks.concat(method_names)
      end

      # @return [Array<Symbol>] Inherited callbacks first, then this class's own. A name declared twice (for
      #   instance again in a subclass) runs once, in its first position.
      def after_commit_callbacks
        inherited = superclass.respond_to?(:after_commit_callbacks) ? superclass.after_commit_callbacks : []
        (inherited + own_after_commit_callbacks).uniq
      end

      # Defines the key in the state where the final result is stored.
      # @param key [Symbol]
      def result_at(key)
        @result_key = key
      end

      # @return [Symbol, nil] The key where the result is stored.
      def result_key
        @result_key || (superclass.result_key if superclass.respond_to?(:result_key))
      end

      # Defines a Dry::Struct schema for the result value.
      # @param struct_class [Class, nil] A Dry::Struct class or nil if a block is provided.
      # @yield The block defining the schema.
      def result_schema(struct_class = nil, &block)
        require 'dry-struct'

        if @result_class
          raise NextStation::DoubleResultSchemaError, 'result_schema has already been defined'
        end

        if struct_class && block_given?
          raise NextStation::DoubleResultSchemaError, 'result_schema accepts either a Dry::Struct class OR a block, but not both.'
        end

        if struct_class
          if struct_class.is_a?(Class) && struct_class < Dry::Struct
            @result_class = struct_class
          else
            raise ArgumentError, 'result_schema requires a subclass of Dry::Struct'
          end
        elsif block_given?
          @result_class = Class.new(Dry::Struct, &block)
          const_set(:ResultSchema, @result_class) unless const_defined?(:ResultSchema, false)
        else
          raise ArgumentError, 'result_schema requires either a Dry::Struct class or a block'
        end

        @schema_enforced = true
      end

      # @return [Class, nil] The Dry::Struct class for the result.
      def result_class
        @result_class || (superclass.result_class if superclass.respond_to?(:result_class))
      end

      # Enables result schema enforcement.
      def enforce_result_schema
        @schema_enforced = true
      end

      # Disables result schema enforcement.
      def disable_result_schema
        @schema_enforced = false
      end

      # @return [Boolean] Whether schema enforcement is enabled.
      def schema_enforced?
        return @schema_enforced unless @schema_enforced.nil?
        return superclass.schema_enforced? if superclass.respond_to?(:schema_enforced?)

        false
      end

      # Defines the steps of the operation. In a subclass it replaces the parent's steps, unless the block calls
      # `parent_steps` to run them at that point.
      # @yield The block defining steps and branches.
      # @raise [ArgumentError] When `step` or `branch` were already called at class level: the block would
      #   discard them.
      # @example A subclass that wraps the parent's steps
      #   class CreateAdmin < CreateUser
      #     process do
      #       step :check_quota
      #       parent_steps
      #       step :grant_admin_role
      #     end
      #   end
      def process(&block)
        if @class_level_steps
          raise ArgumentError, "#{name || 'This operation'} called `step` or `branch` before `process`, " \
                               'which would discard them. Declare every step inside the `process` block.'
        end

        @root = build_nodes { Node.new(:root, &block) }
      end

      # Adds a step after the existing ones: in a subclass, after the parent's steps.
      # @param method_name [Symbol]
      # @param options [Hash]
      # @example
      #   class CreateAdmin < CreateUser
      #     step :grant_admin_role # runs after every step of CreateUser
      #   end
      def step(method_name, options = {})
        class_level_root.step(method_name, options)
      end

      # Adds a branch after the existing steps: in a subclass, after the parent's steps.
      # @param condition [Proc]
      # @yield
      def branch(condition, &block)
        root = class_level_root
        build_nodes { root.branch(condition, &block) }
      end

      # The parent's steps are read on every call, so steps the parent gains later are seen too.
      # @return [Array<Node>] The steps defined for the operation.
      def steps
        inherited = -> { superclass.respond_to?(:steps) ? superclass.steps : [] }
        return inherited.call unless @root

        @root.children.flat_map { |node| node.type == :parent_steps ? inherited.call : [node] }
      end

      # Defines a Dry::Validation::Contract to validate the params.
      #
      # A block builds a {NextStation::Contract}, which uses NextStation's translated messages. A class you pass
      # keeps its own messages, unless it inherits from {NextStation::Contract}.
      # @param contract_or_block [Class, nil] A Contract class or nil if a block is provided.
      # @yield The block defining the validation rules.
      def validate_with(contract_or_block = nil, &block)
        require 'dry-validation'
        @validation_contract_class = if block_given?
                                       build_contract(&block)
                                     elsif contract_or_block.is_a?(Class) && contract_or_block < Dry::Validation::Contract
                                       contract_or_block
                                     else
                                       raise ValidationError,
                                             'validate_with requires a block or a Dry::Validation::Contract class'
                                     end

        @validation_enforced = true
      end

      # @return [Class, nil] The validation contract class.
      def validation_contract_class
        @validation_contract_class || (if superclass.respond_to?(:validation_contract_class)
                                         superclass.validation_contract_class
                                       end)
      end

      # @return [Dry::Validation::Contract, nil] An instance of the validation contract. It is built again when
      #   the contract class changes (a later `validate_with`, here or in a parent).
      def validation_contract_instance
        contract_class = validation_contract_class
        instance = @validation_contract_instance
        return instance if instance.instance_of?(contract_class)

        @validation_contract_instance = contract_class&.new
      end

      # Forces validation even if not explicitly defined in steps.
      def force_validation!
        @validation_enforced = true
      end

      # Skips validation even if defined.
      def skip_validation!
        @validation_enforced = false
      end

      # @return [Boolean] Whether validation is enforced.
      def validation_enforced?
        return @validation_enforced unless @validation_enforced.nil?

        superclass.respond_to?(:validation_enforced?) ? superclass.validation_enforced? : false
      end

      # Checks if a step exists in the operation.
      # @param name [Symbol]
      # @param nodes [Array<Node>]
      # @return [Boolean]
      def has_step?(name, nodes = steps)
        nodes.any? do |node|
          node.name == name || (node.type != :step && has_step?(name, node.children))
        end
      end

      # Defines dependencies for the operation.
      # @param deps [Hash] A mapping of dependency names to values or Procs.
      # @example depends mailer: -> { Mailer.new }
      # @example depends repository: UserRepository.new
      # @example Usage inside a step:
      #   def send_email
      #     # Access dependencies using the dependency() method
      #     dependency(:mailer).send_welcome(state.params[:email])
      #     # rest of the step
      #   end
      #
      # @example You can override the dependencies when instantiating the operation by passing the deps: argument:
      #   mock_mailer = double("Mailer")
      #   operation = CreateUser.new(deps: { mailer: mock_mailer })
      #   operation.call(email: "test@example.com")
      #
      # `deps:` also overrides dependencies the operation gets through its constructor, such as Hanami's `Deps` (see
      # {DependencyRouting}).
      def depends(deps)
        own_dependencies.merge!(deps)
      end

      # @api private
      def inherited(subclass)
        super
        # Prepended on each class, so it runs before a `new` that an `include` adds later (see DependencyRouting).
        subclass.singleton_class.prepend(DependencyRouting)
      end

      # @return [Hash] The defined dependencies: the parent's (read on every call, so later additions are seen),
      #   overridden by this class's own.
      def dependencies
        inherited = superclass.respond_to?(:dependencies) ? superclass.dependencies : {}
        inherited.merge(own_dependencies)
      end

      # Convenience method to instantiate and call the operation.
      #
      # As with {Operation#call}, keywords without braces are the params when no params Hash comes first, and the
      # context when one does. `deps:` is never a param.
      # @example CreateUser.call(email: 'a@b.c')
      # @example CreateUser.call({ email: 'a@b.c' }, locale: :es)
      # @example CreateUser.call({ email: 'a@b.c' }, { locale: :es }, deps: { mailer: FakeMailer.new })
      # @param params [Hash, #to_h, nil]
      # @param context [Hash, nil]
      # @param deps [Hash] See {Operation#initialize}.
      # @raise [ArgumentError] When a context Hash and context keywords are both given.
      def call(params = nil, context = nil, deps: {}, **keywords)
        if params.nil?
          params = keywords
        elsif context && !keywords.empty?
          raise ArgumentError, "#{name || 'The operation'}.call got a context Hash and context keywords " \
                               "(#{keywords.keys.inspect}); give the context once"
        else
          context ||= keywords
        end
        new(deps: deps).call(params, context || {})
      end

      # Enables a plugin for the operation and its subclasses. Enabling one the operation already has (for
      # instance again in a subclass) does nothing, so its hooks never run twice.
      #
      # Its `DSL` methods are available in the `process` blocks of this operation and its subclasses only, so
      # declare `plugin` before `process`.
      # @param name [Symbol] The registered plugin name.
      def plugin(name)
        require 'dry-configurable'
        mod = NextStation::Plugins.load_plugin(name)
        return if loaded_plugins.include?(mod)

        own_plugins << mod

        extend mod::ClassMethods if mod.const_defined?(:ClassMethods)
        include mod::InstanceMethods if mod.const_defined?(:InstanceMethods)

        if mod.const_defined?(:Errors) && mod::Errors.respond_to?(:definitions)
          errors(mod::Errors.definitions)
        end

        mod.configure(self) if mod.respond_to?(:configure)
      end

      # @return [Array<Module>] The plugins loaded into this operation: the parent's (read on every call, so a
      #   plugin the parent enables later is seen too), then its own.
      def loaded_plugins
        inherited = superclass.respond_to?(:loaded_plugins) ? superclass.loaded_plugins : []
        inherited.empty? ? own_plugins : (inherited + own_plugins).uniq
      end

      # What a call reads from this class, built again after any DSL change (see {Definition}).
      # @return [Definition]
      # @api private
      def definition
        cached = @next_station_definition if defined?(@next_station_definition)
        generation = Definition.generation
        return cached if cached&.generation == generation

        built = Definition.build(self, generation)
        @next_station_definition = built unless frozen?
        built
      end

      # @return [Array<Module>] The `DSL` modules of the loaded plugins, available in `process` blocks.
      def node_dsl_modules
        loaded_plugins.filter_map { |mod| mod::DSL if mod.const_defined?(:DSL) }
      end

      private

      # The contract of `validate_with do ... end`, with the validation messages of the operation's i18n backend.
      def build_contract(&block)
        contract = Class.new(NextStation::Contract)
        Localization.add_validation_load_paths(contract.config.messages, Localization.backend_for(self))
        contract.instance_eval(&block)
        contract
      end

      # Whether error messages may live in an i18n backend, so the check of the default locale waits until an
      # error is built.
      def deferred_message_check?
        !Localization.backend_for(self).nil?
      end

      def own_plugins
        @own_plugins ||= []
      end

      def own_dependencies
        @own_dependencies ||= {}
      end

      # Builds nodes with the DSL of this operation's plugins.
      def build_nodes(&block)
        Node.with_dsl(node_dsl_modules, &block)
      end

      # The root that class level `step` and `branch` add to. It starts with the parent's steps.
      def class_level_root
        return @root if @root

        @class_level_steps = true
        @root = Node.new(:root) { parent_steps }
      end

      def own_exception_mappings
        @own_exception_mappings ||= []
      end

      def own_after_commit_callbacks
        @own_after_commit_callbacks ||= []
      end
    end

    ClassMethods.prepend(DefinitionTracking)
  end
end
