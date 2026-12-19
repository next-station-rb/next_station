# frozen_string_literal: true

require 'lint_roller'
require_relative '../../next_station/version'

module RuboCop
  module NextStation
    # LintRoller plugin that gives RuboCop the default configuration of the NextStation cops.
    class Plugin < LintRoller::Plugin
      CONFIG_PATH = File.expand_path('../../../config/rubocop.yml', __dir__)

      def about
        LintRoller::About.new(
          name: 'next_station',
          version: ::NextStation::VERSION,
          homepage: 'https://github.com/next-station-rb/next_station',
          description: 'RuboCop cops for NextStation operations.'
        )
      end

      def supported?(context)
        context.engine == :rubocop
      end

      def rules(_context)
        LintRoller::Rules.new(type: :path, config_format: :rubocop, value: Pathname.new(CONFIG_PATH))
      end
    end
  end
end
