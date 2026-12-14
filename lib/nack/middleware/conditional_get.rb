# frozen_string_literal: true

require_relative "../../nack"

module Nack
  class Middleware
    class ConditionalGet < Middleware
      OPAQUE_TAG = /"[^"]*"/
      DAY_NAME = /Mon|Tue|Wed|Thu|Fri|Sat|Sun/
      MONTH = /Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec/
      IMF_FIXDATE = /\A#{DAY_NAME}, (\d\d) (#{MONTH}) (\d{4}) (\d\d):(\d\d):(\d\d) GMT\z/
      RFC850_DATE = /\A(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday), (\d\d)-(#{MONTH})-(\d\d) (\d\d):(\d\d):(\d\d) GMT\z/
      ASCTIME_DATE = /\A#{DAY_NAME} (#{MONTH}) (\d\d| \d) (\d\d):(\d\d):(\d\d) (\d{4})\z/
      DROPPED_HEADERS = %w[content-type content-encoding content-language].freeze

      def call(request)
        method = request.request_method.get_string
        return @app.call(request) unless method == "GET" || method == "HEAD"
        if_none_match = nil
        if_modified_since = nil
        request.headers.each do |name, value|
          case name.get_string
          when "if-none-match" then if_none_match = combined_field_value(if_none_match, value.get_string)
          when "if-modified-since" then if_modified_since = combined_field_value(if_modified_since, value.get_string)
          end
        end
        if if_none_match
          map_response(@app.call(request)) { (it[0] == 200 && entity_tag_matches?(it[1], if_none_match)) ? not_modified(it) : it }
        elsif (since = http_date(if_modified_since))
          map_response(@app.call(request)) { (it[0] == 200 && unmodified_since?(it[1], since)) ? not_modified(it) : it }
        else
          @app.call(request)
        end
      end

      private

      def combined_field_value(field_value, field_line_value)
        field_value ? "#{field_value}, #{field_line_value}" : field_line_value
      end

      def entity_tag_matches?(headers, if_none_match)
        return true if if_none_match == "*"
        etag = headers.assoc("etag")&.last or return false
        if_none_match.scan(OPAQUE_TAG).include?(etag.delete_prefix("W/"))
      end

      def http_date(value)
        if (match = IMF_FIXDATE.match(value))
          day, month, year, hour, minute, second = match.captures
        elsif (match = RFC850_DATE.match(value))
          day, month, year, hour, minute, second = match.captures
          latest = Time.now.utc.year + 50
          year = latest - (latest - year.to_i) % 100
        elsif (match = ASCTIME_DATE.match(value))
          month, day, hour, minute, second, year = match.captures
        else
          return
        end
        Time.utc(year, month, day, hour, minute, second)
      rescue ArgumentError
        nil
      end

      def unmodified_since?(headers, since)
        last_modified = http_date(headers.assoc("last-modified")&.last)
        !last_modified.nil? && last_modified <= since
      end

      def not_modified(response)
        _, headers, body = response
        body.close if body.respond_to?(:close)
        [304, headers.reject { DROPPED_HEADERS.include?(it[0]) }, nil]
      end
    end
  end
end
