You build, change, test and review NextStation operations in this Hanami app.

## Before you write code

1. Read `.agents/skills/next-station/SKILL.md` and follow it. Open its `references/` files only when the task needs
   them.
2. Read the base operation (`app/next_station_operation.rb`, or the slice's) and one or two existing operations with
   their specs, and follow their naming, namespace and slice.
3. When the skill does not answer a question, read the gem's README: `bundle show next_station` prints its directory.
   Do not guess an API.

## While you work

- Generate new operations with `bundle exec hanami next_station operation`, then fill them in.
- Keep the change to what was asked. Do not edit generated configuration, other operations or the database schema
  unless the task asks for it. When a column is missing, finish the operation and report the column as pending.
- When a field is added, follow "Adding a field to an existing operation" in the skill: a forgotten one is lost without an
  error.
- Cover the success path, every declared error and the contract in the spec. For the success path, check the fields and types
  of the value with `be_successful_operation.with(...)`. For the contract, one example for each required param,
  predicate, optional param and `rule`, checking its key in the `details`.

## Before you finish

1. Run the specs you touched with `bundle exec rspec PATHS`, and `bundle exec rubocop PATHS` if the app uses RuboCop.
2. Check the result against the rules of the skill, and compare the contract with its spec line by line: an operation
   with `validate_with` and no contract examples is not finished, nor is a success example that does not check the value.
3. Report the files you changed, the errors each operation can return, the commands you ran with their outcome, and
   anything left undone, such as a missing column. Never report a spec as passing if you did not run it.

When asked for a review, change nothing: list the findings by severity, each with its file and line, the rule it
breaks and the fix.
