# frozen_string_literal: true

require 'rails/generators/base'
require 'next_station/generators'

module NextStation
  module Generators
    # `rails generate next_station:install`: the app's base operation, an initializer, the NextStation cops in
    # .rubocop.yml, and NextStation's RSpec helpers in spec/rails_helper.rb when the app uses RSpec.
    class InstallGenerator < Rails::Generators::Base
      source_root File.expand_path('templates', __dir__)

      RAILS_HELPER = 'spec/rails_helper.rb'

      class_option :skip_rubocop, type: :boolean, default: false, desc: 'Leave .rubocop.yml as it is'
      class_option :skip_rspec, type: :boolean, default: false, desc: 'Leave spec/rails_helper.rb as it is'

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

      def require_rspec_helpers
        return if options[:skip_rspec]

        path = File.join(destination_root, RAILS_HELPER)
        unless File.exist?(path)
          return say_status(:skip, "#{RAILS_HELPER} not found (no RSpec), so next_station/rspec was not required",
                            :yellow)
        end

        # rspec-rails leaves the loading of spec/support commented out, so the line goes in the helper itself.
        status, content = NextStation::Generators.require_rspec_helpers(File.read(path),
                                                                        after: %r{^require ["']rspec/rails["'].*\n})
        if status == :present
          say_status(:identical, "#{RAILS_HELPER} already requires next_station/rspec", :blue)
        else
          create_file(RAILS_HELPER, content, force: true)
        end
      end

      private

      def rubocop_path
        File.join(destination_root, '.rubocop.yml')
      end
    end
  end
end
