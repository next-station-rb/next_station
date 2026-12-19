# NextStation

NextStation is a lightweight, flexible framework for building service objects (Operations) in Ruby. It provides a clean DSL to define business processes, manage state, and handle flow control.

## Index

- [Installation](#installation)
- [Getting Started](#getting-started)
- [Core Concepts](#core-concepts)
- [Flow Control](#flow-control)
- [Railway Pattern & Errors](#railway-pattern--errors)
- [Input Validation (dry-validation)](#input-validation-dry-validation)
- [Localization](#localization)
- [Logging and Monitoring](#logging-and-monitoring)
- [Transactions and after_commit](#transactions-and-after_commit)
- [Dependency Injection](#dependency-injection)
- [Nested Operations (Operation Composition)](#nested-operations-operation-composition)
- [Plugin System](#plugin-system)
- [Advanced Usage](#advanced-usage)
- [Rails](#rails)
- [License](#license)

## Installation

Add this line to your application's Gemfile:

```ruby
gem 'next_station'
```

And then execute:

    $ bundle install

Or install it yourself as:

    $ gem install next_station

## Getting Started

Define an operation by inheriting from `NextStation::Operation` and using the `process` block.
You can use `result_at` to specify which key from the state should be returned as the result value

```ruby
require 'next_station'

class UserOnboarding < NextStation::Operation
  # Define custom errors for this operation
  errors do
    error_type :invalid_email do
      # Error can be in multiple languages, using just English for now.
      message en: "Email is invalid. It must contain '@'."
    end
  end

  # Define the steps of the operation
  # this is the core of the Railway pattern
  # Steps are executed in the order they are defined
  process do
    step :validate_email
    step :send_welcome_email
    step :finalize_onboarding
  end
  # The state[:result] will contain the value of the operation in case of success
  result_at :result

  # Step 1: Validate email presence of "@"
  def validate_email(state)
    email = state.params[:email]
    unless email.to_s.include?("@")
      error!(type: :invalid_email) # here we invoke the custom error defined above
    end
    state
  end

  # Step 2: Send a welcome email
  def send_welcome_email(state)
    # We can invoke any external service, 
    # ... as a pro tip, we also support Dependency Injection as shown in the "advanced" section of the docs.
    email = EmailSender.send(state.params[:email])
    # We can also store the email ID in the state for later use.
    state[:email_id] = email.id

    # NextStation Also have a custom logger. Outputs to plaintext in Development and to JSON in Production.
    publish_log state, :info, "Welcome email sent"
    state
  end

  # Step 3: Finalize onboarding and set result
  def finalize_onboarding(state)
    # Creating the result when the operation is successful.
    # note that we can read the state[:email_id] from the previous step.
    # and the state.params from the initial input.
    state[:result] = { status: "onboarded", email: state.params[:email], message_id: state[:email_id] }
    state
  end
end

# Case 1: Successful Onboarding (Valid email), all 3 steps executed and the state[:result] set as value
operation = UserOnboarding.new.call(email: "alice@example.com")
operation.success? # => true
operation.value # => { status: "onboarded", email: "alice@example.com", message_id: 12345 }

# Case 2: Invalid Email Failure, step 1 fail and the error is:invalid_email is returned instead of a result
# no further steps are executed
operation = UserOnboarding.new.call(email: "bobexample.com")
operation.success? # => false
operation.failure? # => true
operation.error.type # => :invalid_email
operation.error.message # => "Email is invalid. It must contain '@'."
```

The operation return either a `Success` or `Failure` result.

* When success, the `.value` will contain the `state[:result]` of the operation.
* When failure, the `.error` will contain the error `type`, `message` and (optional) `details`.

## Core Concepts

### State

Every operation execution revolves around a `State` object. It holds:

- **params**: The initial input passed to `.call(params, context)`.
- **context**: Read-only configuration or dependencies (e.g., current_user, repository).
- **data**: A hash-like storage where steps can read and write data. By default, it contains a reference to `params` under the `:params` key.

Steps always receive the `state` as their only argument and MUST return it. If a step returns something else (or `nil`), a `NextStation::StepReturnValueError` will be raised.

Inside a step, you can access params and data using `state.params`:
```ruby

class ExampleOperation < NextStation::Operation
  # ...
  def step_1(state)
    # Access params (in this case, is mail@example.com)
    email = state.params[:email]
    state
  end

  # ...
end

op = ExampleOperation.new.call(email: "mail@example.com")
```

You can also add custom data to the state using `state[:key] = value`. This is useful for passing data between steps.

```ruby

class ExampleOperation < NextStation::Operation
  # ...
  def step_1(state)
    state[:user_id] = 123
    state
  end

  def step_2(state)
    # Access the user_id from the previous step
    user_id = state[:user_id]
    state
  end
end

```

### Operations are stateless

An operation instance holds only its dependencies, and it is frozen after `.new`. Everything that belongs to one
execution (params, context, step data, current step, attempt number) lives in the `State` created by `call` and
passed to each step. This means a single instance can be built once (for example registered in a DI container) and
called concurrently from many threads, and each call sees only its own `State`.

Because of that, never keep per-call data in instance variables: assigning one inside a step raises `FrozenError`.
Put it in the state instead (`state[:key] = value`).

### Result

Operations return a `NextStation::Result` object (either a `Success` or `Failure`) which provides:

- `success?`: Boolean indicating if the operation finished successfully.
- `failure?`: Boolean indicating if the operation failed or was halted.
- `value`: The data returned by the operation (for `Success`).
- `error`: A `Result::Error` object containing `type`, `message`, `help_url`, `details` and the `locale` of the
  message (`error.to_h` gives them as a Hash; `error.message(:en)` builds the message in another locale, see
  [Localization](#localization)).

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

A `Success` pattern that does not ask for `value` never builds it, so an enforced result schema
([Output Shapes](#output-shapes-dry-struct)) is only checked when the value is read.

### Input params

`call` takes a Hash. Anything else that responds to `to_h` (a Struct, permitted `ActionController::Parameters`) is
converted first, so contracts receive a Hash. Only `to_h` is used: unpermitted Rails params raise
`ActionController::UnfilteredParameters` before the operation starts. See [Controllers](#controllers) for the
choices with Rails.

## Flow Control

NextStation provides powerful tools to manage complex business logic.

### Step Skips

You can skip a step conditionally using `skip_if`:

```ruby
step :send_notification, skip_if: ->(state) { state.params[:do_not_contact] }
```

### Branching

Use `branch` to execute a group of steps only when a condition is met:

```ruby
branch ->(state) { state.params[:is_admin] } do
  step :grant_admin_privileges
  step :log_admin_action
end
```

Branches can be nested for complex flows.

### Resilience (Retry Logic)

Add resilience to flaky steps using `retry_if`, `attempts`, and `delay`:

```ruby
process do
  step :call_external_api,
       retry_if: ->(state, exception) { exception.is_a?(Timeout::Error) },
       attempts: 3,
       delay: 1
end
```

The `retry_if` lambda receives both the current `state` and the `exception` (if any). It should return `true` if the step should be retried.

You can also retry based on the state result even if no exception was raised:

```ruby
step :check_job_status,
     retry_if: ->(state, _exception) { state[:job_status] == "pending" },
     attempts: 5,
     delay: 2
```

Inside a step, you can check the current attempt number using `state.step_attempt`:

```ruby
def call_external_api(state)
  puts "Executing attempt number: #{state.step_attempt}"
  # ...
  state
end
```

## Railway Pattern & Errors

NextStation supports the Railway pattern, allowing you to explicitly handle success and failure paths using a structured error DSL.

### Defining Errors

Use the `errors` block to define possible error types:

```ruby
class CreateUser < NextStation::Operation
  errors do
    error_type :email_taken do
      message en: "Email %{email} is taken"
      message es: "El correo %{email} ya existe"
      help_url "http://example.com/support/email-taken"
    end
  end
end
```

### External Errors

You can also pass an existing `NextStation::Errors` class to `errors`.

```ruby

class MyExternalErrors < NextStation::Errors
  error_type :invalid_token do
    message en: "Invalid token"
    message es: "Token inválido"
  end
end

class GetUser < NextStation::Operation
  errors MyExternalErrors
  # ...
end
```

### Shared Errors

You can define shared error collections by inheriting from `NextStation::Errors`. This allows you to reuse common error
definitions across multiple operations.

```ruby

class MySharedErrors < NextStation::Errors
  error_type :not_found do
    message en: "Resource not found", es: "Recurso no encontrado"
  end

  error_type :unauthorized do
    message en: "You are not authorized to perform this action"
  end
end

class GetUser < NextStation::Operation
  # Pass the class directly to errors
  errors MySharedErrors

  # You can still add operation-specific errors or override shared ones
  errors do
    error_type :user_inactive do
      message en: "User is inactive"
    end

    error_type :not_found do
      message en: "User with ID %{id} not found"
    end
  end
end
```

### Halting Execution

Use `error!` within a step to stop the operation immediately and return a failure result:

```ruby
def check_email(state)
  if User.exists?(state.params[:email])
    error!(
      type: :email_taken, 
      msg_keys: { email: state.params[:email] }, 
      details: { timestamp: Time.now }
    )
  end
  state
end
```

### Unexpected Exceptions and `rescue_from`

A `Failure` is for errors you expect and declared (`error!`, validation). Any other exception raised by a step is a
bug, and NextStation does **not** turn it into a `Failure`: it propagates to the caller untouched, so it is never
mistaken for a business failure (it reaches your 500 page, your error tracker, or your job retry).
It is also published as an `operation.error` event and logged at `ERROR` level with its class, message and backtrace.

When an exception is something you do expect (a provider timeout, a unique constraint), declare it with
`rescue_from` and it becomes a regular, localized `Failure`. The template is filled with the operation's params:

```ruby
class ChargeInvoice < NextStation::Operation
  errors do
    error_type :upstream_timeout do
      message en: "The payment provider did not answer for invoice %{invoice_id}",
              es: "El proveedor de pagos no respondió para la factura %{invoice_id}"
    end
  end

  rescue_from Net::ReadTimeout, Net::OpenTimeout, as: :upstream_timeout

  # ...
end
```

- Subclasses match too (`rescue_from IOError` also covers `Errno::ECONNRESET`).
- A subclass of the operation wins over its parent, and the last `rescue_from` wins inside the same class.
- With `retry_if`, the step is retried first; only the exception that survives the last attempt is converted.
- The exception (class, message, backtrace) never travels inside the `Result`: its message often holds internals,
  such as SQL or hostnames, that must not reach a client. It goes to the logs instead: the `operation.stop` event
  carries it as `:exception`, and the built-in logger writes that line at `WARN` with the exception's class and message.
- If a template names a key that is not in the params (`%{email}` with no `:email`), the operation raises
  `NextStation::ErrorMessageError`, whose `cause` is the original exception, and publishes `operation.error`.
  The same holds for `error!` with missing `msg_keys`.
- `NextStation::Error` (the gem's own misuse errors, like a step that does not return the state) is never converted.

### Multi-language Support

Pass the locale in the context; the message is built in it:

```ruby
result = CreateUser.new.call({ email: "taken@example.com" }, { locale: :es })
result.error.message # => "El correo taken@example.com ya existe"
```

See [Localization](#localization) for the fallback rules, the default locale and I18n.

## Input Validation (dry-validation)

NextStation integrates with `dry-validation` to provide powerful input guarding and coercion.

### Defining a Contract

Use `validate_with` to define your validation rules. You can use a block to define the contract inline, or pass an
existing contract class.

#### Inline Contract

```ruby
class CreateUser < NextStation::Operation
  # Define the contract inline
  validate_with do
    params do
      required(:email).filled(:string, format?: /@/)
      required(:age).filled(:integer, gteq?: 18)
    end
  end

  process do
    step :validation # Explicitly run the validation
    step :persist
  end

  def persist(state)
    # state.params now contains COERCED values (e.g., age is an Integer)
    User.create!(state.params)
    state
  end
end
```

#### External Contract

You can also pass a contract class. Inherit from `NextStation::Contract` (a `Dry::Validation::Contract`) to get the
same translated messages as an inline contract; a class that inherits straight from `Dry::Validation::Contract`
keeps its own messages.

```ruby

class MyExternalContract < NextStation::Contract
  params do
    required(:token).filled(:string)
  end
end

class Authenticate < NextStation::Operation
  validate_with MyExternalContract

  process do
    step :validation
    step :authorize
  end

  def authorize(state)
    # state.params[:token] is available here
    state
  end
end
```

### The :validation Step

Validation is NOT automatic. You must explicitly add `step :validation` in your `process` block.

- **Failure**: If validation fails, the operation halts immediately and returns a `Result::Failure` with type
  `:validation`.
- **Details**: `result.error.details` contains the error hash from `dry-validation`, in the locale of the call.
- **Coercion**: On success, `state.params` is updated with the coerced and filtered values from the validation result.

### Customizing Validation Errors

You can override the default validation error message using the `errors` DSL:

```ruby

class UpdateProfile < NextStation::Operation
  errors do
    error_type :validation do
      message en: "The provided data is invalid: %{errors}",
              es: "Los datos son inválidos: %{errors}"
    end
  end

  validate_with do
    # ...
  end
  process { step :validation }
end
```

`%{errors}` is one readable line, such as `email must be filled; address.city is missing`. It is the only key a
validation message gets: the params are not available to it, so a message can never echo them (a password, for
instance) back to the client.

If no custom message is defined, NextStation uses a default message: "One or more parameters are invalid. See validation
details." (available in English and Spanish).

### Localization of validation messages

`result.error.details` comes in the locale of the call. NextStation ships the validation messages in English and
Spanish (`lib/next_station/config/errors.yml`); with I18n, an app can add languages or override them (see
[Localization](#localization)).

```ruby
result = UpdateProfile.new.call({ name: "" }, { locale: :es })
result.error.details # => { name: ["debe estar lleno"] }
```

### Validation Enforcement

By default, if you define `validate_with`, the validation is considered enabled.

- **force_validation!**: Ensures that `step :validation` is present in the `process` block. If missing, calling the
  operation will raise a `NextStation::ValidationError`.
- **skip_validation!**: Disables the validation check even if `step :validation` is present.

## Localization

Every message NextStation builds (error messages and validation details) is written in the **locale of the call**:

1. `context[:locale]`, as in `call(params, { locale: :es })`;
2. else `I18n.locale`, when `config.i18n` is on (always with Rails);
3. else `config.default_locale` (`:en` unless you change it; with I18n, `I18n.default_locale`).

Steps read it as `state.locale`, and nested operations inherit it.

### Fallbacks

For each message, NextStation tries the locale, then its parents (`:"es-MX"`, then `:es`). If none has it, the
default locale (and its parents) comes next, and `:en`, the language of the built-in messages, last.

To catch a missing translation instead of answering in another language, raise (handy in tests):

```ruby
NextStation.configure do |config|
  config.default_locale = :es          # set it before defining operations
  config.missing_translation = :raise  # :fallback (default) or :raise
end
```

With `:raise`, `NextStation::MissingTranslationError` is raised when neither the locale nor its parents have the
message. A regional locale whose language has it (`:"es-MX"` with `:es`) is not missing.

Every error type needs a message in the default locale, checked when the type is declared. With I18n the check waits
until the error is built, because its messages may live in the locale files.

### Messages in another locale

The message is built in the locale of the call; give a locale to build it in another one, for instance to log in
English what the client read in Spanish:

```ruby
error = CreateUser.new.call({ email: "taken@example.com" }, { locale: :es }).error
error.message      # => "El correo taken@example.com ya existe"
error.message(:en) # => "Email taken@example.com is taken"
error.locale       # => :es
```

Only the message changes: `details`, and `%{errors}` in a validation message, stay in the locale of the call.

### I18n

With `config.i18n = true` (the Railtie turns it on; `config.next_station.i18n = false` turns it off), NextStation
uses the i18n gem:

- `I18n.locale` is the locale of a call that gives none, so the `around_action` that sets it per request is enough.
- Error messages are looked up in the locale files too, before the `message` declared in the operation: first
  `next_station.errors.<operation>.<type>`, then `next_station.errors.<type>`. `<operation>` is the class name in
  snake case (`Users::CreateUser` gives `users/create_user`). An error type can then have no `message` at all.
- Validation messages come from `I18n.load_path`: the gem adds its file first, so the app's files override it, and
  the app can add languages.

```yaml
# config/locales/es.yml
es:
  next_station:
    errors:
      validation: "Revisa los datos enviados"     # every operation
      users/create_user:
        email_taken: "Ya existe una cuenta con %{email}"  # only Users::CreateUser
  next_station_validations:
    errors:
      filled?: "es obligatorio"                    # overrides the gem's Spanish message
```

Templates use `%{key}`, as I18n does, and NextStation fills them itself; a missing key raises
`NextStation::ErrorMessageError`. I18n's own fallbacks (`config.i18n.fallbacks`) are not used: the rules above
decide which locale comes next. Outside Rails, enable it before defining operations (and preferably before I18n
loads its files):

```ruby
NextStation.configure { |config| config.i18n = true }
```

## Logging and Monitoring

NextStation provides a built-in event system powered by `dry-monitor` to track operation lifecycle and user-defined
logs.

### Bult-in Logging

Inside your operation steps, you can use `publish_log(state, ...)` to broadcast custom events (the `state` is the
one the step received; it is how the log knows the current step). These are automatically routed to the
configured logger by default.

```ruby

class CreateUser < NextStation::Operation
  def persist(state)
    # ... logic ...
    publish_log(state, :info, "User persisted successfully", user_id: state[:user_id])
    state
  end
end
```

- The log will automatically include the fields `trace_id` and `span_id` if the OpenTelemetry SDK is detected,

NextStation features an environment-aware logging configuration that works out of the box.

- **In Development:** It defaults to the `Console` formatter, providing human-readable, colorized output to `STDOUT`.
  Example:

  ```Text
  [I][2026-03-01 20:32:54][CreateUser/persist] -- User persisted successfully {:user_id=>1}
  ```

- **In Production (or any other environment):** It defaults to the `Json` formatter, which is ideal for structured
  logging. Example:
    ```JSON
    {
     "level": "INFO",
      "time": "2026-03-01T20:32:54.123456",
      "pid": 92323,
      "origin": {
        "operation": "CreateUser",
        "event": "log.custom",
        "step_name": "persist"
      },
      "message": "User persisted successfully",
      "payload": {
        "user_id": 1
      }
     }
    ```

### Configuration

NextStation renders its own lines (`log_formatter`) and hands them, as Strings, to a logger you choose (`logger`).
The logger keeps its own formatter, so any logger works, `Rails.logger` included, and the params, the state and the
result are never written to it.

```ruby
NextStation.configure do |config|
  # Where the lines go. The default writes bare lines to STDOUT. With Rails, the Railtie uses Rails.logger.
  config.logger = NextStation::Logging.build_logger($stderr) # bare lines, one JSON object each in production

  # How the lines look. Nil (the default) picks Console in development and Json anywhere else.
  # config.log_formatter = NextStation::Logging::Formatter::Json.new

  # Set logging level (:debug, :info, :warn, :error, :fatal, :unknown).
  # :info (default): logs everything except debug level.
  # :warn: logs warn and above levels.
  # :debug: logs everything including individual step start/stop events.
  config.logging_level = :info
  
  # To disable default logging subscribers:
  # config.logging_enabled = false
  # config.monitor = MyCustomMonitor.new
end
```

A logger whose formatter is a NextStation formatter (the 0.x way: `logger.formatter = Formatter::Json.new`) still
works: it receives the entry as a Hash and formats it once.

### Lifecycle Events

NextStation automatically broadcasts events for every operation and step execution. You can subscribe to these events to
integrate with external monitoring tools (Datadog, Prometheus, etc.):

```ruby
NextStation.config.monitor.subscribe("operation.stop") do |event|
  puts "Operation #{event[:operation]} finished in #{event[:duration]}ms"
end

NextStation.config.monitor.subscribe("step.retry") do |event|
  puts "Step #{event[:step]} failed (attempt #{event[:attempt]}) with: #{event[:error].message}"
end
```

**Available Events:**

- `operation.start`: Triggered when an operation starts.
- `operation.stop`: Triggered when an operation finishes with a result (success or failure). Includes `duration` and `result`.
- `operation.error`: Triggered when an unexpected exception (not declared with `rescue_from`) is about to be raised
  again. Includes `duration`, `error` (the exception) and `state`. `operation.stop` is not published in that case.
  Custom monitors get it registered automatically.
- `step.start`: Triggered before a step starts.
- `step.stop`: Triggered after a step finishes. Includes `duration` and `state`.
- `step.retry`: Triggered when a step fails and is about to be retried.

## Transactions and after_commit

An operation owns its transaction: it decides which steps are atomic, and its caller does not have to know.

```ruby
class CreateUser < NextStation::Operation
  after_commit :enqueue_welcome_email

  process do
    step :validation
    transaction do
      step :create_user
      step :create_profile
    end
    step :build_response # runs only once the transaction committed
  end

  def enqueue_welcome_email(state)
    WelcomeEmailJob.perform_later(state[:user].id)
  end
end
```

Inside `transaction do ... end`:

- A `Failure` (`error!`, a failed nested operation) rolls back every write of the block, and the operation returns
  that `Failure`.
- An unexpected exception rolls back and propagates. One declared with `rescue_from` rolls back and then becomes
  a `Failure`.
- Do not stop a block with `raise ActiveRecord::Rollback`: ActiveRecord swallows it, and the remaining steps would be
  skipped silently. NextStation raises `NextStation::TransactionError` when it happens; use `error!` instead.
- A nested operation with its own `transaction` runs in a savepoint. If its `Failure` reaches the parent through
  `call_operation`, the parent fails too and everything is rolled back. If a step calls it directly and ignores the
  `Failure`, only the nested operation's writes are undone.

#### Steps after the block, or `after_commit`?

- **Steps after the block** run once the block committed and are part of the railway: they can still return a
  `Failure`. Use them for work that may fail and belongs to the result.
- **`after_commit` callbacks** run when the *outermost* transaction commits: the operation's own, a parent
  operation's when it runs nested, or one its caller opened (`ActiveRecord::Base.transaction do ... end` in a
  controller). They never run after a `Failure` or a rollback, and they run at once when there is no transaction.
  Use them for effects that cannot be undone: enqueue a job, send an email, call a webhook.

`after_commit` callbacks are not steps: the result is already returned when they run, so they cannot turn it into a
`Failure`. Each receives the final state. Keep them small (enqueue the job, do the work in it): an exception they
raise reaches whoever committed, and is reported as `operation.error` when it happens inside `call`.

Without `after_commit`, a job enqueued inside the block can still run after a rollback: in a Rails 8.0 app with
`load_defaults 8.0`, ActiveJob's `enqueue_after_transaction_commit` is off, and `perform_later` inside a block that
was rolled back still enqueued the job.

#### Adapter

The core does not know any database: `transaction` and `after_commit` go through `config.transaction_adapter`. With
Rails and ActiveRecord, the Railtie sets `NextStation::Transactions::ActiveRecordAdapter` (ActiveRecord 7.2 or newer
for `after_commit`). For a second database, or outside Rails:

```ruby
require 'next_station/transactions/active_record_adapter'

NextStation.configure do |config|
  config.transaction_adapter = NextStation::Transactions::ActiveRecordAdapter.new(-> { AnalyticsRecord })
end
```

Any object with `transaction { ... }` (nested calls isolated, rolled back when an exception leaves the block) and
`after_commit { ... }` (run after the outermost commit, at once outside a transaction) works, for Sequel or ROM for
instance. Using `transaction` with no adapter raises `NextStation::TransactionError`; `after_commit` without an adapter
runs right after a successful call.

## Dependency Injection

NextStation includes a lightweight Dependency Injection (DI) system to help you decouple your operations from their external dependencies.

### Declaring Dependencies

Use the `depends` method to declare dependencies and their defaults. Defaults can be static values or lambdas.
Lambdas are called once, when the operation is built with `.new` (not on every `call`), so the same instance can be
reused safely across requests and threads:

```ruby
class CreateUser < NextStation::Operation
  depends mailer: -> { Mailer.new },
          repository: UserRepository.new

  process do
    step :send_welcome_email
  end

  def send_welcome_email(state)
    # Access dependencies using the dependency() method
    dependency(:mailer).send_welcome(state.params[:email])
    state
  end
end
```

### Injecting Dependencies

You can override the default dependencies when instantiating the operation by passing the `deps:` keyword argument:

```ruby
# In your tests
mock_mailer = double("Mailer")
operation = CreateUser.new(deps: { mailer: mock_mailer })
operation.call(email: "test@example.com")
```

### Inheritance

Dependencies are inherited and can be overridden in subclasses:

```ruby
class BaseOp < NextStation::Operation
  depends logger: Logger.new
end

class MyOp < BaseOp
  depends logger: CustomLogger.new # Overrides parent dependency
end
```

## Nested Operations (Operation Composition)

Operations can invoke other operations using the `call_operation` helper. This maintains the Railway pattern, shares context (e.g., `current_user`, `locale`), and handles error propagation automatically.

```ruby
class SyncUser < NextStation::Operation
  depends remote_op: -> { RemoteOp.new }

  errors do
    error_type :provider_error do
      message en: "External Sync Failed: %{reason}"
    end
  end

  process do
    step :fetch_remote_data
    step :other_step
  end

  def fetch_remote_data(state)
    # 1. Automatically shares context (state.context)
    # 2. Dynamic params via Proc (or pass a Hash directly)
    # 3. Results stored in state[:remote_profile]
    # 4. If RemoteOp fails with :provider_error, this step halts and 
    #    the parent returns its own template for :provider_error.
    call_operation(
      state, 
      dependency(:remote_op), 
      with_params: ->(s) { { uid: s.params[:id] } },
      store_result_in_key: :remote_profile
    )
  end

  def other_step(state)
    state[:remote_profile] # Access the result from the child operation
    state
  end
end
```

### Error Propagation Rules

- **Mapped Error**: If the Parent Operation has a matching `error_type` defined, it "intercepts" the failure. The resulting error uses the Parent's message template but is populated with the Child's `msg_keys` and `details`.
- **Transparent Error**: If the Parent has NOT defined that error type, the child's `Error` object is propagated exactly as is (including its already resolved message).

The `call_operation` helper triggers the internal Halt mechanism, allowing parent step controls like `retry_if` to function as expected.

## Plugin System

NextStation features a modular **Plugin System** that allows extending core functionality without modifying the gem
itself.

### Using Plugins

Enable plugins using the `plugin` macro:

```ruby

class Checkout < NextStation::Operation
  plugin :timing # see PLUGIN_SYSTEM_GUIDE.md

  process do
    step :validate_inputs
    timed :payment do
      step :capture_payment
    end
  end
end
```

### Creating Plugins

You can create your own plugins to add lifecycle hooks, DSL methods, and state helpers.

For detailed information on how to design and build plugins, please refer to
the [Plugin System Guide](PLUGIN_SYSTEM_GUIDE.md).

## Advanced Usage

### Result Value and `result_at`

Operations return a value encapsulated in the `Result::Success` object. You have two ways to define what this value is:

#### 1. Default Result Key (`:result`)
If you don't specify anything, NextStation looks for the `:result` key in the state.

```ruby
class MyOperation < NextStation::Operation
  process do
    step :do_work
  end

  def do_work(state)
    state[:result] = { message: "All good!" }
    state
  end
end

result = MyOperation.new.call
result.value # => { message: "All good!" }
```

#### 2. Customizing with `result_at`
If you want to use a more descriptive key for your result, use `result_at`.

```ruby
class MyOperation < NextStation::Operation
  result_at :user_record

  process do
    step :find_user
  end

  def find_user(state)
    state[:user_record] = User.find(state.params[:id])
    state
  end
end

result = MyOperation.new.call
result.value # => <User instance>
```

> **Note:** If the expected key (either `:result` or the one defined by `result_at`) is missing from the state at the end of the operation, a `NextStation::Error` will be raised. This ensures that you explicitly define the output of your operations.

### Output Shapes (dry-struct)

You can enforce the structure of the success result using the `result_schema` DSL, which leverages the `dry-struct` gem.

```ruby
class CreateUser < NextStation::Operation
  result_at :user_data

  result_schema do
    attribute :id, NextStation::Types::Integer
    attribute :email, NextStation::Types::String
    attribute :address do
      attribute :city,   NextStation::Types::String
      attribute :street, NextStation::Types::String
    end
    attribute :metadata, NextStation::Types::Any
  end

  process do
    step :set_data
  end

  def set_data(state)
    state[:user_data] = {
      id: 1,
      email: "john@example.com",
      address: { city: "NYC", street: "Main St" },
      metadata: { foo: "bar" }
    }
    state
  end
end
```

#### Lazy Validation

The result schema is applied **lazily**. Validation and coercion only occur when you call `result.value`.

```ruby
op = CreateUser.new.call(params)
op.success? # => true (Operation finished without errors)

# Validation happens now:
op.value 
# => #<CreateUser::ResultSchema id=1 email="john@example.com" ...>

# If the data doesn't match the schema:
# => raises NextStation::ResultShapeError
```

#### External Schemas

You can also pass an existing `Dry::Struct` class to `result_schema`. This is useful for sharing schemas across multiple operations.

```ruby
class MySharedSchema < Dry::Struct
  attribute :id, NextStation::Types::Integer
end

class CreateUser < NextStation::Operation
  result_schema MySharedSchema
end
```

Note that `result_schema` accepts either a `Dry::Struct` class OR a block, but not both. Providing both will raise a `NextStation::DoubleSchemaError`.

#### Enabling/Disabling Enforcement

By default, enforcement is enabled if a `result_schema` is defined. You can explicitly control this behavior:

```ruby
class CreateUser < NextStation::Operation
  result_schema do
    # ...
  end

  # Force enforcement (default if schema is present)
  enforce_result_schema 

  # Disable enforcement (result.value will return the raw hash)
  disable_result_schema
end
```

> **Note:** If `enforce_result_schema` is enabled but no `result_schema` is defined (either in the class or its ancestors), calling `result.value` will raise a `NextStation::Error`.

#### Types

You can use all standard dry-types via `NextStation::Types`.

### Environment Configuration

NextStation's behavior can be environment-aware.

By default, it automatically detects the environment by checking for `RAILS_ENV`, `RACK_ENV`, `APP_ENV`, and `RUBY_ENV`.
It considers `development` and `dev` as development environments, and `production`, `prod`, `prd` as production-like.

### Simple Configuration

You can set the environment name directly:

```ruby
NextStation.configure do |config|
  config.environment = 'production'
  # or
  config.environment = ENV['MY_APP_ENV']
end
```

### Advanced Configuration

If you need to customize which names are considered "production" or "development", or which environment variables to
check, you can access the environment object properties:

```ruby
NextStation.configure do |config|
  # Consider 'staging' as a production-like environment
  config.environment.production_names << 'staging'
end
```

## Rails

NextStation does not depend on Rails. When Rails is loaded before the gem (the usual case with `Bundler.require`), a
Railtie is loaded too. It:

- logs through `Rails.logger`, keeping its formatter and its tags (`[request_id]` and so on);
- takes the environment from `Rails.env`;
- re-publishes every event through `ActiveSupport::Notifications` as `operation_start.next_station`,
  `operation_stop.next_station`, `operation_error.next_station`, `step_stop.next_station`, and so on, with
  `config.filter_parameters` applied to the `:params` of the payload, so APMs and error trackers see operations;
- runs `transaction` blocks and `after_commit` callbacks with ActiveRecord, when the app uses it;
- uses Rails I18n: `I18n.locale` picks the language, and `config/locales` can hold error and validation messages
  (see [I18n](#i18n)).

Each one can be turned off in `config/application.rb` (or an environment file; `config/initializers` is too late for
these options):

```ruby
config.next_station.rails_logger = false                 # keep NextStation's own logger
config.next_station.active_support_notifications = false # do not re-publish events
config.next_station.active_record_transactions = false   # set config.transaction_adapter yourself
config.next_station.i18n = false                         # ignore I18n; pass context[:locale] yourself
```

Anything set with `NextStation.configure` in `config/initializers` runs after the Railtie and wins.

Outside Rails, the bridge can be used on its own if ActiveSupport is installed:

```ruby
require 'next_station/active_support_notifications'
NextStation::ActiveSupportNotifications.subscribe(filter: [:password])
```

The payload carries the `state` and the `result` as they are: only `:params` is filtered.

### Controllers

`NextStation::Controller` renders results from a controller. The Railtie loads it; include it where you want it:

```ruby
class UsersController < ApplicationController
  include NextStation::Controller

  # Error types to HTTP statuses, declared once. Subclasses inherit them and can add more.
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
- A `Failure` renders `{ "error": { "type", "message", "details", "help_url" } }` with the status mapped to its
  type (`help_url` only when there is one). `msg_keys` are never rendered: they usually carry the params, passwords
  included.
- Override the private `render_success(value, status)`, `render_failure(error)` or `error_body(error)` to change
  the format (for example JSON:API errors). `error_status_for(error)` gives the mapped status.
- Every helper is private, so none of them becomes a routable action.

The concern also brings `Success` and `Failure` into the controller's constant lookup, for actions that need more
than `render_result`:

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

If the controller also includes a module that defines its own `Success`/`Failure` constants (such as
`Dry::Monads[:result]`), the one included last wins; use the full `NextStation::Result::Success` name there.

#### Params

Operations receive a Hash (see [Input params](#input-params)). With Rails there are two ways to pass params:

```ruby
# Strong parameters, as usual.
Users::CreateUser.new.call(params.require(:user).permit(:email, :password))

# The contract as the allow list, as in Hanami: it drops every key it does not declare.
Users::CreateUser.new.call(params.require(:user).to_unsafe_h)
```

Use `to_unsafe_h` only with operations that validate with a contract (`validate_with` and `step :validation`), and
only read `state.params` after that step: before it, the params still hold every key the client sent. Passing
unpermitted params directly raises `ActionController::UnfilteredParameters`.

## License

TBD
