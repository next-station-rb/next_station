# frozen_string_literal: true

require_relative 'lib/next_station/version'

Gem::Specification.new do |spec|
  spec.name          = 'next_station'
  spec.version       = NextStation::VERSION
  spec.authors       = ['Hugo Vilchis']
  spec.email = ['havilchis@users.noreply.github.com']

  spec.summary = 'A lightweight, flexible framework for building service objects (Operations) in Ruby'
  spec.homepage = 'https://github.com/next-station-rb/next_station'
  spec.license = 'MIT'
  spec.required_ruby_version = '>= 4.0'

  spec.metadata['source_code_uri'] = 'https://github.com/next-station-rb/next_station'
  spec.metadata['changelog_uri'] = 'https://github.com/next-station-rb/next_station/blob/main/CHANGELOG.md'
  # The optional RuboCop plugin (lib/rubocop/next_station.rb); RuboCop is not a runtime dependency.
  spec.metadata['default_lint_roller_plugin'] = 'RuboCop::NextStation::Plugin'

  # Only what a user of the gem needs: the code, the RuboCop defaults and the docs.
  spec.files = Dir.chdir(__dir__) do
    Dir['lib/**/*.rb', 'lib/**/*.yml', 'lib/next_station/**/*.{erb,md}', 'lib/generators/**/{*.tt,*.erb,USAGE}',
        'config/**/*.yml'] +
      %w[README.md CHANGELOG.md LICENSE.txt PLUGIN_SYSTEM_GUIDE.md]
  end
  spec.bindir        = 'exe'
  spec.executables   = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ['lib']

  spec.add_dependency 'dry-configurable', '~> 1.4'
  spec.add_dependency 'dry-monitor', '~> 1.0'
  spec.add_dependency 'dry-struct', '~> 1.8'
  spec.add_dependency 'dry-types', '~> 1.9'
  spec.add_dependency 'dry-validation', '~> 1.12'
  # A bundled gem since Ruby 4.0, no longer a default one: it must be declared.
  spec.add_dependency 'logger', '~> 1.7'

  # Development and test dependencies live in the Gemfile.
end
