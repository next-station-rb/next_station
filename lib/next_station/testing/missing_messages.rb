# frozen_string_literal: true

require 'prism'
require_relative '../../next_station'

module NextStation
  module Testing
    # Finds the errors an app can fail with and has no text for: a type given to `error!` that no `errors` block
    # declares, and a declared type with no message, inline or in the i18n files, in one of the locales.
    #
    # The operations must be loaded (`Hanami.app.boot`, `Rails.application.eager_load!`). The types of `error!` are
    # read from the source of the methods of each operation, so only literal ones (`type: :not_found`) are seen,
    # not those a variable holds, nor those of a lambda written in the class body.
    #
    # @example In a spec
    #   require 'next_station/rspec'
    #
    #   RSpec.describe 'Error messages' do
    #     it 'has a text for every error' do
    #       expect(NextStation::Testing::MissingMessages.call(locales: %i[en es])).to be_empty
    #     end
    #   end
    module MissingMessages
      # One problem. `locale` is nil when the type is not declared.
      Missing = Data.define(:operation, :type, :locale, :key) do
        def to_s
          return "#{operation}: error!(type: #{type.inspect}) is not declared in `errors`" unless locale

          "#{operation}: no #{locale} message for #{type.inspect} (#{key})"
        end
        alias_method :inspect, :to_s
      end

      GEM_DIRECTORY = "#{File.expand_path('../..', __dir__)}/".freeze
      private_constant :GEM_DIRECTORY

      class << self
        # @param locales [Array<Symbol>, nil] The locales every error needs; by default, the default locale of
        #   each operation. A parent counts (`es` for `es-MX`), the default locale does not.
        # @param operations [Array<Class>] By default, every operation with a name.
        # @return [Array<Missing>] Empty when nothing is missing.
        # @raise [ArgumentError] When there is no operation to check, so the app was not loaded.
        def call(locales: nil, operations: loaded_operations)
          raise ArgumentError, 'No operations to check: load the app first' if operations.empty?

          files = {}
          operations.sort_by(&:name).flat_map { |operation| check(operation, locales, files) }
        end

        private

        def loaded_operations(parent = NextStation::Operation)
          parent.subclasses.flat_map do |operation|
            [*(operation if operation.name), *loaded_operations(operation)]
          end
        end

        def check(operation, locales, files)
          definitions = operation.error_definitions
          backend = Localization.backend_for(operation)
          scopes = Localization.scopes_for(operation)
          wanted = locales || [Localization.default_locale(backend)]

          types_of(operation, definitions, files).flat_map do |type|
            definition = definitions[type]
            next Missing.new(operation.name, type, nil, nil) unless definition

            wanted.reject { |locale| definition.message?(locale, scopes: scopes, backend: backend) }
                  .map { |locale| Missing.new(operation.name, type, locale, keys(scopes, type)) }
          end
        end

        def keys(scopes, type)
          [scopes.first, nil].uniq.map { |scope| [Localization::ERRORS_NAMESPACE, scope, type].compact.join('.') }
                             .join(' or ')
        end

        # The declared types and those given to `error!`. The gem's `:validation` only counts with a contract.
        def types_of(operation, definitions, files)
          declared = definitions.keys
          declared -= [:validation] unless operation.validation_contract_class
          (declared | raised_types(operation, files)).sort
        end

        def raised_types(operation, files)
          owners = operation.ancestors.take_while { |owner| owner != NextStation::Operation }
          owners.flat_map do |owner|
            (owner.instance_methods(false) + owner.private_instance_methods(false)).flat_map do |name|
              file, line = owner.instance_method(name).source_location
              next [] unless file && !file.start_with?(GEM_DIRECTORY) && File.file?(file)

              (files[file] ||= types_by_line(file)).fetch(line, [])
            end
          end.uniq
        end

        # @return [Hash{Integer => Array<Symbol>}] The `error!` types of each method, by the line of its `def`.
        def types_by_line(file)
          found = {}
          each_node(Prism.parse_file(file).value) do |node|
            next unless node.is_a?(Prism::DefNode)

            types = []
            each_node(node) { |child| types.concat(error_types(child)) }
            found[node.location.start_line] = types
          end
          found
        end

        def each_node(node, &block)
          yield node
          node.compact_child_nodes.each { |child| each_node(child, &block) }
        end

        def error_types(node)
          return [] unless node.is_a?(Prism::CallNode) && node.name == :error!

          keywords = node.arguments&.arguments&.grep(Prism::KeywordHashNode)&.first
          pairs = keywords ? keywords.elements.grep(Prism::AssocNode) : []
          pairs.filter_map do |pair|
            next unless pair.key.is_a?(Prism::SymbolNode) && pair.key.unescaped == 'type'

            pair.value.unescaped.to_sym if pair.value.is_a?(Prism::SymbolNode)
          end
        end
      end
    end
  end
end
