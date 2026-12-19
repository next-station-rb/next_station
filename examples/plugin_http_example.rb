require 'net/http'
require 'uri'
require 'json'
require_relative '../lib/next_station'

# --- The Plugin Definition ---
module HttpClientPlugin
  module ClassMethods
    def self.extended(base)
      base.extend Dry::Configurable
      base.instance_eval do
        setting :http_client do
          setting :base_url, default: "https://example.com"
          setting :timeout, default: 5
        end
      end
    end
  end

  module InstanceMethods
    def http_get(path)
      uri = URI.parse(self.class.config.http_client.base_url)
      uri = URI.join(uri, path)
      
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = (uri.scheme == 'https')
      http.read_timeout = self.class.config.http_client.timeout
      
      request = Net::HTTP::Get.new(uri)
      http.request(request)
    rescue StandardError => e
      # Keeps the example short: a real plugin would declare an error type in its Errors module.
      Struct.new(:code, :body).new("500", e.message)
    end
  end

  module State
    def response_received?
      !self[:response].nil?
    end

    def last_response_code
      self[:response]&.code
    end
  end
end

# Register the plugin manually for this standalone test
NextStation::Plugins.register(:http_client, HttpClientPlugin)

# --- The Operation Definition ---
class FetchExamplePage < NextStation::Operation
  plugin :http_client

  errors do
    error_type :api_error do
      message en: 'The API answered %{code}'
    end
  end

  # Configure the plugin
  config.http_client.base_url = "https://www.example.com"
  config.http_client.timeout = 10

  # Tell NextStation where to find the result in the state
  result_at :content_length

  process do
    step :call_api
    step :process_response
  end

  def call_api(state)
    publish_log state, :info, "Calling API with: #{self.class.config.http_client.base_url}"
    response = http_get("/")
    state[:response] = response
    state
  end

  def process_response(state)
    # Using the State extension defined in the plugin
    if state.response_received? && state.last_response_code == "200"
      publish_log state, :info, "Success! Response code: #{state.last_response_code}"
      publish_log state, :info, "Body length: #{state[:response].body.length}"
      state[:content_length] = state[:response].body.length
      state
    else
      code = state.last_response_code || 'N/A'
      error!(type: :api_error, msg_keys: { code: code }, details: { code: code })
    end
  end
end

# --- Execution ---
puts "Starting Operation..."
result = FetchExamplePage.call

puts "\nFinal Result: #{result.success? ? 'SUCCESS' : 'FAILURE'}"
if result.success?
  puts "Value: #{result.value.inspect}"
else
  puts "Error: #{result.error.inspect}"
  puts "Details: #{result.error.details.inspect}" if result.error.respond_to?(:details)
end
