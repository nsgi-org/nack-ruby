# frozen_string_literal: true

require_relative "../../nack"

module Nack
  class Middleware
    class ContentLength < Middleware
      def call(request)
        method = request.request_method.get_string
        map_response(@app.call(request)) { with_content_length(it, method) }
      end

      private

      def with_content_length(response, method)
        status, headers, body = response
        return response if status == 101 || Spec.no_content?(status, method) || (method == "CONNECT" && (200..299).cover?(status))
        bytesize =
          case body
          when nil then 0
          when String then body.bytesize
          when IO::Buffer then body.size
          else return response
          end
        return response if headers.assoc("content-length")
        [status, headers + [["content-length", bytesize.to_s]], body]
      end
    end
  end
end
