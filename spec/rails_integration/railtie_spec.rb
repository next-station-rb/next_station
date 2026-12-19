# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'open3'
require 'rbconfig'

RSpec.describe 'NextStation::Railtie' do
  def boot(env = {})
    script = File.expand_path('boot_app.rb', __dir__)
    lib = File.expand_path('../../lib', __dir__)
    output, status = Open3.capture2e(env, RbConfig.ruby, '-I', lib, script)
    raise "Rails probe failed:\n#{output}" unless status.success?

    JSON.parse(output.lines.last)
  end

  before do
    skip 'railties is not installed' if Gem::Specification.find_all_by_name('railties').empty?
  end

  context 'with the default options' do
    subject(:report) { boot }

    it 'loads the Railtie and takes the environment from Rails.env' do
      expect(report).to include('railtie_loaded' => true, 'environment' => 'production')
    end

    it 'makes NextStation::Controller available without including it anywhere' do
      expect(report['controller_loaded']).to be(true)
    end

    it "uses Rails I18n, letting the app's config/locales override and add messages" do
      expect(report).to include(
        'i18n' => true,
        'validation_details' => { 'email' => ['es obligatorio'] },
        'taken_message' => 'Ya existe una cuenta con a@b.c',
        'taken_message_en' => 'Email a@b.c is taken'
      )
    end

    it 'logs through Rails.logger as rendered JSON lines, keeping its tags' do
      expect(report['logger_is_rails_logger']).to be(true)
      line = report['log_lines'].find { |entry| entry.include?('operation.stop') }
      expect(line).to start_with('[req-42] {')
      expect(JSON.parse(line.delete_prefix('[req-42] '))).to include('level' => 'INFO', 'message' => /completed operation/)
    end

    it 'runs transactions with ActiveRecord' do
      expect(report['transaction_adapter']).to eq('NextStation::Transactions::ActiveRecordAdapter')
    end

    it 'never writes the params to the Rails log' do
      expect(report['log_lines'].join).not_to include('a@b.c')
    end

    it 'publishes ActiveSupport::Notifications events with filter_parameters applied' do
      start = report['events'].find { |name, _params| name == 'operation_start.next_station' }
      expect(start.last).to eq('email' => '[FILTERED]', 'name' => 'Ann')
      expect(report['events'].map(&:first)).to include('operation_stop.next_station')
    end
  end

  context 'with config.next_station.rails_logger = false' do
    it 'keeps the NextStation logger' do
      expect(boot('NEXT_STATION_RAILS_LOGGER' => 'false')['logger_is_rails_logger']).to be(false)
    end
  end
end
