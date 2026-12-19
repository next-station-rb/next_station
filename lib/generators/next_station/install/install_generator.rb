# frozen_string_literal: true

require 'rails/generators/base'
require 'next_station/generators'

module NextStation
  module Generators
    # `rails generate next_station:install`: the app's base operation, an initializer, and the NextStation cops
    # in .rubocop.yml.
    class InstallGenerator < Rails::Generators::Base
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

        status, content = NextStation::Generators.enable_cops(File.read(rubocop_path))
        case status
        when :present then say_status(:identical, '.rubocop.yml already enables the NextStation cops', :blue)
        when :inline then say_status(:skip, NextStation::Generators::INLINE_PLUGINS_HINT, :yellow)
        else create_file('.rubocop.yml', content, force: true)
        end
      end

      private

      def rubocop_path
        File.join(destination_root, '.rubocop.yml')
      end
    end
  end
end
