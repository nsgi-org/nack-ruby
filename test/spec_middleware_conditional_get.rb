# frozen_string_literal: true

require_relative "helper"
require "nack/middleware/conditional_get"

describe Nack::Middleware::ConditionalGet do
  def response_of(request_headers, method = "GET", &app)
    request = Struct.new(:request_method, :headers).new(IO::Buffer.for(method), request_headers.map { |field| field.map { IO::Buffer.for(it) } })
    response = Nack::Middleware::ConditionalGet.new.wrap(app).call(request)
    request.request_method = request.headers = nil
    response.call(->(mapped) { response = mapped }) unless response.is_a?(Array)
    response
  end

  it "answers 304 to an if-none-match listing the etag, closing the body and dropping the content-type, content-encoding and content-language" do
    closed = false
    body = Object.new
    body.define_singleton_method(:close) { closed = true }
    headers = [["etag", '"a"'], ["content-length", "1"], ["content-type", "a"], ["content-encoding", "a"], ["content-language", "a"]]
    response_of([["if-none-match", '"a"']]) { [200, headers, body] }.must_equal [304, [["etag", '"a"'], ["content-length", "1"]], nil]
    closed.must_equal true
  end

  it "compares entity tags weakly" do
    response_of([["if-none-match", 'W/"a"']]) { [200, [["etag", '"a"']], nil] }.must_equal [304, [["etag", '"a"']], nil]
    response_of([["if-none-match", '"a"']]) { [200, [["etag", 'W/"a"']], nil] }.must_equal [304, [["etag", 'W/"a"']], nil]
  end

  it "matches any entity tag the if-none-match fields list" do
    response_of([["if-none-match", '"b", "a"']]) { [200, [["etag", '"a"']], nil] }.must_equal [304, [["etag", '"a"']], nil]
    response_of([["if-none-match", '"b"'], ["if-none-match", '"a"']]) { [200, [["etag", '"a"']], nil] }.must_equal [304, [["etag", '"a"']], nil]
  end

  it "answers 304 to if-none-match *" do
    response_of([["if-none-match", "*"]]) { [200, [], nil] }.must_equal [304, [], nil]
  end

  it "answers 304 to an if-modified-since in any HTTP-date format not earlier than last-modified" do
    ["Sun, 06 Nov 1994 08:49:37 GMT", "Sunday, 06-Nov-94 08:49:37 GMT", "Sun Nov  6 08:49:37 1994"].each do |date|
      response_of([["if-modified-since", date]]) { [200, [["last-modified", "Sat, 05 Nov 1994 08:49:37 GMT"]], nil] }
        .must_equal [304, [["last-modified", "Sat, 05 Nov 1994 08:49:37 GMT"]], nil]
    end
    response_of([["if-modified-since", "Sun, 06 Nov 1994 08:49:37 GMT"]]) { [200, [["last-modified", "Sun, 06 Nov 1994 08:49:37 GMT"]], nil] }
      .must_equal [304, [["last-modified", "Sun, 06 Nov 1994 08:49:37 GMT"]], nil]
  end

  it "reads the two-digit year of an if-modified-since as the latest year ending in those digits that is not more than 50 years ahead" do
    rfc850_date = "%A, %d-%b-%y %H:%M:%S GMT"
    year = Time.now.utc.year + 50
    last_modified = Time.utc(year).strftime(Nack::Response::IMF_FIXDATE)
    response_of([["if-modified-since", Time.utc(year).strftime(rfc850_date)]]) { [200, [["last-modified", last_modified]], nil] }
      .must_equal [304, [["last-modified", last_modified]], nil]
    response = [200, [["last-modified", Time.utc(year - 99, 1, 1, 0, 0, 1).strftime(Nack::Response::IMF_FIXDATE)]], nil]
    response_of([["if-modified-since", Time.utc(year + 1).strftime(rfc850_date)]]) { response }.must_be_same_as response
  end

  it "answers 304 to HEAD" do
    response_of([["if-none-match", '"a"']], "HEAD") { [200, [["etag", '"a"']], nil] }.must_equal [304, [["etag", '"a"']], nil]
  end

  it "turns a deferred response into a 304" do
    response_of([["if-none-match", '"a"']]) { ->(responder) { responder.call([200, [["etag", '"a"']], nil]) } }.must_equal [304, [["etag", '"a"']], nil]
  end

  it "skips a response whose etag the if-none-match does not list" do
    [[["etag", '"b"']], []].each do |headers|
      response = [200, headers, nil]
      response_of([["if-none-match", '"a"']]) { response }.must_be_same_as response
    end
  end

  it "skips a response whose last-modified is later than the if-modified-since, invalid, or missing" do
    [[["last-modified", "Sun, 06 Nov 1994 08:49:38 GMT"]], [["last-modified", "a"]], []].each do |headers|
      response = [200, headers, nil]
      response_of([["if-modified-since", "Sun, 06 Nov 1994 08:49:37 GMT"]]) { response }.must_be_same_as response
    end
  end

  it "ignores an if-modified-since that is not one valid HTTP-date or that comes with if-none-match" do
    response = [200, [["last-modified", "Sun, 06 Nov 1994 08:49:37 GMT"]], nil]
    [
      [["if-modified-since", "sun, 06 nov 1994 08:49:37 gmt"]],
      [["if-modified-since", "sunday, 06-nov-94 08:49:37 gmt"]],
      [["if-modified-since", "sun nov  6 08:49:37 1994"]],
      [["if-modified-since", "Sun, 32 Nov 1994 08:49:37 GMT"]],
      [["if-modified-since", "Sun, 06 Nov 1994 08:49:37 GMT"], ["if-modified-since", "Sun, 06 Nov 1994 08:49:37 GMT"]],
      [["if-none-match", '"a"'], ["if-modified-since", "Sun, 06 Nov 1994 08:49:37 GMT"]]
    ].each do |request_headers|
      response_of(request_headers) { response }.must_be_same_as response
    end
  end

  it "skips a response other than 200" do
    response = [201, [["etag", '"a"'], ["last-modified", "Sun, 06 Nov 1994 08:49:37 GMT"]], nil]
    [[["if-none-match", '"a"']], [["if-modified-since", "Sun, 06 Nov 1994 08:49:37 GMT"]]].each do |request_headers|
      response_of(request_headers) { response }.must_be_same_as response
    end
  end

  it "skips a response to any method other than GET or HEAD" do
    response = [200, [["etag", '"a"']], nil]
    response_of([["if-none-match", '"a"']], "POST") { response }.must_be_same_as response
  end
end
