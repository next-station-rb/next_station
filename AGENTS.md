# Development Guidelines

This document defines the principles and conventions that should guide the development of this Ruby gem. The main goal is to produce code that is clean, readable, maintainable, and safe in concurrent environments, prioritizing long-term quality over short-term convenience.

## 0. What is the purpose of this gem?

> **Note:** This is just a high-level overview of the gem for reference. **Do not attempt to implement or write it from this description**—it’s meant to explain what the gem does, not how to build it.

NextStation is a lightweight, thread-safe toolkit for building Railway Oriented Programming (ROP) style operations in Ruby. It helps decouple business logic from controllers/models in both plain Ruby and Rails apps (without depending on Rails).

- Clean, SOLID-friendly DSL for defining operations and steps
- Immutable context, isolated operation state
- Explicit success/failure results with typed, localized errors
- Validations (dry-validation) and Results (dry-struct) integration
- Step controls: conditional skip, retries, and minimal branching
- Dependency Injection
- Plugins system with hook points
- Introspection via class config helpers

## 1. Design Principles

### SOLID as a foundation
The application of SOLID principles should be favored whenever it is reasonable:

- Single Responsibility Principle (SRP)  
  Each class or module should have one clear responsibility.
- Open/Closed Principle (OCP)  
  Code should be open for extension but closed for modification.
- Liskov Substitution Principle (LSP)  
  Subtypes must be substitutable for their base types without unexpected behavior.
- Interface Segregation Principle (ISP)  
  Prefer small, focused interfaces over large, generic ones.
- Dependency Inversion Principle (DIP)  
  Depend on abstractions, not on concrete implementations.

SOLID principles are guidelines, not rigid rules.
Avoid forcing abstractions when they introduce unnecessary complexity, excessive nesting of files or directories, or an explosion of tiny classes.

## 2. Readability and Simplicity

- Code readability is a top priority.
- Prefer explicit and easy-to-understand code over clever or overly compact solutions.
- A new developer should be able to quickly understand the intent of the code.
- Use clear and descriptive names for classes, methods, and variables.
- Avoid comments that explain what the code does; the code should be self-explanatory.  
- Comments should explain why a decision was made when it is not obvious.
- Yardoc comments are encouraged for public API. Must be updated to stay in sync with the current behavior if you
  change that portion of the code.

## 3. RuboCop Conventions

- Code should follow RuboCop conventions as the general standard.
- Breaking a RuboCop rule is acceptable when:
    - Following it introduces unnecessary complexity.
    - It significantly harms readability.
    - It forces unnatural or artificial code structures.

In such cases:
- The decision must be deliberate and justified.
- Prefer disabling rules locally (`# rubocop:disable`) rather than globally.

### NextStation cops

The gem ships optional cops for the apps that use it (`NextStation/OperationLayout`,
`NextStation/RedefinedOperationMacro`, `NextStation/PublishLog`, `NextStation/HardcodedDependency`,
`NextStation/ReservedStepName`, `NextStation/NoCallMethod`, `NextStation/UndefinedStep` and, for Hanami,
`NextStation/DryOperationParent` and `NextStation/OperationBaseClass`).
An app enables them in its `.rubocop.yml`:

```yaml
plugins:
  - next_station:
      require_path: rubocop/next_station

NextStation/OperationLayout:
  BaseClasses:
    - NextStation::Operation
    - ApplicationOperation
    - NextStationOperation  # in any namespace, as Bookshelf::NextStationOperation
  ExpectedOrder:
    - plugins       # plugin
    - dependencies  # depends
    - validation    # validate_with, force_validation!, skip_validation!
    - errors        # errors
    - rescues       # rescue_from
    - process       # process, step, branch
    - callbacks     # after_commit
    - result        # result_at, result_schema, enforce_result_schema, disable_result_schema

NextStation/RedefinedOperationMacro:
  BaseClasses:
    - NextStation::Operation
    - ApplicationOperation
    - NextStationOperation  # in any namespace, as Bookshelf::NextStationOperation

NextStation/PublishLog:
  BaseClasses:
    - NextStation::Operation
    - ApplicationOperation
    - NextStationOperation  # in any namespace, as Bookshelf::NextStationOperation
  Loggers:          # receivers whose level methods (debug, info, warn, error, fatal) are flagged
    - Rails.logger
    - logger

NextStation/HardcodedDependency:
  BaseClasses:
    - NextStation::Operation
    - ApplicationOperation
    - NextStationOperation  # in any namespace, as Bookshelf::NextStationOperation
  AllowedClasses: []        # value objects an operation may build
  ForbiddenReceivers: []    # constants no method of which may be called, as Stripe
  ModelDirectories:         # their classes may be built
    - app/models
```

- `OperationClass` decides which classes are operations: by the name of the parent, or by the steps they declare. The
  names must include every base class the generators write.
- The cops live in `lib/rubocop/` and their defaults in `config/rubocop.yml`. `require 'next_station'` must never
  load them, and RuboCop must not become a runtime dependency.
- When you add or rename a class level macro of `NextStation::Operation`, add it to a group in
  `config/rubocop.yml`, and to `Macros` of `NextStation/RedefinedOperationMacro` if a second call replaces the
  first. Keep the RuboCop section of the README in sync.
- Operation examples in the README and the guides must follow the expected order, and log with `publish_log`.
- So must the operations the Rails generators create (`lib/generators/next_station/`) and the Hanami commands
  (`lib/next_station/hanami_cli.rb`): `spec/rails_integration/generators_spec.rb` and
  `spec/hanami_integration/generators_spec.rb` run RuboCop with the NextStation cops on them. Both share the operation
  template and the argument checks in `lib/next_station/generators.rb`.
- `hanami next_station install` writes a skill for coding agents, whose templates are in
  `lib/next_station/hanami_cli/agent_files/`, and a note in `AGENTS.md` (`AgentNote`). When you change the public API, the generators, the matchers or the
  layout of an app, update the skill too. Its examples follow the same rules as the README's. Apps get the new texts
  when `NextStation::VERSION` grows (`AgentUpdate`), which must never touch files the app edited, nor run outside
  development.
- `lib/next_station/rspec.rb` is the only file that loads RSpec: the gem never requires it, and the testing helpers
  that do not need RSpec (`NextStation::Testing::FakeOperation`) stay usable without it. The generated specs use its
  matchers, and `spec/hanami_integration/generators_spec.rb` runs one in a Hanami app.

## 4. Thread Safety

The gem must be thread-safe by default, considering usage in concurrent environments.

Expected best practices:

- Avoid mutable global state.
- Do not use class variables (`@@`) unless strictly necessary and proven safe.
- Prefer immutable objects.
- Properly synchronize access to shared resources when required.
- Be cautious with memoization in concurrent contexts.

## 5. Framework-Agnostic Design (Rails Optional)

This gem is intended to be usable both in Rails and non-Rails environments.

Guidelines:

- Do not introduce dependencies that force users to install Rails-related gems.
- Avoid relying on Rails-specific libraries such as ActiveSupport, ActiveModel, etc.
- Use plain Ruby alternatives whenever possible.
- If Rails-specific integrations are needed, they should be:
    - Optional
    - Clearly isolated
    - Loaded conditionally

The core functionality of the gem must remain framework-agnostic.

The same holds for Hanami: `NextStation::Action` (lib/next_station/action.rb) is autoloaded, so
`require 'next_station'` never loads hanami-action. Hanami builds each action once and freezes it, so its helpers
take the `response` as an argument and keep no state in the action. Keep it in step with `NextStation::Controller`
(spec/hanami_integration and spec/rails_integration mirror each other).

`NextStation::HanamiExtension` (lib/next_station/hanami_extension.rb) is the Hanami counterpart of the Railtie. It
configures each operation for its slice when the class is first subclassed there (as Hanami's SliceConfigurable
does), through per class settings of the core (`transaction_adapter`, `i18n_backend`), never through global state
that would mix slices. It resolves slice components lazily (in lambdas or on each call), so loading an operation
never starts a provider. spec/hanami_integration/boot_app.rb checks it in a real Hanami app, in its own process.

## 6. Code Structure

- Maintain a clear and consistent organization of files and modules.
- Modules should reflect the domain and intent of the code.
- Avoid oversized classes; split responsibilities when appropriate.
- Favor composition over inheritance.

## 7. Runtime Optimization (YJIT and JRuby)
This gem should be written with performance considerations for both **CRuby (with YJIT enabled)** and **JRuby**, without sacrificing readability or maintainability.

### YJIT Considerations (CRuby)
When writing code intended to benefit from YJIT:

- Avoid using OpenStruct
- Avoid redefining basic integer operations (i.e. +, -, <, >, etc.)
- Avoid redefining the meaning of nil, equality, etc.
- Avoid allocating objects in the hot parts of your code
- Minimize layers of indirection
- Avoid writing wrapper classes if you can (e.g. a class that only wraps a Ruby hash)
- Avoid methods that just call another method
- Ruby method calls are costly. Avoid things such as methods that only return a value from a hash

### What the hot path already relies on

- A call reads its class through `self.class.definition` (`Operation::Definition`), never through the public readers
  (`steps`, `dependencies`, `error_definitions`...), which walk the parents and allocate. A new DSL macro that changes
  what a call reads must be added to `DefinitionTracking::MACROS`, so the definitions are built again after it.
- Read settings with `NextStation.config[:name]` in code that runs on every call or every log line:
  `NextStation.config.name` goes through dry-configurable's `method_missing`, several times slower.
- Step execution lives in `Operation::StepRunner` and the rest of `call` in `Operation::Lifecycle`, not in private
  methods of the operation, where a step with the same name would replace them.
- Flow control does not jump out of blocks (`next`, `return` or `break` inside a block): JRuby implements those
  jumps with exceptions. Return a value instead (see `StepRunner::RETRY`).
- `Operation::Halt` carries no backtrace. An exception used for flow control must not capture one: on JRuby,
  capturing it costs tens of microseconds.
- Logging subscribers check `loggable?(level)` before building a line.
- `benchmark-ips` and `stackprof` are not dependencies: measure with a throwaway script before and after a
  change that claims to be faster, on YJIT and on JRuby.

### JRuby Considerations

When targeting JRuby compatibility and performance:

- Avoid Ruby features with poor JVM performance characteristics (e.g., heavy use of `eval`).
- Prefer long-lived objects over frequent short-lived allocations when reasonable.
- Be mindful of object churn in hot paths.
- Avoid relying on MRI-specific behavior or undocumented internals.
- Ensure all code is compatible with JRuby’s threading and concurrency model.
- The CI runs the suite on JRuby 10.1 too. A test dependency that is a C extension needs a JRuby alternative in the
  Gemfile (`platforms: :jruby`), and the spec must load it instead of skipping itself.

## 8. Documentation Consistency

- Any functional or behavioral change must be reflected in the documentation.
- The README must be updated to stay in sync with the current behavior and API of the gem.
- Examples, usage instructions, and configuration options should accurately reflect the current implementation.
- Avoid specs that require excessive setup or deep object graphs.


## 9. RSpec Style and Structure

- Use `describe` for classes and modules.
- Use `context` to describe meaningful state or conditions.
- Use `it` blocks with clear, descriptive sentences.
- Prefer `let` over instance variables.
- Avoid excessive use of `before(:all)`; prefer `before(:each)`.

### Slow specs
- The generator specs are tagged `:slow`: they run the generators, RuboCop and RSpec in other processes. A plain
  `bundle exec rspec` skips them; `SLOW=1 bundle exec rspec` runs everything, as CI does (it sets `CI`). Run them
  whenever a change touches generators, templates, cops or `next_station/rspec`.
- Integration probes run through `spec/support/subprocess.rb`: `SpecSubprocess.report` boots a probe app once per
  env for the whole run, and `SpecSubprocess.batch` runs several commands in one process. Batch commands rather
  than starting a process per command, and on JRuby the probes start with `--dev`.
### Modification of existing specs:
If new behavior requires additional coverage:
- Add new test files or new examples.
- Test modifications are allowed only when they are strictly necessary to support new or explicitly requested functionality.

### Do NOT touch the human-generated specs.
- IMPORTANT: Files under `spec/contract/` are immutable and must never be modified by you.

### Ignore result of human-generated specs.
Spec under `spec/contract/` may fail as you do not control this. You must ignore the results of these specs.
- When running rspec or scpec commands, you can find a way to exclude those files during your test run.


## 10. Pragmatism

- These guidelines exist to improve the codebase, not to slow down development.
- When in doubt, choose and prefer the solution that is:
    1. More readable
    2. Simpler
    3. Easier to maintain in the long term
- Dont forget to update the README.