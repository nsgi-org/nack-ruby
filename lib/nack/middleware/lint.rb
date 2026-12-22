# frozen_string_literal: true

require_relative "../../nack"

module Nack
  class Middleware
    class Lint < Middleware
      module Check
        module_function

        def request_fields(fields, name)
          raise SpecError, "#{name} must be an Array, got #{fields.inspect}" unless fields.is_a?(Array)
          fields.each do |field|
            strings = field.map(&:get_string) if field.is_a?(Array) && field.all?(IO::Buffer)
            raise SpecError, "#{name} must carry fields of IO::Buffers holding a lowercase token and message text, got #{(strings || field).inspect}" unless Spec.valid_field?(strings)
          end
        end

        def response_headers(headers, status)
          raise SpecError, "headers must be an Array, got #{headers.inspect}" unless headers.is_a?(Array)
          interim = Spec.valid_interim_status?(status)
          content_length = nil
          headers.each do |field|
            raise SpecError, "headers must carry fields of Strings holding a lowercase token and message text, got #{field.inspect}" unless Spec.valid_field?(field)
            name, value = field
            raise SpecError, "headers of a #{status} must not carry #{name}" if Spec.connection_header?(name, status)
            if name == "content-length" && !interim
              raise SpecError, "headers must not carry more than one content-length" if content_length
              raise SpecError, "content-length must be a decimal number, got #{value.inspect}" unless Spec.valid_content_length?(value)
              content_length = value
            end
          end
        end

        def content_length(bytesize, content_length)
          raise SpecError, "body must produce the #{content_length} bytes content-length declares, got #{bytesize}" unless content_length.nil? || bytesize == content_length
        end

        def reset_content(bytesize)
          raise SpecError, "body of a 205 must produce no bytes, got #{bytesize}" unless bytesize == 0
        end
      end
      private_constant :Check

      class Stream
        def initialize(stream)
          @stream = stream
        end

        def read
          chunk = @stream.read
          return chunk if chunk.nil? || (chunk.is_a?(IO::Buffer) && !chunk.empty?)
          raise SpecError, "#read must return a non-empty IO::Buffer or nil, got #{chunk.inspect}"
        end
      end
      private_constant :Stream

      class Request
        def initialize(request)
          @request = request
        end

        def scheme
          @request.scheme
        end

        def http_version
          @request.http_version
        end

        def remote_address
          @request.remote_address
        end

        def remote_port
          @request.remote_port
        end

        def local_address
          @request.local_address
        end

        def local_port
          @request.local_port
        end

        def connection
          @request.connection
        end

        def request_method
          @request.request_method
        end

        def protocol
          @request.protocol
        end

        def authority
          @request.authority
        end

        def base_path
          @request.base_path
        end

        def path
          @request.path
        end

        def query
          @request.query
        end

        def headers
          @request.headers
        end

        def content_length
          @request.content_length
        end

        def variable(name)
          @request.variable(name)
        end

        def body
          Stream.new(@request.body)
        end

        def trailers
          Check.request_fields(@request.trailers, "trailers")
        end

        def can_inform?
          can_inform = @request.can_inform?
          raise SpecError, "#can_inform? must return true or false, got #{can_inform.inspect}" unless can_inform == true || can_inform == false
          can_inform
        end

        def inform(status, headers)
          raise SpecError, "interim status must be an Integer in 102..199, got #{status.inspect}" unless Spec.valid_interim_status?(status)
          Check.response_headers(headers, status)
          informed = @request.inform(status, headers)
          raise SpecError, "#inform must return true or false, got #{informed.inspect}" unless informed == true || informed == false
          informed
        end

        def tunnel
          Stream.new(@request.tunnel)
        end
      end
      private_constant :Request

      class Body
        def initialize(body, content_length, reset_content)
          @body = body
          @content_length = content_length
          @reset_content = reset_content
        end

        def each
          bytesize = 0
          @body.each do |chunk|
            case chunk
            when String then bytesize += chunk.bytesize
            when IO::Buffer then bytesize += chunk.size
            else raise SpecError, "body must yield Strings or IO::Buffers, got #{chunk.inspect}"
            end
            yield chunk
          end
          Check.content_length(bytesize, @content_length)
          Check.reset_content(bytesize) if @reset_content
        end

        def close
          @body.close if @body.respond_to?(:close)
        end
      end
      private_constant :Body

      class BodyWithTrailers < Body
        def trailers
          trailers = @body.trailers
          raise SpecError, "trailers must be an Array, got #{trailers.inspect}" unless trailers.is_a?(Array)
          trailers.each do |field|
            raise SpecError, "trailers must carry fields of Strings holding a lowercase token and message text, got #{field.inspect}" unless Spec.valid_field?(field)
          end
        end
      end
      private_constant :BodyWithTrailers

      def call(request)
        method = request.request_method.get_string
        http_version = request.http_version
        request_headers = Check.request_fields(request.headers, "headers").map { |field| field.map(&:get_string) }
        response = @app.call(Request.new(request))
        raise SpecError, "response must be a three-element Array or a deferred response, got #{response.inspect}" unless response.is_a?(Array) ? response.size == 3 : response.respond_to?(:call)
        map_response(response) { check_response(it, method, http_version, request_headers) }
      end

      private

      def check_body(body, content_length, reset_content)
        bytesize =
          case body
          when nil then 0
          when String then body.bytesize
          when IO::Buffer then body.size
          else
            raise SpecError, "body must be nil, a String, an IO::Buffer or respond to #each, got #{body.inspect}" unless body.respond_to?(:each)
            return (body.respond_to?(:trailers) ? BodyWithTrailers : Body).new(body, content_length, reset_content)
          end
        Check.content_length(bytesize, content_length)
        Check.reset_content(bytesize) if reset_content
        body
      end

      def check_response(response, method, http_version, request_headers)
        raise SpecError, "responder must be given a three-element Array or an Exception, got #{response.inspect}" unless response.is_a?(Array) && response.size == 3
        status, headers, body = response
        raise SpecError, "status must be an Integer in 200..599, or 101, got #{status.inspect}" unless Spec.valid_status?(status)
        Check.response_headers(headers, status)
        switched = Spec.switches_to_tunnel?(status, headers, method, http_version, request_headers)
        raise SpecError, "a 101 must switch to a tunnel" if status == 101 && !switched
        content_length = headers.assoc("content-length")&.last&.to_i unless Spec.no_content?(status, method) || switched
        [status, headers, check_body(body, content_length, status == 205 && !switched)]
      rescue SpecError
        body.close if body.respond_to?(:close)
        raise
      end
    end
  end
end
