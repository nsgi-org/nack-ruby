# frozen_string_literal: true

require_relative "../../nack"

module Nack
  class Middleware
    class Head < Middleware
      def call(request)
        return @app.call(request) unless request.request_method.get_string == "HEAD"
        map_response(@app.call(request)) { without_content(it) }
      end

      private

      def without_content(response)
        status, headers, body = response
        return response if status == 101
        body.close if body.respond_to?(:close)
        [status, headers, nil]
      end
    end
  end
end
