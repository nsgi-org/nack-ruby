# frozen_string_literal: true

require_relative "helper"
require "nack/handler/mock"
require "nack/middleware/lint"

describe Nack::Middleware::Lint do
  def respond(method = "GET", target = "/", **options, &app)
    Nack::Handler::Mock.new(Nack::Middleware::Lint.new.wrap(app)).request(method, target, **options)
  end

  def request_with(**accessors)
    accessors = {request_method: IO::Buffer.for("GET"), http_version: nil, headers: [], **accessors}
    Struct.new(*accessors.keys) do
      def variable(name) = [:variable, name]
    end.new(*accessors.values)
  end

  def call_with(**accessors, &app)
    Nack::Middleware::Lint.new.wrap(app).call(request_with(**accessors))
  end

  def observe(**accessors)
    observed = nil
    call_with(**accessors) do |request|
      observed = yield(request)
      [200, [], nil]
    end
    observed
  end

  it "passes a conforming exchange through" do
    calls = []
    body = Struct.new(:calls, :chunk) do
      def each
        calls << :each
        yield chunk
      end

      def trailers
        calls << :trailers
        [["c", "3"]]
      end

      def close
        calls << :close
      end
    end
    response = respond(headers: [["a", "1"]], body: ["b"], trailers: [["c", "2"]]) do |request|
      request.inform(103, [["d", "4"]])
      chunk = request.body.read.get_string
      request.body.read
      [200, [request.headers[0], request.trailers[0]].map { |field| field.map(&:get_string) }, body.new(calls, chunk)]
    end
    [response.status, response.headers.to_a, response.body, response.trailers.to_a, response.interim_responses.map { |status, headers| [status, headers.to_a] }]
      .must_equal [200, [["a", "1"], ["c", "2"]], "b", [["c", "3"]], [[103, [["d", "4"]]]]]
    calls.must_equal [:each, :trailers, :close]
  end

  it "passes a conforming tunnel and deferred response through" do
    respond(headers: [["upgrade", "a"]], tunnel: ["b"]) do |request|
      ->(responder) { responder.call([101, [["upgrade", "a"]], Enumerator.new { it << request.tunnel.read.get_string }]) }
    end.body.must_equal "b"
  end

  it "raises SpecError on invalid request headers or trailers" do
    (-> { call_with(headers: nil) }.must_raise Nack::SpecError).message.must_equal "headers must be an Array, got nil"
    (-> { call_with(headers: [["a", "1"]]) }.must_raise Nack::SpecError).message.must_equal 'headers must carry fields of IO::Buffers holding a lowercase token and message text, got ["a", "1"]'
    (-> { call_with(headers: [[IO::Buffer.for("A"), IO::Buffer.for("1")]]) }.must_raise Nack::SpecError).message.must_equal 'headers must carry fields of IO::Buffers holding a lowercase token and message text, got ["A", "1"]'
    (-> { call_with(trailers: nil) { it.trailers } }.must_raise Nack::SpecError).message.must_equal "trailers must be an Array, got nil"
  end

  it "exposes only the methods SPEC.md section 3 gives the request and its streams" do
    observe(body: nil, tunnel: nil) do |request|
      [request, request.body, request.tunnel].map { (it.public_methods - Object.public_instance_methods).sort }
    end.must_equal [%i[scheme http_version remote_address remote_port local_address local_port connection request_method protocol authority
      base_path path query headers content_length variable body trailers can_inform? inform tunnel].sort, [:read], [:read]]
  end

  it "passes the rest of the request through" do
    names = %i[scheme http_version remote_address remote_port local_address local_port connection request_method protocol authority base_path path query headers content_length]
    accessors = {**names.to_h { [it, it] }, request_method: IO::Buffer.for("GET"), headers: []}
    observe(**accessors) { |request| [names.to_h { [it, request.public_send(it)] }, request.variable("a")] }.must_equal [accessors, [:variable, "a"]]
  end

  it "raises SpecError on an invalid body or tunnel chunk" do
    [IO::Buffer.new(0), "a"].each do |chunk|
      stream = Struct.new(:read).new(chunk)
      message = "#read must return a non-empty IO::Buffer or nil, got #{chunk.inspect}"
      (-> { call_with(body: stream) { it.body.read } }.must_raise Nack::SpecError).message.must_equal message
      (-> { call_with(tunnel: stream) { it.tunnel.read } }.must_raise Nack::SpecError).message.must_equal message
    end
  end

  it "raises SpecError on an invalid interim response, letting through any content-length" do
    (-> { respond { |request| request.inform(100, []) } }.must_raise Nack::SpecError).message.must_equal "interim status must be an Integer in 102..199, got 100"
    (-> { respond { |request| request.inform(101, []) } }.must_raise Nack::SpecError).message.must_equal "interim status must be an Integer in 102..199, got 101"
    (-> { respond { |request| request.inform(103, nil) } }.must_raise Nack::SpecError).message.must_equal "headers must be an Array, got nil"
    (-> { respond { |request| request.inform(103, [["A", "1"]]) } }.must_raise Nack::SpecError).message.must_equal 'headers must carry fields of Strings holding a lowercase token and message text, got ["A", "1"]'
    (-> { respond { |request| request.inform(103, [["upgrade", "a"]]) } }.must_raise Nack::SpecError).message.must_equal "headers of a 103 must not carry upgrade"
    respond { |request| [200, [], request.inform(103, [["content-length", "a"]] * 2).to_s] }.body.must_equal "true"
  end

  it "passes can_inform? through, raising SpecError when it returns neither true nor false" do
    respond(can_inform: false) { |request| [200, [], request.can_inform?.to_s] }.body.must_equal "false"
    request = request_with
    def request.can_inform? = nil
    (-> { Nack::Middleware::Lint.new.wrap(->(request) { request.can_inform? }).call(request) }.must_raise Nack::SpecError).message.must_equal "#can_inform? must return true or false, got nil"
  end

  it "raises SpecError when #inform returns neither true nor false" do
    request = request_with
    def request.inform(status, headers) = nil
    (-> { Nack::Middleware::Lint.new.wrap(->(request) { request.inform(103, []) }).call(request) }.must_raise Nack::SpecError).message.must_equal "#inform must return true or false, got nil"
  end

  it "raises SpecError on a response that is neither a three-element Array nor a deferred response" do
    (-> { respond { nil } }.must_raise Nack::SpecError).message.must_equal "response must be a three-element Array or a deferred response, got nil"
    (-> { respond { [200, []] } }.must_raise Nack::SpecError).message.must_equal "response must be a three-element Array or a deferred response, got [200, []]"
  end

  it "lets through an exception passed to the responder, raising SpecError on anything else but a three-element Array" do
    exception = Exception.new
    (-> { respond { ->(responder) { responder.call(exception) } } }.must_raise Exception).must_be_same_as exception
    (-> { respond { ->(responder) { responder.call([200, []]) } } }.must_raise Nack::SpecError).message.must_equal "responder must be given a three-element Array or an Exception, got [200, []]"
  end

  it "raises SpecError on a second call of the responder" do
    deferred = call_with { ->(responder) { 2.times { responder.call([200, [], nil]) } } }
    (-> { deferred.call(->(_) {}) }.must_raise Nack::SpecError).message.must_equal "responder called more than once"
  end

  it "raises SpecError on an invalid final status" do
    (-> { respond { [100, [], nil] } }.must_raise Nack::SpecError).message.must_equal "status must be an Integer in 200..599, or 101, got 100"
  end

  it "raises SpecError on headers carrying a field that governs the connection" do
    (-> { respond { [200, [["upgrade", "a"]], nil] } }.must_raise Nack::SpecError).message.must_equal "headers of a 200 must not carry upgrade"
  end

  it "raises SpecError on more than one content-length or an invalid one, even in a response to HEAD" do
    (-> { respond("HEAD") { [200, [["content-length", "0"]] * 2, nil] } }.must_raise Nack::SpecError).message.must_equal "headers must not carry more than one content-length"
    (-> { respond("HEAD") { [200, [["content-length", "0.0"]], nil] } }.must_raise Nack::SpecError).message.must_equal 'content-length must be a decimal number, got "0.0"'
  end

  it "raises SpecError on a 101 that does not switch" do
    (-> { respond { [101, [], nil] } }.must_raise Nack::SpecError).message.must_equal "a 101 must switch to a tunnel"
  end

  it "raises SpecError on an invalid body or chunk" do
    (-> { respond { [200, [], 1] } }.must_raise Nack::SpecError).message.must_equal "body must be nil, a String, an IO::Buffer or respond to #each, got 1"
    (-> { respond { [200, [], [1]] } }.must_raise Nack::SpecError).message.must_equal "body must yield Strings or IO::Buffers, got 1"
  end

  it "holds the body to the content-length declared, except in a response carrying no content or switching to a tunnel" do
    [nil, "é", ["é"]].map { |body| (-> { respond { [200, [["content-length", "1"]], body] } }.must_raise Nack::SpecError).message }
      .must_equal [0, 2, 2].map { "body must produce the 1 bytes content-length declares, got #{it}" }
    [IO::Buffer.for("a"), [IO::Buffer.for("a")]].map { |body| respond { [200, [["content-length", "1"]], body] }.body }.must_equal ["a"] * 2
    respond("HEAD") { [200, [["content-length", "1"]], nil] }.status.must_equal 200
    [204, 304].map { |status| respond { [status, [["content-length", "1"]], nil] }.status }.must_equal [204, 304]
    respond(headers: [["upgrade", "a"]]) { [101, [["upgrade", "a"], ["content-length", "1"]], nil] }.status.must_equal 101
    respond("CONNECT", "a:1") { [200, [["content-length", "1"]], nil] }.status.must_equal 200
  end

  it "holds the body of a 205 to no bytes besides the content-length declared, even in a response to HEAD, except in one switching to a tunnel" do
    ["a", ["a"]].map { |body| (-> { respond { [205, [], body] } }.must_raise Nack::SpecError).message }
      .must_equal ["body of a 205 must produce no bytes, got 1"] * 2
    respond { [205, [], nil] }.status.must_equal 205
    (-> { respond { [205, [["content-length", "1"]], nil] } }.must_raise Nack::SpecError).message.must_equal "body must produce the 1 bytes content-length declares, got 0"
    (-> { respond("HEAD") { [205, [], "a"] } }.must_raise Nack::SpecError).message.must_equal "body of a 205 must produce no bytes, got 1"
    respond("CONNECT", "a:1") { [205, [], "a"] }.status.must_equal 205
  end

  it "gives a body #trailers only when it responds to them, raising SpecError on invalid trailers" do
    call_with { [200, [], []] }[2].wont_respond_to :trailers
    body = Struct.new(:trailers) do
      def each
      end
    end
    (-> { respond { [200, [], body.new] } }.must_raise Nack::SpecError).message.must_equal "trailers must be an Array, got nil"
    (-> { respond { [200, [], body.new([["A", "1"]])] } }.must_raise Nack::SpecError).message.must_equal 'trailers must carry fields of Strings holding a lowercase token and message text, got ["A", "1"]'
  end

  it "closes the body of an invalid response" do
    calls = []
    body = Struct.new(:calls) do
      def close
        calls << :close
      end
    end.new(calls)
    (-> { respond { [100, [], body] } }.must_raise Nack::SpecError).message.must_equal "status must be an Integer in 200..599, or 101, got 100"
    calls.must_equal [:close]
  end
end
