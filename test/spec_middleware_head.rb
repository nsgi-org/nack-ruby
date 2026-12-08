# frozen_string_literal: true

require_relative "helper"
require "nack/middleware/head"

describe Nack::Middleware::Head do
  def response_of(method, &app)
    request = Struct.new(:request_method).new(IO::Buffer.for(method))
    response = Nack::Middleware::Head.new.wrap(app).call(request)
    request.request_method = nil
    response.call(->(mapped) { response = mapped }) unless response.is_a?(Array)
    response
  end

  it "drops and closes the body of a response to HEAD without enumerating it, leaving its status and headers unchanged" do
    calls = []
    body = Struct.new(:calls) do
      def each
        calls << :each
      end

      def close
        calls << :close
      end
    end.new(calls)
    response_of("HEAD") { [200, [["content-length", "1"]], body] }.must_equal [200, [["content-length", "1"]], nil]
    calls.must_equal [:close]
  end

  it "drops the body of a deferred response to HEAD" do
    response_of("HEAD") { ->(responder) { responder.call([200, [], "a"]) } }.must_equal [200, [], nil]
  end

  it "skips a response to any other method" do
    response = [200, [], "a"]
    response_of("GET") { response }.must_be_same_as response
  end

  it "skips a 101 to HEAD, whose body carries the bytes of the tunnel" do
    response = [101, [], "a"]
    response_of("HEAD") { response }.must_be_same_as response
  end
end
