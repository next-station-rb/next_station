# Changelog

## Unreleased

- New cops, **on by default**: `NextStation/ReservedStepName` (steps named like a method of `NextStation::Operation`),
  `NextStation/NoCallMethod` (`def call` in an operation) and `NextStation/UndefinedStep` (a `step` without its method, or
  a private step no one runs).
- New cop `NextStation/OperationBaseClass`, off by default and enabled by `hanami next_station install`: the classes of
  `app/operations` and `slices/*/operations` must inherit from the base operation. `rubocop -A` corrects the parent.
- `NextStation::Testing::MissingMessages` lists the `error!` types that are not declared or have no message in a locale.

## 1.4.0

- The sub agent for coding agents is gone: `hanami next_station install` writes only the skill and the note in `AGENTS.md`.
  The first `hanami` command run in development after updating deletes the sub agents an older version wrote, and keeps
  the ones the app edited. `--agents` still takes the same names, but only `claude` writes something, its copy of the skill.

## 1.3.0

- New cop `NextStation/HardcodedDependency`, **on by default**: it flags the objects, nested operations and container components
  an operation uses by name in its methods (`Mailer.new`, `FindUser.call`, `Hanami.app["..."]`) instead of declaring them with
  `depends` or `Deps`. It may report new offenses in an app that uses the plugin: `AllowedClasses` accepts value objects, and
  `Enabled: false` turns it off.
- The skill has a reference for contracts and another for results, out of the one for operations, so an agent loads only what
  its task needs.
- The skill has a reference for translations. It and the README tell how to add a language to an app, where the message of a
  symbol in a `rule` is looked up (`key.failure(:odd_id)`, `base.failure(:at_least_one)`), and why it must exist in `en`
  too.
- The skill tells how to read the params in a `rule` (`value`, `values`, `key?`), and that one without keys also runs with
  invalid params, how several operations share a result and errors, and what to do when `match` finds extra fields in a list.
- The examples of a `rule` in the skill fail with a symbol and its translations instead of a text, which every locale got in
  English.
- The skill tells to leave `config.i18n` off in Hanami, and how to take the locale of a request from its headers.
- The skill and the README list the usual types of `NextStation::Types` (`Bool`, `Time`, `Date`...), and the skill tells how
  to see the ones the gem adds and where to write the types of the app.

## 1.2.0

- In development and test, an operation logs a warning with the names of the params its contract dropped, since a field
  someone forgot to declare was lost in silence. `config.warn_dropped_params` controls it, and
  `config.ignored_dropped_params` lists the ones to leave out, with the usual ones (form tokens, `controller`,
  `created_at`...) by default.
- The generated specs and tests check the contract: one example for each param, which must appear in the `details`,
  instead of a single one without params.
- The skill tells how to add a field to an operation without losing it on the way to the database, and no longer touches
  migrations unless asked. The note in `AGENTS.md` reminds of it when a column is added; run
  `hanami next_station install --update-agents` to get the new note, which also overwrites edited agent files.
- The skill and the sub agent for coding agents tell how to test a contract, and ask for it before finishing.
- The skill covers three things that made agents lose time in Hanami apps: the components of a slice come from the slice and
  not from `Hanami.app`, a JSON body needs `config.formats.accept :json`, and how to test an action without a request.
- The skill, the sub agent and a comment in the generated specs ask to check the fields and types of the value of a success:
  `be_successful_operation` alone passes even if the value does not match the `result_schema`.
- The README and the skill explain that `base.failure` in a `rule` leaves its message under the key `nil` of `details`, `""`
  in JSON.
- The skill warns that specs run with `HANAMI_ENV=development` empty the development database.
- The RuboCop plugin lets the messages of `errors` use `%{key}`: `Style/FormatStringToken` no longer flags it inside
  `message`.

## 1.1.0

- `hanami next_station install` writes a skill (`.agents/skills/next-station`) and a sub agent
  (`.agents/agents/next-station.md`) for coding agents, plus the copies that OpenCode, Claude Code, Cursor, Gemini CLI
  and Codex read when the app uses them or `--agents` names them. `--update-agents` overwrites them and `--skip-agents`
  leaves them out.
- Those files follow the gem: the first `hanami` command run in development after updating it writes their new version,
  unless the app edited them. `"auto_update": false` in `.agents/next-station.json` turns it off.
- The install command also adds a note to `AGENTS.md` (and to an existing `CLAUDE.md` or `GEMINI.md`) that tells
  NextStation operations from dry-operation ones.
- New cop `NextStation/DryOperationParent`, off by default and enabled by the Hanami install command: it flags operations
  that inherit from dry-operation's base class.
- The cops now check the operations of Hanami apps (subclasses of any `NextStationOperation`) and the subclasses of other
  operations that declare steps. **They may report offenses in classes they skipped before.**
- The `hanami next_station` commands work with Hanami 3.1: a skipped file no longer raises a `NameError`, and the
  commands print no dry-cli deprecation warnings.

## 1.0.1

### Performance

No public API changes. A call costs about half as much on CRuby with YJIT, and a `Failure` up to five times less on
JRuby (benchmarks of a 3 step operation, with validation, nested, and failing).

- What a call reads from its class (steps, plugins, dependencies, error definitions, `rescue_from` mappings,
  `after_commit` callbacks, the result settings) is derived once and kept until any DSL macro changes an operation,
  instead of walking the class and its parents on every call. A step or dependency that a parent gains later is
  still seen by its subclasses.
- `error!` and a failing nested operation no longer capture a backtrace: the internal `Operation::Halt` is flow
  control, and its `backtrace` is now empty (it is visible only in `retry_if` and in the `on_step_failure` hook).
- The logging subscribers check the level before building a line, and reuse the default formatters.
- Hot paths read settings with `NextStation.config[:name]`, which skips dry-configurable's `method_missing`.
- `State` defines `[]`, `[]=`, `fetch`, `key?`, `has_key?`, `to_h`, `merge` and `merge!` itself instead of
  delegating them with `Forwardable`.
- A step's retry loop no longer leaves blocks with `next` or `return`, which JRuby implements with exceptions.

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
