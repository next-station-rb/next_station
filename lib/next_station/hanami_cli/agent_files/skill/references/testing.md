# Specs

The install command requires `next_station/rspec`, which brings the matchers and the fakes used here. Do not use
dry-monads' `be_success` and `be_failure`: they do not match NextStation results.

## Contents

- [Spec of an operation](#spec-of-an-operation)
- [Matchers](#matchers)
- [Fakes for nested operations](#fakes-for-nested-operations)
- [Request spec](#request-spec)

## Spec of an operation

The generator writes a spec that only succeeds and fails validation. Complete it with the value, every declared error
and the effects:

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

  context "without params" do
    let(:params) { {} }

    it "fails validation" do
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

## Request spec

One per action is enough to check the status and the body; the rules belong to the operation's spec.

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
