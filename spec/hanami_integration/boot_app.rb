# frozen_string_literal: true

# Prepares a minimal Hanami 3 app with NextStation and prints what the extension did, as JSON on the last line.
# It runs in its own process (see hanami_extension_spec.rb) so Hanami never leaks into the rest of the suite.
require 'fileutils'
require 'json'
require 'stringio'
require 'tmpdir'

ROOT = Dir.mktmpdir
LOG = StringIO.new

def write(path, content)
  FileUtils.mkdir_p(File.dirname(File.join(ROOT, path)))
  File.write(File.join(ROOT, path), content)
end

write 'app/greeter.rb', <<~RUBY
  module Probe
    class Greeter
      def call(name) = "Hello \#{name}"
    end
  end
RUBY

write 'config/i18n/es.yml', <<~YAML
  es:
    next_station:
      errors:
        probe/operations/sign_up:
          email_taken: "Ya existe una cuenta con %{email}"
YAML
# Shared translations reach every slice.
write 'config/i18n/shared/es.yml', <<~YAML
  es:
    next_station_validations:
      errors:
        filled?: "no puede quedar vacío"
YAML
write 'config/i18n/en.yml', <<~YAML
  en:
    next_station:
      errors:
        probe/operations/sign_up:
          email_taken: "There is already an account for %{email}"
YAML
write 'slices/admin/config/i18n/es.yml', <<~YAML
  es:
    next_station:
      errors:
        banned: "Cuenta bloqueada"
YAML
write 'slices/admin/config/i18n/fr.yml', <<~YAML
  fr:
    next_station_validations:
      errors:
        filled?: "doit être rempli"
YAML
# Hanami registers the db provider of a slice that has a config/db dir.
FileUtils.mkdir_p(File.join(ROOT, 'config/db'))
database = File.join(ROOT, 'probe.sqlite')
ENV['DATABASE_URL'] = RUBY_ENGINE == 'jruby' ? "jdbc:sqlite:#{database}" : "sqlite://#{database}"

require 'hanami'
require 'next_station'

if ENV['NEXT_STATION_OWN_LOGGER'] == 'true'
  OWN_LOGGER = Logger.new(nil)
  NextStation.configure { |config| config.logger = OWN_LOGGER }
end
NextStation::HanamiExtension.config.transactions = ENV.fetch('NEXT_STATION_TRANSACTIONS', 'true') == 'true'

module Probe
  class App < Hanami::App
    config.root = ROOT
    config.logger.stream = LOG
    config.logger.formatter = :json
  end
end
Hanami.prepare

Probe::App['db.gateway'].connection.create_table(:users) { String :email }

module Probe
  module Operations
    class SignUp < NextStation::Operation
      # No message here: it comes from config/i18n, so the default locale check waits until the error is built.
      errors { error_type :email_taken }

      process do
        transaction do
          step :insert
          step :check_taken
        end
      end
      after_commit :notify

      def insert(state)
        Probe::App['db.gateway'].connection[:users].insert(email: state.params[:email])
        publish_log(state, :info, 'User inserted', password: 'secret')
        state.tap { state[:result] = :created }
      end

      def check_taken(state)
        error!(type: :email_taken, msg_keys: { email: state.params[:email] }) if state.params[:email] == 'taken@x.io'
        state
      end

      def notify(state)
        state.context[:notified] << Probe::App['db.gateway'].connection.in_transaction?
      end
    end

    class Child < SignUp; end

    # Hanami's Deps next to depends.
    class Greet < NextStation::Operation
      include Deps['greeter']

      depends punctuation: '!'

      process { step :greet }

      def greet(state)
        state[:result] = greeter.call(state.params[:name]) + dependency(:punctuation)
        state
      end
    end

    # Overrides a Deps component of a nested operation.
    class Welcome < NextStation::Operation
      process { step :welcome }

      def welcome(state)
        call_operation(state, Greet, with_params: { name: 'Bo' }, deps: { greeter: ->(name) { "Hi #{name}" } },
                                     store_result_in_key: :result)
      end
    end

    class Rename < NextStation::Operation
      validate_with { params { required(:name).filled(:string) } }
      process { step :validation }
    end
  end
end

module Admin
  module Operations
    class Ban < Probe::Operations::SignUp
      errors { error_type :banned }
      process { step :ban }
      def ban(_state) = error!(type: :banned)
    end

    class Archive < NextStation::Operation
      process { transaction { step :archive } }
      def archive(state) = state.tap { state[:result] = :archived }
    end

    class Remind < NextStation::Operation
      process { step :noop }
      after_commit :remind
      def noop(state) = state.tap { state[:result] = :ok }
      def remind(state) = state.context[:notified] << :reminded
    end
  end

  class SharedErrors < NextStation::Errors
    error_type :suspended
  end

  class RenameContract < NextStation::Contract
    params { required(:name).filled(:string) }
  end

  module Operations
    class Rename < NextStation::Operation
      validate_with RenameContract
      process { step :validation }
    end
  end
end

i18n = Probe::App['i18n']
users = -> { Probe::App['db.gateway'].connection[:users].select_map(:email) }
notified = []

report = {
  environment: NextStation.config.environment.current,
  logger_is_app_logger: NextStation.config.logger.equal?(Probe::App['logger']),
  logger_is_own: defined?(OWN_LOGGER) ? NextStation.config.logger.equal?(OWN_LOGGER) : nil,
  structured_logging: NextStation.config.structured_logging,
  app_backend: Probe::Operations::SignUp.i18n_backend.class.name,
  child_shares_backend: Probe::Operations::Child.i18n_backend.equal?(Probe::Operations::SignUp.i18n_backend),
  admin_backend_differs: !Admin::Operations::Ban.i18n_backend.equal?(Probe::Operations::SignUp.i18n_backend),
  shared_errors_backend: Admin::SharedErrors.i18n_backend.class.name,
  adapter: Probe::Operations::SignUp.transaction_adapter&.class&.name,
  admin_message: Admin::Operations::Ban.new.call({}, locale: :es).error.message,
  deps: {
    default: Probe::Operations::Greet.call(name: 'Ann').value,
    overridden: Probe::Operations::Greet.call({ name: 'Ann' }, deps: { greeter: ->(name) { "Hey #{name}" },
                                                                       punctuation: '?' }).value,
    nested: Probe::Operations::Welcome.call.value
  }
}
# SignUp needs a transaction adapter: with transactions turned off, there is nothing more to see.
abort_report = report[:adapter].nil?
puts JSON.generate(report) if abort_report
exit if abort_report

report[:default_locale_message] = Probe::Operations::SignUp.new.call({ email: 'taken@x.io' }, notified: notified)
                                                           .error.message
report[:slice_locale_message] = i18n.with_locale(:es) do
  Probe::Operations::SignUp.new.call({ email: 'taken@x.io' }, notified: notified).error.message
end
report[:success] = Probe::Operations::SignUp.new.call({ email: 'new@x.io' }, notified: notified).success?
report[:users] = users.call
report[:notified] = notified.dup
report[:admin_transaction_error] =
  begin
    Admin::Operations::Archive.new.call
    nil
  rescue NextStation::TransactionError => e
    e.message
  end
remind = []
Admin::Operations::Remind.new.call({}, notified: remind)
report[:admin_after_commit] = remind
report[:log] = LOG.string.lines.map { |line| JSON.parse(line) }.select { |line| line['event'] }

validation = ->(operation, locale) { operation.new.call({ name: '' }, locale: locale).error.details[:name] }
report[:validation] = {
  app_es: validation.call(Probe::Operations::Rename, :es),
  app_fr: validation.call(Probe::Operations::Rename, :fr),
  admin_es: validation.call(Admin::Operations::Rename, :es),
  admin_fr: validation.call(Admin::Operations::Rename, :fr),
  admin_en: validation.call(Admin::Operations::Rename, :en)
}

puts JSON.generate(report)
