# frozen_string_literal: true

require 'erb'
require 'rails/generators/named_base'

module NextStation
  module Generators
    # `rails generate next_station:operation`: an operation in app/operations, in the order the
    # NextStation/OperationLayout cop expects, with its spec or test.
    class OperationGenerator < Rails::Generators::NamedBase
      # A param of the generated contract: its name, its dry-schema type and a valid sample for the spec.
      Param = Struct.new(:name, :dry_type, :sample)

      # Generator types, as in `rails generate model`, to their dry-schema type and a sample value.
      TYPES = {
        'string' => [:string, "'text'"],
        'text' => [:string, "'text'"],
        'integer' => [:integer, '1'],
        'float' => [:float, '1.5'],
        'decimal' => [:decimal, "'9.99'"],
        'boolean' => [:bool, 'true'],
        'date' => [:date, "'2026-01-01'"],
        'datetime' => [:date_time, "'2026-01-01T10:00:00Z'"],
        'time' => [:time, "'2026-01-01T10:00:00Z'"],
        'array' => [:array, "['value']"],
        'hash' => [:hash, "{ key: 'value' }"]
      }.freeze
      IDENTIFIER = /\A[a-z_][a-z0-9_]*\z/

      source_root File.expand_path('templates', __dir__)

      argument :param_specs, type: :array, default: [], banner: 'param[:type] param[:type]'

      class_option :steps, type: :array, default: [],
                           desc: 'Step names, in order (default: the operation name in snake case)'
      class_option :transaction, type: :boolean, default: false,
                                 desc: 'Run the steps in a transaction block (validation stays outside)'
      class_option :parent, type: :string,
                            desc: 'Parent class (default: ApplicationOperation when it exists, else NextStation::Operation)'
      class_option :test_framework, type: :string,
                                    desc: 'rspec or test_unit (default: the app setting, else rspec when spec/ exists)'
      class_option :skip_test, type: :boolean, default: false, desc: 'Do not create a spec or test'

      # Runs first, so a bad argument creates no file.
      def check_arguments
        params
        invalid = step_names.grep_v(IDENTIFIER)
        raise Thor::Error, "Invalid step names: #{invalid.join(', ')}" unless invalid.empty?

        clashing = step_names.select { |step| reserved?(step) }
        return if clashing.empty?

        hint = if options[:steps].empty?
                 'The step is named after the operation: name it with --steps.'
               else
                 'Pick other names.'
               end
        raise Thor::Error, "Step names clash with methods of NextStation::Operation: #{clashing.join(', ')}. #{hint}"
      end

      def create_operation
        template 'operation.rb.tt', File.join('app/operations', class_path, "#{file_name}.rb")
      end

      def create_test
        return if options[:skip_test]

        if test_framework == 'rspec'
          template 'operation_spec.rb.tt', File.join('spec/operations', class_path, "#{file_name}_spec.rb")
        else
          template 'operation_test.rb.tt', File.join('test/operations', class_path, "#{file_name}_test.rb")
        end
      end

      private

      # @return [Array<Param>]
      def params
        @params ||= param_specs.map do |attribute|
          name, type = attribute.split(':', 2)
          type ||= 'string'
          raise Thor::Error, "Invalid param name: #{name}" unless name.match?(IDENTIFIER)

          dry_type, sample = TYPES.fetch(type.downcase) do
            raise Thor::Error, "Unknown type #{type} for #{name}. Use one of: #{TYPES.keys.join(', ')}"
          end
          Param.new(name, dry_type, sample)
        end
      end

      def step_names
        @step_names ||= options[:steps].empty? ? [file_name] : options[:steps].map(&:to_s)
      end

      def reserved?(name)
        NextStation::Operation.method_defined?(name) || NextStation::Operation.private_method_defined?(name)
      end

      def parent_class
        return options[:parent] if options[:parent]

        base = File.join(destination_root, 'app/operations/application_operation.rb')
        File.exist?(base) ? 'ApplicationOperation' : 'NextStation::Operation'
      end

      def transaction?
        options[:transaction]
      end

      def test_framework
        configured = options[:test_framework] || Rails::Generators.options.dig(:rails, :test_framework)
        return configured.to_s if configured

        File.directory?(File.join(destination_root, 'spec')) ? 'rspec' : 'test_unit'
      end

      # `{ email: 'text', age: 1 }`, valid for the generated contract.
      def sample_params
        return '{}' if params.empty?

        "{ #{params.map { |param| "#{param.name}: #{param.sample}" }.join(', ')} }"
      end

      # A class definition from a partial template, nested in a module per namespace (`Users::CreateUser` in
      # `module Users`), as RuboCop's Style/ClassAndModuleChildren expects.
      def nested_definition(partial)
        source = File.read(File.join(self.class.source_root, partial))
        definition = ERB.new(source, trim_mode: '-').result(binding)
        modules = class_path.map(&:camelize)
        indented = definition.gsub(/^(?=.)/, '  ' * modules.size)
        opening = modules.each_with_index.map { |name, depth| "#{'  ' * depth}module #{name}\n" }.join
        closing = modules.each_index.to_a.reverse.map { |depth| "#{'  ' * depth}end\n" }.join
        "#{opening}#{indented}#{closing}"
      end
    end
  end
end
