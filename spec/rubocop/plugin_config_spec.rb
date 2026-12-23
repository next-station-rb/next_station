# frozen_string_literal: true

require 'tmpdir'
require_relative '../support/rubocop'
require_relative '../support/subprocess'

# What an app that enables the plugin gets, so it runs RuboCop as the app does.
# rubocop:disable Style/FormatStringToken -- the tokens are what it checks
RSpec.describe RuboCop::NextStation::Plugin do
  it 'accepts %{key} in the messages of an operation, and only there' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, '.rubocop.yml'), <<~YAML)
        plugins:
          - next_station:
              require_path: rubocop/next_station
      YAML
      File.write(File.join(dir, 'show_user.rb'), <<~'RUBY')
        class ShowUser < NextStation::Operation
          errors do
            error_type :not_found do
              message en: 'User %{id} not found', es: "No existe el usuario %{id}"
            end
          end

          GREETING = 'Hello %{name}'
        end
      RUBY
      output, = SpecSubprocess.ruby('-rrubocop', '-e', 'exit RuboCop::CLI.new.run(ARGV)', '--', '--cache', 'false',
                                    '--format', 'emacs', '--only', 'Style/FormatStringToken', chdir: dir)

      expect(output.scan(/show_user\.rb:(\d+):/).flatten).to eq(['8']), output
    end
  end
end
# rubocop:enable Style/FormatStringToken
