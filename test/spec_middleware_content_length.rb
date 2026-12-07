# frozen_string_literal: true

require_relative "helper"
require "nack/middleware/content_length"

describe Nack::Middleware::ContentLength do
  def headers_of(method = "GET", &app)
    request = Struct.new(:request_method).new(IO::Buffer.for(method))
    response = Nack::Middleware::ContentLength.new.wrap(app).call(request)
    request.request_method = nil
    response.call(->(mapped) { response = mapped }) unless response.is_a?(Array)
    response[1]
  end

  it "appends the length of the body in bytes, leaving the headers the app gave unchanged" do
    headers = [["a", "1"]].freeze
    [nil, "é", IO::Buffer.for("a")].map { |body| headers_of { [200, headers, body] } }
      .must_equal ["0", "2", "1"].map { [["a", "1"], ["content-length", it]] }
  end

  it "appends content-length to a 205, whose content is zero-length" do
    headers_of { [205, [], nil] }.must_equal [["content-length", "0"]]
  end

  it "appends content-length to a deferred response" do
    headers_of { ->(responder) { responder.call([200, [], nil]) } }.must_equal [["content-length", "0"]]
  end

  it "skips a response whose content-length the host leaves out or that carries no content" do
    headers_of { [101, [], nil] }.must_equal []
    headers_of("CONNECT") { [299, [], nil] }.must_equal []
    headers_of("HEAD") { [200, [], nil] }.must_equal []
    headers_of { [304, [], nil] }.must_equal []
  end

  it "skips a body that responds to #each" do
    headers_of { [200, [], []] }.must_equal []
  end

  it "skips a response that already sets content-length" do
    headers_of { [200, [["content-length", "0"]], nil] }.must_equal [["content-length", "0"]]
  end
end
