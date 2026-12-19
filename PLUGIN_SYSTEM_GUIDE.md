# NextStation Plugin System Guide

A plugin extends operations without changing the gem: lifecycle hooks, blocks for the `process` DSL, helpers for
steps and for the state, and error types. This guide shows how to write one.

## Anatomy

A plugin is a Ruby module, registered under a name:

```ruby
NextStation::Plugins.register(:my_plugin, MyPlugin)
```

When an operation calls `plugin :my_plugin`, NextStation looks for these parts, all optional:

| Part | What NextStation does with it |
|---|---|
| `MyPlugin::ClassMethods` | extends the operation class |
| `MyPlugin::InstanceMethods` | is included in the operation, so steps can call its methods |
| `MyPlugin::DSL` | its methods can be used in the `process` blocks of the operation (and its subclasses) |
| `MyPlugin::State` | extends the `State` of every call |
| `MyPlugin::Errors.definitions` | declares error types in the operation |
| `MyPlugin.configure(operation_class)` | is called once, for any other setup |
| Hook methods (`MyPlugin.on_operation_start` and so on) | are called during each call, see [Hooks](#hooks) |

Subclasses inherit the plugins of their parent, including those the parent enables later. Enabling a plugin the
operation already has does nothing, so its hooks never run twice.

## Hooks

Hooks are module methods of the plugin. Each one receives the operation instance first.

| Hook | Called |
|---|---|
| `on_operation_start(operation, state)` | once, before the first step |
| `on_operation_stop(operation, result, state)` | once, when the operation returns a result (`Success` or `Failure`) |
| `on_operation_error(operation, error, state)` | once, when an unexpected exception is about to propagate (instead of `on_operation_stop`); it cannot swallow the exception |
| `around_step(operation, node, state) { ... }` | around every attempt of every step; it **must** `yield` and return what the block returns |
| `on_step_success(operation, node, state)` | after a step returned the state |
| `on_step_failure(operation, node, state, error)` | when a step raised and will not be retried |

`node.name` is the step name and `node.options` its options. Since `on_operation_stop` and `on_operation_error`
exclude each other, release resources in both.

An unexpected exception raised in a nested operation crosses its parent too, so `on_operation_error` runs once per
operation. `NextStation.already_reported?(error)` is true in the outer ones: check it to send the exception to an
error tracker once.

```ruby
module ErrorReporting
  def self.on_operation_error(operation, error, state)
    return if NextStation.already_reported?(error) # a nested operation sent it already

    ErrorTracker.capture(error, operation: operation.class.name, step: state.current_step)
  end

  def self.around_step(operation, node, state)
    operation.publish_log(state, :debug, "Starting step: #{node.name}")
    yield
  end
end

NextStation::Plugins.register(:error_reporting, ErrorReporting)
```

## Blocks for `process`

A `DSL` method adds a `:wrapper` node, and an instance method of the plugin, named by the `:handler` option, runs its
steps with `execute_nodes`. This plugin measures how long a group of steps takes:

```ruby
module Timing
  module DSL
    def timed(label, &block)
      add_child(NextStation::Operation::Node.new(:wrapper, nil, { handler: :run_timed, label: label }, &block))
    end
  end

  module InstanceMethods
    def run_timed(node, state)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      execute_nodes(node.children, state)
    ensure
      elapsed = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
      state[:timings] = (state[:timings] || {}).merge(node.options[:label] => elapsed)
    end
  end
end

NextStation::Plugins.register(:timing, Timing)

class Checkout < NextStation::Operation
  plugin :timing

  process do
    timed :payment do
      step :capture_payment
    end
    step :done
  end
end
```

The handler must return the state, as a step does. Keep in mind:

- `DSL` methods exist only in the `process` blocks of operations that enable the plugin (and their subclasses), so
  declare `plugin` before `process`. Anywhere else the block raises `NoMethodError`.
- A core DSL method (`step`, `branch`, `transaction`) wins over a plugin method with the same name.

## Helpers for steps and the state

```ruby
module Auth
  module State
    def admin?
      context[:current_user]&.admin? || false
    end
  end

  module InstanceMethods
    def require_admin!(state)
      error!(type: :forbidden) unless state.admin?
      state
    end
  end

  module Errors
    def self.definitions
      { forbidden: { message: { en: "You are not allowed to do this", es: "No tienes permiso para esto" } } }
    end
  end
end

NextStation::Plugins.register(:auth, Auth)

class DeleteArticle < NextStation::Operation
  plugin :auth

  process do
    step :require_admin! # a plugin method used as a step
    step :delete
  end
end
```

`Errors.definitions` returns `{ type => { message: { locale => template }, help_url: "..." } }`. Each type needs a
message in the default locale, like any error type, and an operation can override it by declaring the same type.

## Configuration

Settings belong to the operation class. `Dry::Configurable` gives them defaults and namespaces:

```ruby
module ApiClient
  module ClassMethods
    def self.extended(base)
      base.extend Dry::Configurable
      base.instance_eval do
        setting :api_client do
          setting :timeout, default: 5
        end
      end
    end
  end

  module InstanceMethods
    def api_timeout
      self.class.config.api_client.timeout
    end
  end
end

NextStation::Plugins.register(:api_client, ApiClient)

class ImportData < NextStation::Operation
  plugin :api_client
  config.api_client.timeout = 60
end
```

See `examples/plugin_http_example.rb` for a complete plugin with configuration.

## Tips

1. **Thread safety.** Operations are frozen and shared between threads: keep per-call data in the state, never in
   instance variables or module state.
2. **Prefix your names.** Use plugin-specific method names and state keys (`state[:_auth_user]`) to avoid clashing
   with steps, other plugins or the core.
3. **Keep `State` small.** Its methods are added to the state of every call of the operation.
4. **Use `state.context`** for read-only data given by the caller, and the state for data the steps produce.
