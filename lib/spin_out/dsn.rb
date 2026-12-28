# frozen_string_literal: true

require "uri"

module SpinOut
  # Where reports go: https://PUBLIC_KEY@HOST/PATH/PROJECT
  class Dsn
    attr_reader :uri, :key

    # The error never repeats the DSN, which holds a key.
    def self.parse(text)
      uri = web_address(text)
      prefix, _, project = uri.path.to_s.rpartition("/")
      key = uri.userinfo.to_s.split(":").first.to_s
      raise ArgumentError, "the DSN needs a public key and a project" if key.empty? || project.empty?

      new("#{uri.scheme}://#{uri.host}:#{uri.port}#{prefix}/api/#{project}/envelope/", key)
    end

    def self.web_address(text)
      uri = URI(text.strip)
      raise ArgumentError, "the DSN is not a URL" if uri.host.to_s.empty? || !%w[http https].include?(uri.scheme.to_s)

      uri
    rescue URI::InvalidURIError
      raise ArgumentError, "the DSN is not a URL", cause: nil # the cause repeats the DSN
    end
    private_class_method :web_address

    def initialize(url, key)
      @uri = URI(url)
      @key = key
    end
  end
end
