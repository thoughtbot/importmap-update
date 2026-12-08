# frozen_string_literal: true

require "yaml"
require "pathname"

module ImportmapUpdate
  # Loads and validates the YAML config file for the action.
  #
  # Usage:
  #
  #   config = Config.load(".github/importmap-updates.yml")
  #   config.grouping.fetch(:patch).strategy   # => :grouped
  #   config.open_pull_requests_limit          # => 10
  #
  # If the file doesn't exist, the baked-in defaults are returned —
  # users can drop the action into a repo with zero config and get
  # sensible behavior.
  #
  # Validation is strict on shape (unknown keys raise, so typos like
  # `strategy: groupedd` are caught early) but lenient on missing keys
  # (every field falls back to a default).
  class Config
    ConfigError = Class.new(StandardError)

    VALID_STRATEGIES = %i[grouped individual].freeze

    Bucket = Data.define(:strategy) do
      def grouped?
        strategy == :grouped
      end

      def individual?
        strategy == :individual
      end
    end

    CommitMessage = Data.define(:prefix)

    Group = Data.define(:name, :patterns, :main) do
      def initialize(name:, patterns:, main: nil)
        super
      end

      def matches?(package_name)
        patterns.any? { |pattern| File.fnmatch?(pattern, package_name) }
      end
    end

    attr_reader :version,
      :grouping,
      :groups,
      :open_pull_requests_limit,
      :labels,
      :reviewers,
      :commit_message,
      :branch_prefix

    # ---- public construction ----

    def self.load(path, relative_to: nil)
      path = resolve_path(path, relative_to:)
      raw = if path && File.exist?(path)
        YAML.safe_load_file(path, permitted_classes: [], aliases: false) || {}
      else
        {}
      end
      raise ConfigError, "config root must be a mapping, got #{raw.class}" unless raw.is_a?(Hash)
      new(deep_merge(DEFAULTS, symbolize(raw)))
    end

    def self.default
      new(DEFAULTS)
    end

    def to_h
      {
        version:,
        grouping: grouping.transform_values { |b| {strategy: b.strategy} },
        groups: groups.to_h { |g| [g.name, {patterns: g.patterns, main: g.main}.compact] },
        open_pull_requests_limit:,
        labels:,
        reviewers:,
        branch_prefix:,
        commit_message: {prefix: commit_message.prefix}
      }
    end

    # ---- defaults (the source of truth) ----

    BUCKET_NAMES = %i[security patch minor major].freeze

    DEFAULTS = {
      version: 1,
      grouping: {
        security: {strategy: :individual},
        patch: {strategy: :grouped},
        minor: {strategy: :grouped},
        major: {strategy: :individual}
      },
      groups: {},
      open_pull_requests_limit: 10,
      labels: %w[dependencies javascript importmap],
      reviewers: [],
      commit_message: {prefix: ""},
      branch_prefix: "importmap-updates"
    }.freeze

    private_class_method :new

    def initialize(hash)
      validate!(hash)
      @version = hash[:version]
      @grouping = hash[:grouping].transform_values { |b| Bucket.new(strategy: b[:strategy]) }
      @groups = hash[:groups].map { |name, group|
        Group.new(name:, patterns: group[:patterns].dup.freeze, main: group[:main])
      }.freeze
      @open_pull_requests_limit = hash[:open_pull_requests_limit]
      @labels = hash[:labels].dup.freeze
      @reviewers = hash[:reviewers].dup.freeze
      @commit_message = CommitMessage.new(prefix: hash[:commit_message][:prefix])
      @branch_prefix = hash[:branch_prefix]
    end

    # ---- validation ----

    ALLOWED_TOP_LEVEL_KEYS = DEFAULTS.keys.freeze

    def validate!(hash)
      unknown = hash.keys - ALLOWED_TOP_LEVEL_KEYS
      raise ConfigError, "unknown top-level key(s): #{unknown.join(", ")}" if unknown.any?

      unless hash[:version] == 1
        raise ConfigError, "version must be 1, got #{hash[:version].inspect}"
      end

      validate_grouping!(hash[:grouping])
      validate_groups!(hash[:groups])
      validate_limit!(hash[:open_pull_requests_limit])
      validate_string_array!(hash[:labels], "labels")
      validate_string_array!(hash[:reviewers], "reviewers")
      validate_commit_message!(hash[:commit_message])
      validate_branch_prefix!(hash[:branch_prefix])
    end

    def validate_grouping!(grouping)
      raise ConfigError, "grouping must be a mapping" unless grouping.is_a?(Hash)

      unknown_buckets = grouping.keys - BUCKET_NAMES
      if unknown_buckets.any?
        raise ConfigError, "unknown grouping bucket(s): #{unknown_buckets.join(", ")}. " \
                            "Valid buckets are: #{BUCKET_NAMES.join(", ")}"
      end

      grouping.each do |bucket_name, bucket|
        path = "grouping.#{bucket_name}"
        raise ConfigError, "#{path} must be a mapping" unless bucket.is_a?(Hash)

        unknown_keys = bucket.keys - [:strategy]
        raise ConfigError, "#{path} has unknown key(s): #{unknown_keys.join(", ")}" if unknown_keys.any?

        strategy = bucket[:strategy]
        unless VALID_STRATEGIES.include?(strategy)
          raise ConfigError, "#{path}.strategy must be one of #{VALID_STRATEGIES.join(", ")}, " \
                              "got #{strategy.inspect}"
        end
      end
    end

    # Group names end up in branch names.
    GROUP_NAME_RE = /\A[A-Za-z0-9][A-Za-z0-9_-]*\z/

    def validate_groups!(groups)
      raise ConfigError, "groups must be a mapping" unless groups.is_a?(Hash)

      groups.each do |name, group|
        unless name.is_a?(String) && GROUP_NAME_RE.match?(name)
          raise ConfigError, "group name must contain only letters, digits, dashes and underscores, " \
                              "got #{name.inspect}"
        end

        path = "groups.#{name}"
        raise ConfigError, "#{path} must be a mapping" unless group.is_a?(Hash)

        unknown_keys = group.keys - %i[patterns main]
        raise ConfigError, "#{path} has unknown key(s): #{unknown_keys.join(", ")}" if unknown_keys.any?

        patterns = group[:patterns]
        unless patterns.is_a?(Array) && patterns.any? && patterns.all? { |p| p.is_a?(String) && !p.empty? }
          raise ConfigError, "#{path}.patterns must be a non-empty array of strings, got #{patterns.inspect}"
        end

        validate_group_main!(group[:main], patterns, path)
      end
    end

    def validate_group_main!(main, patterns, path)
      return if main.nil?

      unless main.is_a?(String) && !main.empty?
        raise ConfigError, "#{path}.main must be a package name, got #{main.inspect}"
      end
      unless patterns.any? { |pattern| File.fnmatch?(pattern, main) }
        raise ConfigError, "#{path}.main must match one of the group's patterns, got #{main.inspect}"
      end
    end

    def validate_limit!(limit)
      unless limit.is_a?(Integer) && limit >= 1
        raise ConfigError, "open_pull_requests_limit must be a positive integer, got #{limit.inspect}"
      end
    end

    def validate_string_array!(value, name)
      raise ConfigError, "#{name} must be an array" unless value.is_a?(Array)
      bad = value.reject { |v| v.is_a?(String) }
      raise ConfigError, "#{name} must contain only strings; got non-string #{bad.first.inspect}" if bad.any?
    end

    def validate_commit_message!(cm)
      raise ConfigError, "commit_message must be a mapping" unless cm.is_a?(Hash)
      unknown = cm.keys - [:prefix]
      raise ConfigError, "commit_message has unknown key(s): #{unknown.join(", ")}" if unknown.any?
      unless cm[:prefix].is_a?(String)
        raise ConfigError, "commit_message.prefix must be a string"
      end
    end

    def validate_branch_prefix!(prefix)
      unless prefix.is_a?(String) && !prefix.empty? && !prefix.include?(" ")
        raise ConfigError, "branch_prefix must be a non-empty string without spaces, got #{prefix.inspect}"
      end
    end

    # ---- helpers ----

    # Recursively converts string keys to symbols. Values are left as-is
    # except: strings under :grouping.*.strategy are converted to symbols
    # (so users write `strategy: grouped`, not `strategy: :grouped`).
    def self.symbolize(value)
      case value
      when Hash
        value.each_with_object({}) do |(k, v), acc|
          sym_key = k.is_a?(String) ? k.tr("-", "_").to_sym : k
          acc[sym_key] = case sym_key
          when :grouping
            symbolize_grouping(v)
          when :groups
            symbolize_groups(v)
          when :commit_message
            symbolize(v)
          else
            v
          end
        end
      else
        value
      end
    end

    def self.symbolize_grouping(grouping)
      return grouping unless grouping.is_a?(Hash)
      grouping.each_with_object({}) do |(bucket_name, bucket), acc|
        bucket_sym = bucket_name.is_a?(String) ? bucket_name.to_sym : bucket_name
        acc[bucket_sym] = if bucket.is_a?(Hash)
          bucket.each_with_object({}) do |(k, v), inner|
            key_sym = k.is_a?(String) ? k.to_sym : k
            # strategy values come in as strings from YAML; turn them into symbols
            # so the rest of the codebase can pattern-match cleanly.
            inner[key_sym] = (key_sym == :strategy && v.is_a?(String)) ? v.to_sym : v
          end
        else
          bucket
        end
      end
    end

    # Group names stay strings because they are user data, not keys.
    def self.symbolize_groups(groups)
      return groups unless groups.is_a?(Hash)
      groups.transform_values do |group|
        next group unless group.is_a?(Hash)
        group.transform_keys { |key| key.is_a?(String) ? key.to_sym : key }
      end
    end

    def self.deep_merge(base, override)
      base.merge(override) do |_key, base_val, override_val|
        if base_val.is_a?(Hash) && override_val.is_a?(Hash)
          deep_merge(base_val, override_val)
        else
          override_val
        end
      end
    end

    def self.resolve_path(path, relative_to:)
      return path if path.nil? || relative_to.nil? || Pathname.new(path).absolute?

      File.expand_path(path, relative_to)
    end
  end
end
