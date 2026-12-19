# frozen_string_literal: true

require 'rails/generators/base'

module NextStation
  module Generators
    # `rails generate next_station:install`: the app's base operation, an initializer, and the NextStation cops
    # in .rubocop.yml.
    class InstallGenerator < Rails::Generators::Base
      # The entry added under `plugins:` in .rubocop.yml.
      RUBOCOP_PLUGIN = "  - next_station:\n      require_path: rubocop/next_station\n"

      source_root File.expand_path('templates', __dir__)

      class_option :skip_rubocop, type: :boolean, default: false, desc: 'Leave .rubocop.yml as it is'

      def create_application_operation
        template 'application_operation.rb.tt', 'app/operations/application_operation.rb'
      end

      def create_initializer
        template 'initializer.rb.tt', 'config/initializers/next_station.rb'
      end

      def enable_cops
        return if options[:skip_rubocop]
        return say_status(:skip, '.rubocop.yml not found, so the NextStation cops were not enabled', :yellow) \
          unless File.exist?(rubocop_path)

        content = File.read(rubocop_path)
        return say_status(:identical, '.rubocop.yml already enables the NextStation cops', :blue) \
          if content.include?('rubocop/next_station')

        add_rubocop_plugin(content)
      end

      private

      def rubocop_path
        File.join(destination_root, '.rubocop.yml')
      end

      def add_rubocop_plugin(content)
        if content.match?(/^plugins:[ \t]*$/)
          insert_into_file '.rubocop.yml', RUBOCOP_PLUGIN, after: /^plugins:[ \t]*\n/
        elsif content.match?(/^plugins:/)
          # An inline list (`plugins: [a, b]`) cannot take a nested entry: a second key would replace it.
          say_status :skip, 'add `- next_station: { require_path: rubocop/next_station }` to the plugins of ' \
                            '.rubocop.yml by hand', :yellow
        else
          append_to_file '.rubocop.yml', "#{"\n" unless content.end_with?("\n") || content.empty?}" \
                                         "\nplugins:\n#{RUBOCOP_PLUGIN}"
        end
      end
    end
  end
end
