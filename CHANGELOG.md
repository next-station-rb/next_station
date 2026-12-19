# Changelog

## 1.0.0

Requires Ruby 4.0 or newer (CRuby, or JRuby 10.1 or newer). This release breaks the 0.x API in several places; the README describes every feature
below.

### Breaking changes

- Operations are stateless: steps receive the `State` and return it, and an operation instance is frozen, so it can
  be reused across requests and threads.
- Unexpected exceptions are no longer turned into a `Failure`: they are published as `operation.error` and raised
  again. Declare the expected ones with `rescue_from`.
- Localization: the locale comes from `context[:locale]` (or `I18n.locale` with `config.i18n`), with fallbacks and
  I18n lookup of error messages.
- `call_operation` no longer passes the parent's injected dependencies to the child; give them with `deps:`.
- `deps:` names nothing an operation does not take: an undeclared name raises `ArgumentError` instead of being
  readable with `dependency`.
- `error!` raises an internal exception that is not a `StandardError`, so `rescue => e` in a step cannot swallow a
  `Failure`.
- A plugin's DSL is available only in the operations that enable it (and their subclasses).
- Class level `step` and `branch` in a subclass are appended to the parent's steps; `process` replaces them unless
  it calls `parent_steps`.
- `logger` is a runtime dependency (a bundled gem since Ruby 4.0).

### Added

- `rescue_from` to turn expected exceptions into declared errors.
- `transaction` blocks and `after_commit` callbacks, through a transaction adapter (ActiveRecord included).
- Rails integration: Railtie, `NextStation::Controller`, ActiveSupport::Notifications bridge, logging through
  `Rails.logger`.
- Pattern matching on `Result`.
- JRuby 10.1 in the CI matrix; the ActiveRecord specs use the JDBC sqlite adapter there.
- `call_operation` options: `deps:`, `on_failure:`, and `with_params:` as an optional Hash or lambda.
- `call_id`, `parent_call_id`, `root_call_id` and `depth` in events and JSON log lines, to link nested calls.
- OpenTelemetry: log lines carry the current `trace_id` and `span_id` whatever the gem load order, and
  `config.tracing` opens spans for operations and steps.
- Optional RuboCop cops: `NextStation/OperationLayout`, `NextStation/RedefinedOperationMacro` and
  `NextStation/PublishLog`.
- Rails generators: `next_station:install` and `next_station:operation`.
- Hanami generators: `hanami next_station install` and `hanami next_station operation` (slices included).
- Hanami 3: `NextStation::Action` renders results from Hanami actions, as `NextStation::Controller` does in Rails.
- Hanami 3 integration (`NextStation::HanamiExtension`): each operation takes the i18n and the database of its slice;
  the app's environment and logger are used unless configured. Error and validation messages can live in each
  slice's `config/i18n`.
- `Transactions::SequelAdapter`, for Sequel, ROM SQL and Hanami DB.
- Per operation `transaction_adapter` and i18n backend, inherited by subclasses.
- `config.structured_logging`: lines reach the logger as a message plus keywords (dry-logger, SemanticLogger).
- `deps:` also overrides dependencies injected through the constructor (Hanami's `Deps`, dry-auto_inject), without
  resolving them from the container.
- `NextStation.already_reported?` for error reporting hooks.
- `require "next_station/rspec"`: the `be_successful_operation`, `be_failed_operation` and `publish_log` matchers,
  and fake operations checked against the real ones (`fake_operation`, `stub_operation`, `have_been_called_with`).
  The install generators require it when the app uses RSpec, and the generated specs use the matchers.

### Fixed

- Inheritance: live parent steps, dependencies and plugins; no duplicated plugins or `after_commit` callbacks;
  `validate_with` called again rebuilds the contract; parent I18n keys apply to subclasses.
- Nested operations: a child's validation error keeps its message; an unexpected exception is reported once.
