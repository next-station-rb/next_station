# NextStation

NextStation is a lightweight, thread-safe framework for building service objects (Operations) in Ruby, in the
Railway style: a clean DSL for the steps of a business process, explicit `Success` and `Failure` results, localized
errors, validation with dry-validation, and optional Rails and Hanami integration.

## Index

- [Installation](#installation)
- [Getting Started](#getting-started)
- [Core Concepts](#core-concepts)
- [Flow Control](#flow-control)
- [Errors](#errors)
- [Input Validation](#input-validation)
- [Localization](#localization)
- [Transactions and after_commit](#transactions-and-after_commit)
- [Inheritance](#inheritance)
- [Nested Operations](#nested-operations)
- [Dependency Injection](#dependency-injection)
- [Logging and Monitoring](#logging-and-monitoring)
- [Plugins](#plugins)
- [Result Value and Shape](#result-value-and-shape)
- [Configuration](#configuration)
- [Testing with RSpec](#testing-with-rspec)
- [Rails](#rails)
- [Hanami](#hanami)
- [RuboCop](#rubocop)
- [License](#license)

## Installation

NextStation needs Ruby 4.0 or newer; it runs on CRuby and on JRuby 10.1 or newer. Add this line to your application's Gemfile and run `bundle install`:

```ruby
gem 'next_station'
```

## Getting Started

An operation inherits from `NextStation::Operation`, lists its steps in `process`, and declares the errors it can
return:

```ruby
require 'next_station'

class UserOnboarding < NextStation::Operation
  errors do
    error_type :invalid_email do
      message en: "Email is invalid. It must contain '@'."
    end
  end

  process do
    step :validate_email
    step :send_welcome_email
    step :finalize
  end

  def validate_email(state)
    error!(type: :invalid_email) unless state.params[:email].to_s.include?("@")
    state
  end

  def send_welcome_email(state)
    state[:message_id] = Mailer.welcome(state.params[:email]).id
    publish_log state, :info, "Welcome email sent"
    state
  end

  def finalize(state)
    state[:result] = { status: "onboarded", message_id: state[:message_id] }
    state
  end
end

result = UserOnboarding.new.call(email: "alice@example.com")
result.success? # => true
result.value    # => { status: "onboarded", message_id: 12345 }

result = UserOnboarding.new.call(email: "bobexample.com") # stops at the first step
result.failure?      # => true
result.error.type    # => :invalid_email
result.error.message # => "Email is invalid. It must contain '@'."
```

`UserOnboarding.call(params, context)` is a shortcut for `UserOnboarding.new.call(params, context)`.

## Core Concepts

### State

Each call builds a `NextStation::State`, passes it to every step, and each step **must return it** (anything else
raises `NextStation::StepReturnValueError`). It holds:

- `state.params`: the input given to `call(params, context)`.
- `state.context`: read-only data shared with nested operations, such as the current user or the `:locale`.
- `state[:key]`: anything the steps want to hand to the next ones.
- `state.locale`, `state.current_step` and `state.step_attempt`.

```ruby
def find_user(state)
  state[:user] = User.find(state.params[:id])
  state
end

def check_access(state)
  error!(type: :forbidden) unless state[:user].owner?(state.context[:current_user])
  state
end
```

### Operations are stateless

An operation instance holds only its dependencies and is frozen after `.new`. Everything that belongs to one call
lives in its `State`, so one instance can be built once (for example in a DI container) and called from many threads
at the same time. Assigning an instance variable inside a step raises `FrozenError`: use the state instead.

`CreateUser.call(params)` builds an instance on every call, so it resolves the `depends` defaults (and any
constructor injection) each time. In a hot path, build the instance once and reuse it:

```ruby
CREATE_USER = CreateUser.new
CREATE_USER.call(params)
```

### Result

`call` returns a `NextStation::Result::Success` or a `NextStation::Result::Failure`:

- `success?` and `failure?`.
- `value`: the result of a `Success` (see [Result Value and Shape](#result-value-and-shape)).
- `error`: the `Result::Error` of a `Failure`, with `type`, `message`, `help_url`, `details`, `msg_keys` and the
  `locale` of the message. `error.to_h` gives them as a Hash, and `error.message(:en)` builds the message in another
  locale.

Results support pattern matching. A `Failure` exposes its `error` and, for shorter patterns, the error's fields:

```ruby
case CreateUser.new.call(params)
in NextStation::Result::Success(value: { id: })
  puts "created #{id}"
in NextStation::Result::Failure(type: :email_taken, message:)
  puts message
in NextStation::Result::Failure(type: :validation, details:)
  puts details # => { email: ["is missing"] }
in NextStation::Result::Failure(error:)
  raise "unhandled error #{error.type}"
end
```

A `Success` pattern that does not ask for `value` never builds it, so an enforced result schema is only checked
when the value is read.

### Input params

`call` takes a Hash. Anything else that responds to `to_h` (a Struct, permitted `ActionController::Parameters`,
Hanami's `request.params`) is converted first. Only `to_h` is used, so unpermitted Rails params raise `ActionController::UnfilteredParameters`
before the operation starts (see [Params](#params)).

## Flow Control

### Skipping a step

```ruby
step :send_notification, skip_if: ->(state) { state.params[:do_not_contact] }
```

### Branching

A `branch` runs its steps only when the condition holds. Branches can be nested.

```ruby
branch ->(state) { state.params[:is_admin] } do
  step :grant_admin_privileges
  step :log_admin_action
end
```

### Retries

`retry_if` receives the state and the exception (nil when the step returned normally) and returns whether to run the
step again, up to `attempts` times, waiting `delay` seconds in between:

```ruby
step :call_external_api,
     retry_if: ->(_state, exception) { exception.is_a?(Timeout::Error) },
     attempts: 3,
     delay: 1

step :check_job_status,
     retry_if: ->(state, _exception) { state[:job_status] == "pending" },
     attempts: 5,
     delay: 2
```

`state.step_attempt` gives the current attempt. When the attempts run out, the last exception propagates (or becomes
a `Failure`, if it is declared with [`rescue_from`](#unexpected-exceptions-and-rescue_from)). The delay uses `sleep`,
so it blocks the thread.

## Errors

### Declaring errors

An operation returns only the error types it declares:

```ruby
class CreateUser < NextStation::Operation
  errors do
    error_type :email_taken do
      message en: "Email %{email} is taken", es: "El correo %{email} ya existe"
      help_url "https://example.com/support/email-taken"
    end
  end
end
```

Every error type needs a message in the default locale (see [Localization](#localization)). Templates use
`%{key}`, filled with the `msg_keys` of the failure.

Errors shared by several operations go in a `NextStation::Errors` class. An operation can add its own types or
override shared ones:

```ruby
class CommonErrors < NextStation::Errors
  error_type :not_found do
    message en: "Resource not found", es: "Recurso no encontrado"
  end
end

class GetUser < NextStation::Operation
  errors CommonErrors

  errors do
    error_type :not_found do
      message en: "User %{id} not found"
    end
  end
end
```

Subclasses inherit the error types of their parent.

### Halting

`error!` stops the operation and returns a `Failure` of a declared type (an undeclared one raises):

```ruby
def check_email(state)
  if User.exists?(email: state.params[:email])
    error!(type: :email_taken, msg_keys: { email: state.params[:email] }, details: { field: :email })
  end
  state
end
```

`msg_keys` fill the message template; `details` travel to the caller as they are.

`error!` raises an internal exception that is not a `StandardError`, so a step with `rescue => e` cannot swallow
the `Failure` by mistake (from `error!` or from a nested operation). It carries no backtrace: it is flow control, not
a bug, and skipping the backtrace makes a `Failure` much cheaper, above all on JRuby.

### Unexpected exceptions and `rescue_from`

A `Failure` is for errors you expect and declare. Any other exception raised by a step is a bug: NextStation does
**not** turn it into a `Failure`. It propagates to the caller untouched (your 500 page, error tracker or job retry),
after being published as `operation.error` and logged at `ERROR` with its backtrace.

When an exception is expected (a provider timeout, a unique constraint), declare it with `rescue_from` and it becomes
a regular, localized `Failure`, whose template is filled with the operation's params:

```ruby
class ChargeInvoice < NextStation::Operation
  errors do
    error_type :upstream_timeout do
      message en: "The payment provider did not answer for invoice %{invoice_id}"
    end
  end

  rescue_from Net::ReadTimeout, Net::OpenTimeout, as: :upstream_timeout
end
```

- Subclasses of the exception match too. A subclass of the operation wins over its parent, and the last
  `rescue_from` wins inside the same class.
- With `retry_if`, only the exception that survives the last attempt is converted.
- The exception never travels inside the `Result`, because its message often holds internals (SQL, hostnames). It
  goes to the logs: `operation.stop` carries it as `:exception`, and the built-in logger writes that line at `WARN`.
- A template that names a key the params lack raises `NextStation::ErrorMessageError` (with the original exception
  as its `cause`). The same holds for `error!` with missing `msg_keys`.
- The gem's own misuse errors (`NextStation::Error`) are never converted.

## Input Validation

### Contracts

`validate_with` takes a dry-validation contract, inline or as a class, and `step :validation` runs it:

```ruby
class CreateUser < NextStation::Operation
  validate_with do
    params do
      required(:email).filled(:string, format?: /@/)
      required(:age).filled(:integer, gteq?: 18)
    end
  end

  process do
    step :validation
    step :persist
  end

  def persist(state)
    User.create!(state.params) # coerced and filtered: age is an Integer, unknown keys are gone
    state
  end
end
```

A contract class should inherit from `NextStation::Contract` (a `Dry::Validation::Contract`) to get the same
translated messages as an inline one. A class that inherits straight from `Dry::Validation::Contract` keeps its own
messages.

```ruby
class TokenContract < NextStation::Contract
  params { required(:token).filled(:string) }
end

class Authenticate < NextStation::Operation
  validate_with TokenContract
  process { step :validation }
end
```

### The `:validation` step

- When the params are invalid, the operation stops with a `Failure` of type `:validation`, whose `details` hold
  dry-validation's errors, in the locale of the call (`{ email: ["must be filled"] }`).
- A `rule` with keys runs only when those params are valid, but one without keys always runs: `values[:from] > values[:to]`
  in it raises when a param is missing. Name them, `rule(:from, :to)`, and check `key?` for an optional one.
- The errors a `rule` adds with `base.failure` belong to no param, so their key is `nil`, `""` in JSON. Use `key.failure`, or
  `key(:to).failure` in a rule of several params, to point to one.
- When they are valid, `state.params` is replaced by the coerced and filtered values.
- With `validate_with`, calling an operation whose `process` lacks `step :validation` raises
  `NextStation::ValidationError`. `skip_validation!` turns validation off (the step does nothing), and
  `force_validation!` turns it back on, for instance in a subclass.

### Params the contract drops

A contract drops the params it does not declare, so clients cannot choose what gets saved. A field you forgot to add is
dropped too, so in development and test NextStation logs a warning with its name, never its value:

```text
CreateUser dropped params not in its contract: phone, address.zip
```

The result does not change. `config.warn_dropped_params` turns it off (`false`) or on in every environment (`true`).
Some params are left out of the warning, because contracts skip them on purpose:

- form fields: `_csrf_token`, `authenticity_token`, `_method`, `utf8`, `commit`, `button`;
- what Rails adds: `controller`, `action`, `format`;
- columns the database fills in: `created_at`, `updated_at`.

Add yours, written as the warning prints them. A name without a dot is a top level param only:

```ruby
NextStation.configure do |config|
  config.ignored_dropped_params += [:tracking_id, "address.zip"]
end
```

If your app has a real field with one of those names, assign the whole list instead, without it. The warning is a
`publish_log`, so a spec can check it: `expect { result }.not_to publish_log(:warn, /dropped params/)`.

To reject those params instead, with a `:validation` failure, set `config.validate_keys = true` inside `validate_with`.

### The validation message

The default message is "One or more parameters are invalid. See validation details." (in English and Spanish).
Declare `:validation` to change it:

```ruby
errors do
  error_type :validation do
    message en: "The provided data is invalid: %{errors}"
  end
end
```

`%{errors}` is one readable line, such as `email must be filled; address.city is missing`. It is the only key a
validation message gets, so a message can never echo the params (a password, for instance) back to the client.

## Localization

Every message NextStation builds (error messages and validation details) is written in the **locale of the call**:

1. `context[:locale]`, as in `call(params, { locale: :es })`;
2. else `I18n.locale`, when `config.i18n` is on (always with Rails), or the current locale of the slice's i18n
   with Hanami (see [Slices](#slices));
3. else `config.default_locale` (`:en`, or the default locale of I18n or of the slice's i18n).

Steps read it as `state.locale`, and nested operations inherit it.

```ruby
result = CreateUser.new.call({ email: "taken@example.com" }, { locale: :es })
result.error.message # => "El correo taken@example.com ya existe"
```

NextStation ships the validation messages in English and Spanish, in
[`lib/next_station/config/errors.yml`](lib/next_station/config/errors.yml). To add a language, copy a whole block of that
file to your locale files and translate it: when one message of a call is missing, all its `details` come in the next locale
of the [fallbacks](#fallbacks).

A symbol in a `rule` is looked up in the same place: `key.failure(:odd_id)` in `next_station_validations.errors.odd_id` (or
`errors.rules.<param>.odd_id`), and `base.failure(:at_least_one)` in `errors.rules.at_least_one`. Define these keys in `en`
too, even if the app does not use it: dry-validation builds each message in `en` first, and raises
`Dry::Validation::MissingMessageError` without it.

### Fallbacks

For each message, NextStation tries the locale, then its parents (`:"es-MX"`, then `:es`), then the default locale,
and `:en` (the language of the built-in messages) last. To catch a missing translation instead, raise:

```ruby
NextStation.configure do |config|
  config.default_locale = :es          # set it before defining operations
  config.missing_translation = :raise  # :fallback (default) or :raise
end
```

With `:raise`, `NextStation::MissingTranslationError` is raised when neither the locale nor its parents have the
message, which is handy in tests.

### Messages in another locale

```ruby
error = CreateUser.new.call({ email: "taken@example.com" }, { locale: :es }).error
error.message      # => "El correo taken@example.com ya existe"
error.message(:en) # => "Email taken@example.com is taken"
error.locale       # => :es
```

Only the message changes: `details`, and `%{errors}` in a validation message, stay in the locale of the call.

### I18n

With `config.i18n = true` (the Railtie turns it on), NextStation uses the i18n gem:

- `I18n.locale` is the locale of a call that gives none, so the `around_action` that sets it per request is enough.
- Error messages are looked up in the locale files before the `message` of the operation: first
  `next_station.errors.<operation>.<type>`, then the same key for each parent operation, then
  `next_station.errors.<type>`, where `<operation>` is the class name in snake case (`Users::CreateUser` gives
  `users/create_user`). An error type can then have no `message` at all, and
  the check for a default locale message waits until the error is built.
- Validation messages come from `I18n.load_path`. The gem adds its file first, so the app's files override it and
  can add languages.

```yaml
# config/locales/es.yml
es:
  next_station:
    errors:
      validation: "Revisa los datos enviados"                # every operation
      users/create_user:
        email_taken: "Ya existe una cuenta con %{email}"     # only Users::CreateUser
  next_station_validations:
    errors:
      filled?: "es obligatorio"                              # overrides the gem's Spanish message
```

NextStation fills the templates itself, so a missing key still raises `NextStation::ErrorMessageError`. I18n's own
fallbacks (`config.i18n.fallbacks`) are not used: the rules above decide which locale comes next. Outside Rails,
enable it before defining operations, and preferably before I18n loads its files.

With Hanami, leave `config.i18n` off: each slice's `config/i18n` files play this role, for error and validation messages (see
[Slices](#slices)). Turned on, it would look for the validation messages in the global `I18n.load_path`, where Hanami puts
none of them.

## Transactions and after_commit

An operation owns its transaction: it decides which steps are atomic, and its caller does not have to know.

```ruby
class CreateUser < NextStation::Operation
  process do
    step :validation
    transaction do
      step :create_user
      step :create_profile
    end
    step :build_response # runs once the transaction committed
  end

  after_commit :enqueue_welcome_email

  def enqueue_welcome_email(state)
    WelcomeEmailJob.perform_later(state[:user].id)
  end
end
```

Inside `transaction do ... end`:

- A `Failure` (`error!`, a failed nested operation) rolls back the block, and the operation returns that `Failure`.
- An exception rolls back too, then propagates, or becomes a `Failure` when declared with `rescue_from`.
- Do not use `raise ActiveRecord::Rollback`: ActiveRecord swallows it and the remaining steps would be skipped
  silently. NextStation raises `NextStation::TransactionError` when it happens; use `error!` instead.
- A nested operation with its own `transaction` runs in a savepoint. If its `Failure` reaches the parent through
  `call_operation`, the parent fails too and everything is rolled back.

**Steps after the block or `after_commit`?** Steps after the block are part of the railway and can still fail: use
them for work that belongs to the result. `after_commit` callbacks run once the *outermost* transaction commits (the
operation's own, a parent operation's, or one the caller opened), never after a `Failure` or a rollback, and at once
when there is no transaction. Use them for effects that cannot be undone, such as enqueuing a job or sending an
email. They receive the final state, cannot change the result, and an exception they raise reaches whoever
committed, so keep them small.

### Adapter

The core knows no database: `transaction` and `after_commit` go through `config.transaction_adapter`. With Rails and
ActiveRecord, the Railtie sets `NextStation::Transactions::ActiveRecordAdapter` (ActiveRecord 7.2 or newer for
`after_commit`). For another database, or outside Rails:

```ruby
require 'next_station/transactions/active_record_adapter'

NextStation.configure do |config|
  config.transaction_adapter = NextStation::Transactions::ActiveRecordAdapter.new(-> { AnalyticsRecord })
end
```

For Sequel (and ROM SQL or Hanami DB, which run on it), `NextStation::Transactions::SequelAdapter` takes the
database, or a lambda returning it:

```ruby
NextStation.config.transaction_adapter = NextStation::Transactions::SequelAdapter.new(DB)
```

An operation can use its own adapter, for a second database for instance; its subclasses inherit it:

```ruby
class Reports::Rebuild < ApplicationOperation
  self.transaction_adapter = NextStation::Transactions::SequelAdapter.new(-> { REPORTS_DB })
end
```

Any object with `transaction { ... }` and `after_commit { ... }` works. `transaction` without an adapter raises
`NextStation::TransactionError`; `after_commit` without one runs right after a successful call.

## Inheritance

A subclass inherits everything from its parent: steps, errors, `rescue_from`, dependencies, plugins, contract,
`after_commit` callbacks and result settings. What the parent gains later (a plugin, a dependency) reaches the
subclass too. Declaring again what the parent already has (`plugin`, `after_commit`) does nothing twice.

Steps can be extended or replaced:

```ruby
class CreateAdmin < CreateUser
  step :grant_admin_role # class level: runs after every step of CreateUser
end

class ImportUser < CreateUser
  process do              # a process block replaces the parent's steps...
    step :normalize_row
    parent_steps          # ...unless it runs them where it calls parent_steps
    step :log_import
  end
end
```

Class level `step` and `branch` followed by a `process` block raise `ArgumentError`, since the block would discard
them. A plugin's DSL (its blocks for `process`) is available in the operation that enables it and its subclasses
only.

## Nested Operations

`call_operation` runs another operation inside a step, with the same context (and locale):

```ruby
class SyncUser < NextStation::Operation
  depends remote_op: -> { FetchRemoteProfile.new }

  errors do
    error_type :provider_error do
      message en: "External sync failed: %{reason}"
    end
  end

  process do
    step :fetch_remote_data
    step :save
  end

  def fetch_remote_data(state)
    call_operation(state, dependency(:remote_op),
                   with_params: ->(s) { { uid: s.params[:id] } }, # a Hash, or a lambda with or without the state
                   store_result_in_key: :remote_profile)
  end

  def save(state)
    state[:result] = Profile.upsert(state[:remote_profile])
    state
  end
end
```

`call_operation` takes an operation instance (as above, so tests can inject a fake) or a class. The parent's
injected dependencies are not passed on, since two operations may give the same name to different things; give the
child's with `deps:` when you pass a class:

```ruby
call_operation(state, CreateOrder, with_params: { sku: 'A1' }, deps: { repo: dependency(:order_repo) })
```

When the nested operation fails, the parent fails too:

- If the parent declares its own definition of the error type, the error is built again with the parent's message,
  the child's `msg_keys` and `details`.
- Otherwise the child's error comes back as it is. That includes `:validation` (unless the parent defines its own),
  an error type both share from a `NextStation::Errors` class, and a parent message that needs keys the child did
  not give.

To go on after a failure, handle it with `on_failure:`, a method name or a lambda that receives the state and the
child's error and returns the state. It can call `error!` to fail with another error:

```ruby
def fetch_avatar(state)
  call_operation(state, FetchAvatar, with_params: ->(s) { { email: s.params[:email] } },
                                      store_result_in_key: :avatar,
                                      on_failure: :use_default_avatar)
end

def use_default_avatar(state, _error)
  state[:avatar] = DEFAULT_AVATAR
  state
end
```

An unexpected exception in the nested operation propagates through the parent. Each operation publishes
`operation.error`; the outer ones with `already_reported: true`, so it is logged and tracked once.

## Dependency Injection

`depends` declares dependencies and their defaults. A lambda is called once, when the operation is built with `.new`
(not on every call), so the instance can be reused across requests and threads:

```ruby
class CreateUser < NextStation::Operation
  depends mailer: -> { Mailer.new }, repository: UserRepository.new

  def send_welcome_email(state)
    dependency(:mailer).send_welcome(state.params[:email])
    state
  end
end

CreateUser.new(deps: { mailer: FakeMailer.new }) # in tests
```

Subclasses inherit dependencies and can override them with `depends`. Nested operations do not receive them (see
[Nested Operations](#nested-operations)).

`deps:` (in `.new`, `.call` and `call_operation`) also overrides the dependencies an operation takes through its
constructor, such as Hanami's `Deps` or dry-auto_inject: names declared with `depends` stay in `deps:`, and any other
name is passed to the constructor as a keyword. A component given in `deps:` is then never resolved from the
container, so a spec does not need to know where each dependency comes from:

```ruby
class Welcome < NextStation::Operation
  include Deps["services.notifier"]
  depends clock: -> { Time }
end

Welcome.new(deps: { notifier: FakeNotifier.new, clock: FakeClock })
```

A name that nothing takes (usually a typo) raises `ArgumentError`, and so does a name given both in `deps:` and as a
constructor keyword. Do not declare the same name with `depends` and `Deps`: `deps:` would override only the
`depends` one.

## Logging and Monitoring

### Logging from steps

`publish_log(state, level, message, payload = {})` writes a line tagged with the operation and the current step:

```ruby
def persist(state)
  publish_log(state, :info, "User persisted successfully", user_id: state[:user_id])
  state
end
```

In development the lines are colored text:

```text
[I][2026-03-01 20:32:54][CreateUser/persist] -- User persisted successfully {:user_id=>1}
```

Anywhere else they are JSON, with the `trace_id` and `span_id` of the current span when OpenTelemetry is loaded
(see [OpenTelemetry](#opentelemetry)):

```json
{"level":"INFO","time":"2026-03-01T20:32:54.123456","pid":92323,"origin":{"operation":"CreateUser","event":"log.custom","step_name":"persist"},"message":"User persisted successfully","payload":{"user_id":1}}
```

NextStation also logs when operations start and stop, retries at `:warn`, and every step at `:debug`. The params,
the state and the result are never written. See [Configuration](#configuration) to change the logger, the format
or the level.

### Lifecycle events

Every operation publishes events through `dry-monitor`, for metrics or your own instrumentation:

```ruby
NextStation.config.monitor.subscribe("operation.stop") do |event|
  StatsD.timing("operation.#{event[:operation]}", event[:duration])
end
```

| Event | When | Payload, besides `operation` |
|---|---|---|
| `operation.start` | before the first step | `params`, `context` |
| `operation.stop` | with a result, `Success` or `Failure` | `duration`, `result`, `state`, `exception` (from `rescue_from`) |
| `operation.error` | an unexpected exception is about to propagate (no `operation.stop`) | `duration`, `error`, `state`, `already_reported` (raised in a nested operation that published it first) |
| `step.start` | before each attempt of a step | `step`, `state`, `attempt` |
| `step.stop` | after a step | `step`, `state`, `attempt`, `duration`, `error` (if any) |
| `step.retry` | before retrying a step | `step`, `state`, `attempt`, `duration`, `error` (if any) |
| `log.custom` | `publish_log` | `level`, `message`, `step_name`, `payload` |

The `operation.*` and `log.custom` events also carry `call_id`, `parent_call_id` (nil at the top), `root_call_id`
and `depth` (0 at the top), to link a nested call to the one that made it. JSON log lines include `call_id` and
`parent_call_id` in `origin`.

### OpenTelemetry

NextStation never requires OpenTelemetry, and the order in which the gems load does not matter: it looks for the
`opentelemetry-api` gem when it logs or traces.

- **Log correlation**, always on: JSON lines carry the `trace_id` and `span_id` of the current span (a request, a
  job), and console lines a short `trace=... span=...`. Outside a span there are none; `call_id` and
  `root_call_id` still link the lines of a call.
- **Spans**, with `config.tracing = true`: a span per operation (named after the class) and a span per attempt
  of each step (`CreateUser/persist`). A nested operation's span is a child of the step that called it, so the
  trace shows which step was slow. Log lines then carry the span of their step.

```text
request                              (the app's span)
└─ SyncUser
   └─ SyncUser/fetch_remote_data
      └─ FetchRemoteProfile
         └─ FetchRemoteProfile/fetch
```

| Span attribute | On |
|---|---|
| `next_station.operation` | operation and step spans |
| `next_station.call_id`, `next_station.depth` | operation spans |
| `next_station.step`, `next_station.step.attempt` | step spans |
| `next_station.error.type` | spans that ended in a `Failure` |

A `Failure` sets the status to error, with the error type as description, and records no exception. An
unexpected exception is recorded (`record_exception`) on every span it crosses, as is the exception a
`rescue_from` turned into a `Failure`. A retried attempt ends with a `next_station.retry` event and its exception,
and without an error status; the retry delay falls between the two attempt spans.

The spans belong to the `next_station` tracer, so the app's SDK setup decides where they go:

```ruby
require 'opentelemetry/sdk'

OpenTelemetry::SDK.configure { |c| c.service_name = 'billing' }
NextStation.configure { |config| config.tracing = true }
```

## Plugins

Plugins add hooks, DSL blocks, state helpers and errors to the operations that enable them:

```ruby
class Checkout < NextStation::Operation
  plugin :timing

  process do
    timed :payment do
      step :capture_payment
    end
  end
end
```

See the [Plugin System Guide](PLUGIN_SYSTEM_GUIDE.md) to write one.

## Result Value and Shape

### `result_at`

The value of a `Success` is `state[:result]`, or the key named with `result_at`:

```ruby
class FindUser < NextStation::Operation
  process { step :find }

  result_at :user

  def find(state)
    state[:user] = User.find(state.params[:id])
    state
  end
end
```

If the key is missing when the steps end, the operation raises `NextStation::MissingResultKeyError`.

### `result_schema`

`result_schema` declares the shape of the value with dry-struct, as a block or a `Dry::Struct` class (not both:
that raises `NextStation::DoubleResultSchemaError`). All dry-types are available as `NextStation::Types`:
`String`, `Integer`, `Float`, `Decimal`, `Bool`, `Date`, `Time`, `DateTime`, `Symbol`, `Hash`, `Array.of(type)`..., in their
strict form, which checks the value and does not convert it. The gem adds its own, such as `Email`; they are
in `lib/next_station/types.rb`. Use `.optional` for a value that may be `nil` and `attribute?` for a key that may be missing.

```ruby
class CreateUser < NextStation::Operation
  result_at :user_data

  result_schema do
    attribute :id, NextStation::Types::Integer
    attribute :email, NextStation::Types::String
    attribute :address do
      attribute :city, NextStation::Types::String
    end
  end

  # ... steps that set state[:user_data]
end

result = CreateUser.new.call(params)
result.success? # => true
result.value    # => #<CreateUser::ResultSchema id=1 email="john@example.com" ...>
```

The schema is applied lazily, when `value` is read; a value that does not match raises
`NextStation::ResultShapeError`. A schema is enforced as soon as it is declared; `disable_result_schema` returns the
raw value, and `enforce_result_schema` turns it back on (with no schema in the class or its ancestors, reading
`value` then raises `NextStation::Error`).

## Configuration

```ruby
NextStation.configure do |config|
  config.environment = 'production'        # default: RAILS_ENV, RACK_ENV, APP_ENV or RUBY_ENV, else development
  config.logger = NextStation::Logging.build_logger($stderr) # default: bare lines on STDOUT; Rails.logger with Rails
  config.log_formatter = nil               # nil: Console in development, Json anywhere else
  config.logging_level = :info             # :debug also logs every step
  config.logging_enabled = true            # false: no built-in logging subscribers
  config.monitor = MyMonitor.new           # default: a Dry::Monitor::Notifications
  config.transaction_adapter = nil         # see Transactions; set by the Railtie with ActiveRecord
  config.default_locale = nil              # nil: :en, or I18n.default_locale with I18n
  config.missing_translation = :fallback   # or :raise
  config.i18n = false                      # turned on by the Railtie
  config.tracing = false                   # true: OpenTelemetry spans for operations and steps
  config.structured_logging = false        # true: message plus keywords for the logger; turned on with Hanami
  config.warn_dropped_params = nil         # nil: in development and test; true or false: in every environment
  config.ignored_dropped_params += [:ref]  # params that warning leaves out, on top of the usual ones
end
```

The logger keeps its own formatter, so any logger works: NextStation hands it finished lines. A logger whose
formatter is a NextStation formatter (the 0.x setup) still works.

With `config.structured_logging`, NextStation hands the logger a message and keywords instead, for loggers that
take them (dry-logger, Hanami's logger, SemanticLogger): `logger.info('completed operation: ...', operation:,
event:, step_name:, call_id:, payload: { ... })`, plus `trace_id` and `span_id` within a span. The params are never
among them, `log_formatter` is not used, and the logger formats and filters the fields.

The environment is development for `development` and `dev`, and production-like for `production`, `prod` and
`prd`. Both lists, and the variables that are read, can be changed:

```ruby
NextStation.config.environment.production_names << 'staging'
```

## Testing with RSpec

NextStation ships matchers and fake operations for RSpec. They are opt in, so the gem does not depend on RSpec; the
install generators of [Rails](#generators) and [Hanami](#generators-1) add this line when they find RSpec:

```ruby
# spec/spec_helper.rb (or spec/rails_helper.rb)
require "next_station/rspec"
```

### Matchers

```ruby
expect(result).to be_successful_operation
expect(result).to be_successful_operation.with(include(id: 1))
expect(result).to be_failed_operation(:email_taken)
expect(result).to be_failed_operation(:validation).with_details(email: ["is missing"])
expect(result).to be_failed_operation(:not_found).with_message(/not found/)

expect { result }.to publish_log(:info, /created/).with_payload(include(user_id: 1)).in_step(:create_user)
```

`with`, `with_message`, `with_details` and `with_payload` take a value, a Regexp or any matcher. When one fails, it
says what the result was: the error type, message and details of a failure, or the value of a success. The names
carry `operation` so they never clash with dry-monads' `be_success` and `be_failure`, which Hanami apps load too.
Without `with`, `be_successful_operation` does not read the value, so it passes even if the value does not match the
`result_schema`.
`publish_log` collects the logs of its block in the current thread, without touching the logger.

### Fake operations

To test an operation without running the ones it calls, inject a fake where the real one would go: `deps:` covers
both `depends` and Hanami's `Deps` (see [Dependency Injection](#dependency-injection)).

```ruby
class Users::Register < NextStation::Operation
  depends create_user: Users::CreateUser

  def register(state)
    call_operation(state, dependency(:create_user), with_params: { email: state.params[:email] },
                                                    store_result_in_key: :user)
  end
end

create_user = fake_operation(Users::CreateUser).failing(:email_taken, msg_keys: { email: "a@b.c" })

result = Users::Register.call({ email: "a@b.c" }, deps: { create_user: create_user })

expect(result).to be_failed_operation(:email_taken)
expect(create_user).to have_been_called_with(email: "a@b.c")
```

A fake is checked against the operation it replaces, as `instance_double` is against a class, so the test breaks
when the real operation changes:

- `failing(type, msg_keys:, details:)` accepts only an error type the real operation declares, and builds its message
  from that definition (in the locale of the call, with its i18n). A message missing keys raises.
- `succeeding(value)` checks the value against the real `result_schema`, if any.
- `raising(exception, message)` raises, as an operation does with an exception nobody rescued.
- A fake called before it was given an answer raises `NotConfiguredError`.

`have_been_called` (with `once` or `times(n)`), `have_been_called_with(params)` and `calls` (each call's params and
context) tell how it was called; calls are recorded under a lock, so threads can share a fake.

When the code names the class itself (`call_operation(state, Users::CreateUser)`, `Users::CreateUser.call`),
`stub_operation(Users::CreateUser)` makes its `.new` return a fake during the example, through rspec-mocks. Injecting
a fake is preferable: it replaces only the use you inject it into.

### Missing error messages

`NextStation::Testing::MissingMessages` lists the errors with no text: a type given to `error!` that no `errors` block
declares, and a declared type without a message, inline or in the i18n files, in one of the locales. Load the app first:

```ruby
# spec/error_messages_spec.rb
require 'spec_helper'

RSpec.describe 'Error messages' do
  before(:all) { Hanami.app.boot } # Rails: Rails.application.eager_load!

  it 'has a text for every error' do
    expect(NextStation::Testing::MissingMessages.call(locales: %i[en es])).to be_empty
  end
end
```

Without `locales:` it asks for the default locale of each operation. It reads the `error!` calls from the source of the
operation's methods, so a type held in a variable is not seen. `require 'next_station/testing/missing_messages'` loads it
without RSpec, for a rake task.

## Rails

NextStation does not depend on Rails. When Rails is loaded before the gem (the usual case with `Bundler.require`), a
Railtie:

- logs through `Rails.logger`, keeping its formatter and tags (`[request_id]` and so on);
- takes the environment from `Rails.env`;
- re-publishes every event through `ActiveSupport::Notifications` (`operation_start.next_station`,
  `operation_stop.next_station`, and so on), with `config.filter_parameters` applied to the `:params` of the payload,
  so APMs and error trackers see operations;
- runs `transaction` blocks and `after_commit` callbacks with ActiveRecord, when the app uses it;
- uses Rails I18n (see [I18n](#i18n)).

Each one can be turned off in `config/application.rb` or an environment file (`config/initializers` is too late for
these options; `NextStation.configure` there runs after the Railtie and wins):

```ruby
config.next_station.rails_logger = false                 # keep NextStation's own logger
config.next_station.active_support_notifications = false # do not re-publish events
config.next_station.active_record_transactions = false   # set config.transaction_adapter yourself
config.next_station.i18n = false                         # ignore I18n; pass context[:locale] yourself
config.next_station.tracing = true                       # OpenTelemetry spans for operations and steps
```

Outside Rails, the ActiveSupport bridge works on its own (only `:params` is filtered):

```ruby
require 'next_station/active_support_notifications'
NextStation::ActiveSupportNotifications.subscribe(filter: [:password])
```

### Generators

```bash
bin/rails generate next_station:install
```

It creates `app/operations/application_operation.rb` (the parent of the app's operations, for shared plugins,
dependencies and errors), `config/initializers/next_station.rb`, enables the [RuboCop](#rubocop) cops in
`.rubocop.yml` when the app has one (`--skip-rubocop` leaves it alone), and requires the
[RSpec helpers](#testing-with-rspec) in `spec/rails_helper.rb`, after `rspec/rails`, when the app has one
(`--skip-rspec` leaves it alone).

```bash
bin/rails generate next_station:operation Users::CreateUser email:string age:integer --steps find_account create_user
```

It creates `app/operations/users/create_user.rb`, in the order the cops expect, and its spec
(`spec/operations/...`, with the [matchers](#matchers)) or Minitest test (`test/operations/...`), following the app's
test framework:

```ruby
module Users
  # Describe here the business process this operation runs.
  class CreateUser < ApplicationOperation
    validate_with do
      params do
        required(:email).filled(:string)
        required(:age).filled(:integer)
      end
    end

    errors do
      # error_type :not_found do
      #   message en: 'Nothing found for %{id}'
      # end
    end

    process do
      step :validation
      step :find_account
      step :create_user
    end

    def find_account(state)
      # Read state.params, keep what the next steps need in state[...], or stop with error!(type: ...).
      state
    end

    def create_user(state)
      # Read state.params, stop with error!(type: ...) or log with publish_log(state, :info, '...').
      state[:result] = nil # the value of the Success
      state
    end
  end
end
```

- Params (`name:type`) become the contract and the `:validation` step. Types: `string`, `text`, `integer`, `float`,
  `decimal`, `boolean`, `date`, `datetime`, `time`, `array`, `hash` (`string` when left out). Without params there
  is no contract.
- Steps default to one named after the operation. Names that would replace a method of the operation (`call`,
  `send`, `validation`...) are refused.
- `--transaction` puts the steps (not the validation) in a `transaction` block; `--parent` sets the parent class
  (default: `ApplicationOperation` when it exists); `--test-framework rspec|test_unit` and `--skip-test` choose the
  test file.
- The test checks that each param is required. Add the rest of the contract yourself: predicates, optional params and
  rules.

### Controllers

`NextStation::Controller` renders results from a controller. The Railtie loads it; include it where you want it:

```ruby
class UsersController < ApplicationController
  include NextStation::Controller

  # Error types to HTTP statuses. Subclasses inherit them and can add more.
  error_status email_taken: :conflict, not_found: :not_found
  # Types without a mapping (and :validation) answer 422. Change it with:
  # default_error_status :bad_request

  def create
    render_result Users::CreateUser.new.call(user_params), status: :created
  end

  def show
    # The block serializes the value before rendering it.
    render_result(Users::FindUser.new.call(id: params[:id])) { |user| UserSerializer.new(user).as_json }
  end
end
```

- A `Success` renders its value as JSON with `status` (`:ok` by default), or only the status when the value is nil.
- A `Failure` renders `{ "error": { "type", "message", "details", "help_url" } }` with the status mapped to its type
  (`help_url` only when there is one). `msg_keys` are never rendered: they may carry params.
- Override the private `render_success(value, status)`, `render_failure(error)` or `error_body(error)` to change the
  format (JSON:API errors, for instance). `error_status_for(error)` gives the mapped status.
- Every helper is private, so none of them becomes a routable action.

The concern also brings `Success` and `Failure` into the controller's constant lookup:

```ruby
def create
  case Users::CreateUser.new.call(user_params)
  in Success(value:)
    redirect_to user_path(value[:id])
  in Failure(type: :validation, details:)
    render :new, locals: { errors: details }, status: :unprocessable_content
  in Failure(error:)
    render_failure(error)
  end
end
```

If the controller also includes a module with its own `Success` and `Failure` (such as `Dry::Monads[:result]`), the
one included last wins; use `NextStation::Result::Success` there.

### Params

```ruby
# Strong parameters, as usual.
Users::CreateUser.new.call(params.require(:user).permit(:email, :password))

# The contract as the allow list, as in Hanami: it drops every key it does not declare.
Users::CreateUser.new.call(params.require(:user).to_unsafe_h)
```

Use `to_unsafe_h` only with operations that validate with a contract, and read `state.params` only after
`step :validation`: before it, the params still hold every key the client sent.

## Hanami

NextStation does not depend on Hanami. With Hanami 3 it configures each operation for the slice it lives in, as
Hanami does with its own operations, actions and views, and offers `NextStation::Action` for the actions.

Hanami does not require every gem in the Gemfile, so require NextStation in `config/app.rb`, after Hanami (the
[install command](#generators-1) does it for you):

```ruby
require "hanami"
require "next_station"
```

Operations go in `app/operations/` (or a slice's) and inherit from `NextStation::Operation` (or a base class of
yours, such as the one the install command writes), not from the generated `app/operation.rb`, which is
dry-operation's. Hanami registers them, so actions get them with
`Deps["operations.users.create_user"]`; they are frozen and keep no state, so the instance an action receives serves
all its requests.

### Slices

An operation (or a `NextStation::Errors` class) is configured for its slice when it is first subclassed in the
slice's namespace; a subclass in the same slice inherits that configuration:

- **I18n** (when the i18n gem is bundled): the slice's `"i18n"` component gives the locale of a call that gives none
  (set it per request with `i18n.with_locale(locale) { ... }`), and error messages can live in the slice's
  `config/i18n`, under the same keys as in Rails (see [I18n](#i18n)). An error type may then declare no message at
  all. So can validation messages, under `next_station_validations`: they override the gem's English and Spanish
  texts and can add languages, for the contracts of `validate_with do ... end` and the `NextStation::Contract`
  classes defined in the slice. A slice reads its own files and the app's `config/i18n/shared`, as Hanami does.
- **Dependencies**: `include Deps[...]` works next to `depends`, and `deps:` overrides both (see
  [Dependency Injection](#dependency-injection)). Operations under `app/operations` are components too, so an action
  can inject one with `Deps`; it is frozen, so the same instance serves every request.
- **Transactions** (when hanami-db is bundled): `transaction` blocks and `after_commit` callbacks run on the slice's
  `"db.gateway"` with `NextStation::Transactions::SequelAdapter`. In a slice without a database, `transaction`
  raises `NextStation::TransactionError` and `after_commit` runs at once.

```yaml
# slices/admin/config/i18n/es.yml
es:
  next_station:
    errors:
      admin/operations/ban_user:
        banned: "La cuenta %{email} está bloqueada"
  next_station_validations:
    errors:
      filled?: "no puede quedar vacío"   # overrides the gem's Spanish message in this slice
```

Validation message files are read when the contract is defined, so a change needs a restart (Hanami's reloader
restarts the process). Only YAML and JSON files are read for them, not a custom i18n backend.

The first operation also sets what is global to the app, unless `NextStation.configure` set it first: the
environment comes from `Hanami.env`, and NextStation logs through the app's `"logger"` with
[structured logging](#configuration), so Hanami formats the fields and its `config.logger.filters` apply to them.

Each part can be turned off in `config/app.rb`, before the operations load:

```ruby
NextStation::HanamiExtension.config.logger = false       # keep NextStation's own logger
NextStation::HanamiExtension.config.i18n = false         # ignore the slice i18n; pass context[:locale] yourself
NextStation::HanamiExtension.config.transactions = false # set transaction_adapter yourself
```

### Generators

The `hanami` CLI loads the gems of the Gemfile's `:cli` group, so add NextStation to it to get its commands:

```ruby
gem "next_station", group: [:default, :cli]
```

```bash
bundle exec hanami next_station install
```

It requires NextStation in `config/app.rb`, writes `app/next_station_operation.rb` (`Bookshelf::NextStationOperation`,
the parent of the app's operations; Hanami's `app/operation.rb` is left to dry-operation), includes
`NextStation::Action` in `app/action.rb` below `Dry::Monads[:result]`, and enables the [RuboCop](#rubocop) cops in
`.rubocop.yml`. With RSpec (a `spec/spec_helper.rb`), it writes `spec/support/next_station.rb`, which requires the
[RSpec helpers](#testing-with-rspec) and which hanami-rspec's helper loads. It also writes a skill and a
note in `AGENTS.md` for [coding agents](#coding-agents). Running it again changes nothing;
`--skip-action`, `--skip-rubocop`, `--skip-rspec` and `--skip-agents` leave those files alone, and
`--slice=admin` writes only `slices/admin/next_station_operation.rb` (`Admin::NextStationOperation`, under the app's).

```bash
bundle exec hanami next_station operation operations.users.create_user email:string age:integer \
  --steps=find_account,create_user
```

As `hanami generate operation`, the key is relative to `app/` (or the slice, with `--slice=admin`). It creates
`app/operations/users/create_user.rb` (`Bookshelf::Operations::Users::CreateUser`, in the order the cops expect, under
the slice's or the app's `NextStationOperation`) and its spec, `spec/operations/users/create_user_spec.rb`
(`spec/slices/admin/...` for a slice), as hanami-rspec lays them out, with the [matchers](#matchers). Params, `--steps` and `--transaction` work as in
the [Rails generator](#generators); `--parent` picks another parent class, `--skip-tests` skips the spec and
`--force` overwrites existing files.

### Coding agents

`hanami next_station install` teaches NextStation to the coding agents that work in the app:

- a **skill**, `.agents/skills/next-station/`, with the file structure, the generators, the rules of an operation and
  examples of contracts, errors, actions, repos and specs. OpenCode, Codex, Cursor, Gemini CLI and GitHub Copilot read
  that directory;
- a **note** in `AGENTS.md`, which agents always read, that tells the operations of NextStation from the ones of
  dry-operation, and reminds to update them when a column is added. `CLAUDE.md` and `GEMINI.md` get it too when the app
  has them, unless they import `@AGENTS.md`. It goes between `next_station` comments, and the rest of the file is left
  as it is.

Claude Code does not read `.agents/skills`, so it gets its own copy in `.claude/skills/next-station/` when the app has
`.claude` or `CLAUDE.md`, or when you ask for it:

```bash
bundle exec hanami next_station install --agents=claude
```

Commit them with the app. Running the command again keeps the files that exist; `--update-agents` overwrites them, and
`--skip-agents` writes none.

They follow the gem: after a `bundle update next_station`, the next `hanami` command you run writes the new version of
the skill, and says so. It happens in development only, never in CI or with another `HANAMI_ENV`
(or an `--env` option), and it leaves alone what you edited or deleted: for an edited skill it prints a
notice, once per version. The version and the checksums that tell the edits are in `.agents/next-station.json`; commit
it too, and set its `auto_update` to `false` to turn this off.

### Actions

`NextStation::Action` renders results from a Hanami action. It is loaded on first use, so include it where you want
it, usually in the base action of the app or a slice. The base action Hanami generates includes
`Dry::Monads[:result]`, whose `Success` and `Failure` do not match NextStation results: replace that line, or keep it
above `include NextStation::Action` (the module included last wins).

```ruby
# app/action.rb
module Bookshelf
  class Action < Hanami::Action
    include NextStation::Action # instead of Dry::Monads[:result]

    # Error types to HTTP statuses. Subclasses inherit them and can add more.
    error_status not_found: :not_found
    # Types without a mapping (and :validation) answer 422. Change it with:
    # default_error_status :bad_request
  end
end

# app/actions/users/create.rb
module Bookshelf
  module Actions
    module Users
      class Create < Bookshelf::Action
        include Deps["operations.users.create_user"]

        config.formats.accept :json # so Hanami parses JSON bodies into request.params
        error_status email_taken: :conflict

        def handle(request, response)
          render_result response, create_user.call(request.params[:user]), status: :created
        end
      end
    end
  end
end
```

Without `config.formats.accept :json`, Hanami ignores a JSON body in silence and the contract fails with `is missing`.

Hanami builds each action once and shares it between requests, so the helpers keep nothing in the action: they take
the `response` of `#handle` as their first argument. Otherwise they work as in Rails:

- A `Success` renders its value as JSON with `status` (`:ok` by default), or only the status when the value is nil.
  A value that converts to a Hash (`to_hash`, as a Dry::Struct does) is rendered as that Hash; the block serializes
  anything else: `render_result(response, result) { |user| UserSerializer.new(user).to_h }`.
- A `Failure` renders `{ "error": { "type", "message", "details", "help_url" } }` with the status mapped to its type.
  `msg_keys` are never rendered: they may carry params.
- Statuses are Hanami's (`Hanami::Http::Status`), so `:unprocessable_entity` and `:unprocessable_content` both mean
  422. An unknown one raises `ArgumentError` when the class is defined.
- Override the private `render_success(response, value, status)`, `render_failure(response, error)` or
  `error_body(error)` to change the format (a view for HTML, JSON:API errors). `error_status_for(error)` gives the
  mapped status.

The module also brings `Success` and `Failure` into the action's constant lookup:

```ruby
def handle(request, response)
  case create_user.call(request.params[:user])
  in Success(value:)
    response.redirect_to "/users/#{value[:id]}"
  in Failure(type: :validation, details:)
    response.status = :unprocessable_content
    response.render view, errors: details
  in Failure(error:)
    render_failure(response, error)
  end
end
```

Let the operation's contract validate the params: it drops every key it does not declare, so the action needs no
`params` block of its own.

## RuboCop

The gem ships optional cops for operations. RuboCop is not a dependency of the gem, and
`require 'next_station'` never loads them. Enable them in `.rubocop.yml` (RuboCop 1.72 or newer):

```yaml
plugins:
  - next_station:
      require_path: rubocop/next_station
```

`NextStation/OperationLayout` keeps the class level DSL in one order, so every operation reads the same way:

1. `plugin`
2. `depends`
3. `validate_with`, `force_validation!`, `skip_validation!`
4. `errors`
5. `rescue_from`
6. `process` (and class level `step`, `branch`)
7. `after_commit`
8. `result_at`, `result_schema`, `enforce_result_schema`, `disable_result_schema`

It leaves calls it does not know (`include`, a plugin's own macros) where they are. `rubocop -a` sorts the
macros, moving the comment lines right above each one with it.

`NextStation/RedefinedOperationMacro` flags a second `process`, `validate_with`, `result_at` or `result_schema`,
which would replace the first one, and class level `step` or `branch` next to a `process` block.

`NextStation/PublishLog` flags `puts`, `p`, `pp`, `print`, `warn`, writes to `$stdout` or `$stderr`, and
`Rails.logger` or `logger` calls (`info`, `warn`, ...) in the instance methods of an operation: `publish_log` tags
the line with the operation, the step and the call id, and follows `logging_enabled` and `logging_level`.
`rubocop -A` rewrites a logger call with one message when the method receives the state first:

```ruby
Rails.logger.info("User #{state[:user].id} persisted")
# becomes
publish_log(state, :info, "User #{state[:user].id} persisted")
```

`NextStation/HardcodedDependency` flags what an operation uses by name inside its methods, where a spec cannot replace it:

```ruby
def welcome(state)
  Mailer.new.welcome(state[:user])             # flagged, and so is Users::FindUser.call(...)
  Hanami.app["mailers.welcome"].deliver        # flagged: use Deps
  dependency(:mailer).welcome(state[:user])    # declared with depends mailer: -> { Mailer.new }
  state
end
```

It goes by the names, so it flags `new` and `call` on any constant except Ruby's own classes, errors, constants defined in the
operation, anything under `Results`, `Structs` or `Types`, and the models in `app/models`. Other class methods, such as
`User.find`, are accepted. Adjust it to your app:

```yaml
NextStation/HardcodedDependency:
  AllowedClasses:       # value objects; also Money::Bank and Billing::Money
    - Money
  ForbiddenReceivers:   # flags any method, as Stripe::Charge.create
    - Stripe
  ModelDirectories:     # relative to the .rubocop.yml
    - app/models
```

To adopt it little by little, `rubocop --auto-gen-config` lists the files that have offenses in `.rubocop_todo.yml`.

The plugin also sets `AllowedMethods: [message]` for `Style/FormatStringToken`, which would flag the `%{key}` of the
messages in `errors`. If your app sets `AllowedMethods` for that cop, include `message` in your list.

`NextStation/ReservedStepName` flags a `step` named like a method of `NextStation::Operation` (`call`, `error!`,
`publish_log`, `format`...), with the same names the generators refuse. `step :validation` alone is the built-in step
and is accepted; it is flagged when the class also defines `def validation` without calling `super`, which replaces it.
The gem does not check these names when a class loads, so without the cop the mistake shows up only when it runs.

`NextStation/NoCallMethod` flags a `def call` in an operation, unless it wraps the original with `super`.

`NextStation/UndefinedStep` flags a `step :x` without `def x`, and a private method that takes `state` and returns it
but that nothing runs. It only checks the direct subclasses of a base class, and skips the ones that get methods from
elsewhere (`plugin`, `include` other than `Deps`, names built at runtime). List the steps your base class defines:

```yaml
NextStation/UndefinedStep:
  AllowedSteps:
    - authorize
```

`NextStation/OperationBaseClass` flags the classes of `app/operations` and `slices/*/operations` that inherit from
`Dry::Operation`, from another `Operation` class (`Bookshelf::Operation`, `NextStation::Operation`, `BaseOperation`), or
from nothing while defining `call` or steps. A subclass of another operation, such as `CreateAdmin < CreateUser`, is
accepted. `rubocop -A` replaces the parent with the class of `slices/NAME/next_station_operation.rb`,
`app/next_station_operation.rb` or `app/operations/application_operation.rb`, when only one applies; it does not rewrite
the steps of dry-operation. It is off by default; `hanami next_station install` enables it:

```yaml
NextStation/OperationBaseClass:
  Enabled: true
  AllowedBaseClasses:   # replaces the default list
    - NextStationOperation
    - ApplicationOperation
    - BaseOperation
```

`NextStation/DryOperationParent` is for Hanami apps, where dry-operation has a similar name: it flags operations in
`app/` and `slices/` that inherit from `Dry::Operation` or from the app's own `Operation` (`Bookshelf::Operation`). It is
off by default; `hanami next_station install` enables it. In the operation directories, `OperationBaseClass` reports
these instead. Turn both off in an app that uses both gems:

```yaml
NextStation/DryOperationParent:
  Enabled: false
NextStation/OperationBaseClass:
  Enabled: false
```

The cops that look for operations by their parent (all but `DryOperationParent` and `OperationBaseClass`) check:

- the subclasses of `NextStation::Operation`, `ApplicationOperation` and `NextStationOperation`. A base class listed
  without a namespace matches in any, so `Bookshelf::NextStationOperation` and `Admin::NextStationOperation` count;
- a subclass of any other class that declares steps itself (`process`, `step`, `branch`), such as `CreateAdmin < CreateUser`.

RuboCop reads one file at a time, so a subclass of another operation that only overrides methods is not checked. Add its
parent to check it, add your own base classes, or change the order. Your list replaces the default one:

```yaml
NextStation/OperationLayout:
  BaseClasses:
    - NextStation::Operation
    - ApplicationOperation
    - NextStationOperation
    - Billing::BaseOperation
  ExpectedOrder:
    - plugins
    - dependencies
    - validation
    - errors
    - rescues
    - process
    - callbacks
    - result

NextStation/RedefinedOperationMacro:
  BaseClasses:
    - NextStation::Operation
    - ApplicationOperation
    - NextStationOperation
    - Billing::BaseOperation

NextStation/PublishLog:
  BaseClasses:
    - NextStation::Operation
    - ApplicationOperation
    - NextStationOperation
    - Billing::BaseOperation
  Loggers:          # receivers whose level methods are flagged
    - Rails.logger
    - logger
    - AppLogger

NextStation/HardcodedDependency:
  BaseClasses:
    - NextStation::Operation
    - ApplicationOperation
    - NextStationOperation
    - Billing::BaseOperation
```

The groups, macros and flagged calls are in [config/rubocop.yml](config/rubocop.yml).

## License

MIT, see [LICENSE.txt](LICENSE.txt).
