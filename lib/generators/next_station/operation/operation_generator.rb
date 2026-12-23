# frozen_string_literal: true

require 'rails/generators/named_base'
require 'next_station/generators'

module NextStation
  module Generators
    # `rails generate next_station:operation`: an operation in app/operations, in the order the
    # NextStation/OperationLayout cop expects, with its spec or test.
    class OperationGenerator < Rails::Generators::NamedBase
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
        NextStation::Generators.check_steps!(step_names, named_after_operation: options[:steps].empty?)
      rescue NextStation::Generators::Error => e
        raise Thor::Error, e.message
      end

      def create_operation
        template 'operation.rb.tt', File.join('app/operations', class_path, "#{file_name}.rb")
      end

      def create_test
        return if options[:skip_test]

        if test_framework == 'rspec'
          template 'operation_spec.rb.tt', File.join('spec/operations', class_path, "#{file_name}_spec.rb")
          warn_without_rspec_helpers
        else
          template 'operation_test.rb.tt', File.join('test/operations', class_path, "#{file_name}_test.rb")
        end
      end

      private

      # The spec uses NextStation's matchers; adding them to the helper is the install generator's job.
      def warn_without_rspec_helpers
        helper = File.join(destination_root, 'spec/rails_helper.rb')
        return if File.exist?(helper) && NextStation::Generators.rspec_helpers_required?(File.read(helper))

        say_status(:warn, 'spec/rails_helper.rb does not require next_station/rspec, whose matchers the spec ' \
                          'uses: run rails generate next_station:install', :yellow)
      end

      # @return [Array<NextStation::Generators::Param>]
      def params
        @params ||= NextStation::Generators.parse_params(param_specs)
      end

      def step_names
        @step_names ||= options[:steps].empty? ? [file_name] : options[:steps].map(&:to_s)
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

      def sample_params(given = params)
        NextStation::Generators.sample_params(given)
      end

      # A class definition from a template, nested in a module per namespace (`Users::CreateUser` in
      # `module Users`).
      def nested_definition(partial)
        definition = if partial == :operation_class
                       NextStation::Generators.operation_class(binding)
                     else
                       NextStation::Generators.render(File.join(self.class.source_root, partial), binding)
                     end
        NextStation::Generators.nest(definition, class_path.map(&:camelize))
      end
    end
  end
end
