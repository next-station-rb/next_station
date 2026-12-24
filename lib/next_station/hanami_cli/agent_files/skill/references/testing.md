# Specs

The install command requires `next_station/rspec`, which brings the matchers and the fakes used here. Do not use
dry-monads' `be_success` and `be_failure`: they do not match NextStation results.

## Contents

- [Spec of an operation](#spec-of-an-operation)
- [Spec of the result](#spec-of-the-result)
- [Spec of the contract](#spec-of-the-contract)
- [Spec of a new field](#spec-of-a-new-field)
- [Matchers](#matchers)
- [Fakes for nested operations](#fakes-for-nested-operations)
- [Action spec](#action-spec)
- [Request spec](#request-spec)

## Spec of an operation

The generator writes a spec that only succeeds and rejects missing params. Complete it with [the
value](#spec-of-the-result), every declared error, the effects and [the rest of the contract](#spec-of-the-contract):

```ruby
# spec/operations/users/create_user_spec.rb
# frozen_string_literal: true

RSpec.describe Bookshelf::Operations::Users::CreateUser do
  subject(:result) { described_class.call(params, {}, deps: { user_repo: user_repo }) }

  let(:params) { { email: "ana@example.com" } }
  let(:user_repo) { instance_double(Bookshelf::Repos::UserRepo, by_email: nil, create: { id: 1, **params }) }

  it "creates the user" do
    expect(result).to be_successful_operation.with(include(id: 1, email: "ana@example.com"))
    expect(user_repo).to have_received(:create).with(email: "ana@example.com")
  end

  it "logs the new user" do
    expect { result }.to publish_log(:info, "User created").with_payload(user_id: 1).in_step(:persist)
  end

  context "when the email is taken" do
    before { allow(user_repo).to receive(:by_email).and_return({ id: 7 }) }

    it "fails and creates nothing" do
      expect(result).to be_failed_operation(:email_taken).with_message("Email ana@example.com is taken")
      expect(user_repo).not_to have_received(:create)
    end
  end

  describe "contract" do
    it "requires the email" do
      params.delete(:email)

      expect(result).to be_failed_operation(:validation).with_details(email: ["is missing"])
      expect(user_repo).not_to have_received(:create)
    end

    it "rejects a malformed email" do
      params[:email] = "ana"

      expect(result).to be_failed_operation(:validation).with_details(include(:email))
    end
  end
end
```

To run against the real database instead, drop `deps:` and tag the group with `:db`, which cleans it around each example:
`RSpec.describe Bookshelf::Operations::Users::CreateUser, :db do`.

```bash
bundle exec rspec spec/operations/users/create_user_spec.rb
```

An operation with a `transaction` block opens a real one on the slice's database even with a fake repo, so the test
database must exist: `HANAMI_ENV=test bundle exec hanami db prepare`.

Hanami's `spec/support/db/cleaning.rb` empties every table when the suite starts. The development data is safe because in the
test env Hanami changes the name in `DATABASE_URL` to end in `_test`, so a `.env.test` is not needed. Two things break that:

- `HANAMI_ENV=development` in the shell or in Docker Compose: `spec_helper.rb` keeps it, and the suite **deletes the
  development data**. If the variable is set, run
  `HANAMI_ENV=test bundle exec rspec`.
- A `gw.database_url = "..."` written in `config/providers/db.rb`: Hanami 3.0 uses it as is, without `_test`.

## Spec of the result

`be_successful_operation` alone does not look at the value: it passes with a missing field, a wrong type or a
`result_schema` that does not match. The success example always needs `with`.

When the operation declares a `result_schema`, reading the value checks the fields and their types, and drops the fields the
schema does not declare. Check the values that matter with `include`; a wrong type raises `NextStation::ResultShapeError`:

```ruby
expect(result).to be_successful_operation.with(include(email: "ana@example.com"))
```

Without a schema, check the exact shape once. `match` fails when a field is missing, when one is left over (a
`password_digest`, for example) and when a type changes:

```ruby
it "returns the public fields of the user" do
  expect(result).to be_successful_operation.with(
    match(id: Integer, email: "ana@example.com", nickname: String, admin: be(true).or(be(false)))
  )
end
```

- Prefer the value when the example knows it, and the class when it does not (an `id`). `be_nil.or(be_a(String))`
  accepts nil.
- For a list: `with(all(match(id: Integer, email: String)))`, plus its size, since `all` passes with an empty list.
- When `match` fails because of extra fields, such as `created_at`, the operation is returning them. Do not switch to
  `include` only to pass. If clients should not get them, leave them out in the step: see
  [Operations that share a result](operations.md#operations-that-share-a-result). If they should, add them to the `match`.
- Make a fake repo return the same columns as the real one, `created_at` included. Otherwise the spec cannot see them leave.
- `match` compares hashes. With a schema the value is a struct, so use `include`.
- With a fake repo, the types of its fields are those the example wrote. To prove the ones of the database, run the
  example against it, with `:db` and no `deps:`.

Declare a [`result_schema`](operations.md#result-shape) when the value leaves in a response or other operations use it. A
simple internal operation does not need one.

## Spec of the contract

An operation with `validate_with` is not covered until its contract is. Go through the contract line by line, and write an
example for each of these that it has:

| In the contract | Example |
|---|---|
| `required(:email)` | without the key |
| `filled` | with `""` or `nil` |
| A type, `:integer` | with a value that cannot be coerced, `"abc"` |
| A predicate, `gteq?: 18` | the last valid value (18) succeeds, the first invalid one (17) fails |
| `optional(:nickname)` | succeeds without the key |
| `maybe` | succeeds with `nil` |
| `rule(:email)` | one that breaks it, with everything else valid |
| `base.failure(:at_least_one)` in a rule | the same, checked with `with_details(nil => ["..."])`: its key is nil |

Change one param at a time from valid `params`, and check the key in `with_details`, not only the `:validation` type:
otherwise the example also passes when another param fails. The example of a `rule` also proves that its message exists in
`en`: without it the call raises `Dry::Validation::MissingMessageError`.

For this contract:

```ruby
validate_with do
  params do
    required(:email).filled(:string)
    required(:age).filled(:integer, gteq?: 18)
    optional(:nickname).maybe(:string)
  end

  rule(:email) do
    key.failure(:company_address) unless value.end_with?("@example.com")
  end
end
```

```ruby
describe "contract" do
  let(:params) { { email: "ana@example.com", age: 18 } }

  it "accepts the minimum age, without a nickname" do
    expect(result).to be_successful_operation
  end

  it "accepts an empty nickname" do
    params[:nickname] = nil

    expect(result).to be_successful_operation
  end

  {
    "an empty email" => [:email, ""],
    "an email of another company" => [:email, "ana@other.com"],
    "an age that is not a number" => [:age, "abc"],
    "an age under 18" => [:age, 17]
  }.each do |description, (param, value)|
    it "rejects #{description}" do
      params[param] = value

      expect(result).to be_failed_operation(:validation).with_details(include(param))
    end
  end
end
```

A **shared contract** (a class in `app/contracts/`) has its own spec, with no operation. Each operation that uses it then
needs one example only, to prove it is connected:

```ruby
# spec/contracts/users/address_contract_spec.rb
# frozen_string_literal: true

RSpec.describe Bookshelf::Contracts::Users::AddressContract do
  subject(:errors) { described_class.new.call(params).errors.to_h }

  let(:params) { { city: "Puebla" } }

  it "accepts valid params" do
    expect(errors).to be_empty
  end

  it "requires the city" do
    params.delete(:city)

    expect(errors).to eq(city: ["is missing"])
  end
end
```

## Spec of a new field

Send the field and check that the repo receives it, in the spec of each operation that takes it. It fails when the
contract or the step leaves the field out:

```ruby
it "passes the phone to the repo" do
  params[:phone] = "5512345678"
  result

  expect(user_repo).to have_received(:create).with(include(phone: "5512345678"))
end
```

The repo is fake, so this passes even if the column does not exist. The [repo spec](database.md#spec-of-a-new-column)
covers that.

## Matchers

```ruby
expect(result).to be_successful_operation
expect(result).to be_successful_operation.with(include(id: 1))
expect(result).to be_failed_operation(:email_taken).with_message(/taken/)
expect(result).to be_failed_operation(:validation).with_details(email: ["is missing"])
expect { result }.to publish_log(:info, /created/).with_payload(include(user_id: 1)).in_step(:persist)
```

Each `with` method takes a value, a Regexp or a matcher.

## Fakes for nested operations

`fake_operation` is checked against the real operation: `failing` takes only an error it declares, and `succeeding`
checks its `result_schema`.

```ruby
let(:create_user) { fake_operation(Bookshelf::Operations::Users::CreateUser) }

it "fails when the user cannot be created" do
  create_user.failing(:email_taken, msg_keys: { email: "a@b.c" })

  result = Bookshelf::Operations::Users::Register.call({ email: "a@b.c" }, {}, deps: { create_user: create_user })

  expect(result).to be_failed_operation(:email_taken)
  expect(create_user).to have_been_called_with(email: "a@b.c")
end
```

Use `create_user.succeeding(id: 1)` for the success path. When the code names the class instead of injecting it,
`stub_operation(SomeOperation)` fakes its `.new` during the example.

## Action spec

To test an action without the router or the database, build it with a fake operation and call it with a plain hash. Hanami
takes a hash with no Rack keys as the params, those of the path (`/users/:id`) included:

```ruby
# spec/actions/users/update_spec.rb
# frozen_string_literal: true

RSpec.describe Bookshelf::Actions::Users::Update do
  subject(:action) { described_class.new(update_user: update_user) }

  let(:update_user) { fake_operation(Bookshelf::Operations::Users::UpdateUser) }

  it "renders the updated user" do
    update_user.succeeding(id: 1, name: "Ana")

    response = action.call(id: "1", user: { name: "Ana" })

    expect(response.status).to eq(200)
    expect(JSON.parse(response.body.first)).to eq("id" => 1, "name" => "Ana")
    expect(update_user).to have_been_called_with(id: "1", name: "Ana")
  end

  it "answers 404 when the user does not exist" do
    update_user.failing(:not_found)

    expect(action.call(id: "9", user: { name: "Ana" }).status).to eq(404)
  end
end
```

- The keyword of `new` is the last part of the key in `Deps["operations.users.update_user"]`.
- Write the ids as strings, as they come from a URL.
- When the action reads headers or the session, pass a Rack env. The params of the path then go in `"router.params"`:
  `action.call(Rack::MockRequest.env_for("/users/1", "HTTP_X_TOKEN" => "abc", "router.params" => { id: "1" }))`.
- It proves neither the route nor that the JSON body is parsed: a request spec does.

## Request spec

One per action is enough to check the route, the status and the body; the rules belong to the operation's spec. Send the
body as the clients do: this is the spec that catches an action without `config.formats.accept :json`.

```ruby
# spec/requests/users/create_spec.rb
# frozen_string_literal: true

RSpec.describe "POST /users", :db, type: :request do
  def create(email)
    post "/users", JSON.generate(user: { email: email }), "CONTENT_TYPE" => "application/json"
  end

  it "creates the user" do
    create("ana@example.com")

    expect(last_response.status).to eq(201)
    expect(JSON.parse(last_response.body)).to include("email" => "ana@example.com")
  end

  it "answers 409 when the email is taken" do
    2.times { create("ana@example.com") }

    expect(last_response.status).to eq(409)
    expect(JSON.parse(last_response.body).dig("error", "type")).to eq("email_taken")
  end
end
```
