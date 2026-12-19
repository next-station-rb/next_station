# frozen_string_literal: true

require 'next_station'

NextStation.configure do |config|
  config.logger = Logger.new(File::NULL)
end

RSpec.configure do |config|
  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = '.rspec_status'

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  # The generator specs run the generators, RuboCop and RSpec in other processes: CI (which sets CI) runs them,
  # and SLOW=1 runs them locally.
  config.filter_run_excluding slow: true unless ENV['CI'] || ENV['SLOW']

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end
end
